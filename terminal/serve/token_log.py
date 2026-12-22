"""Persistent SQLite token usage logger for Strata server.

Records completed inference requests into a local SQLite database (WAL mode,
deduplicated by ``request_id``) with zero third-party dependencies.
"""
from __future__ import annotations

import os
import sqlite3
import threading
import time
from pathlib import Path

DEFAULT_DB_PATH = Path.home() / ".strata" / "token_usage.db"

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS token_events (
    request_id TEXT PRIMARY KEY,
    ts_epoch REAL NOT NULL,
    model TEXT NOT NULL DEFAULT '',
    client_label TEXT NOT NULL DEFAULT '',
    source TEXT NOT NULL DEFAULT '',
    ip TEXT NOT NULL DEFAULT '',
    path TEXT NOT NULL DEFAULT '',
    prompt_tokens INTEGER NOT NULL DEFAULT 0,
    reused_tokens INTEGER NOT NULL DEFAULT 0,
    output_tokens INTEGER NOT NULL DEFAULT 0,
    duration_s REAL,
    decode_tok_s REAL,
    finish TEXT NOT NULL DEFAULT '',
    gpu_energy_wh REAL,
    gpu_power_w REAL
);
CREATE INDEX IF NOT EXISTS idx_token_events_ts ON token_events(ts_epoch);
CREATE INDEX IF NOT EXISTS idx_token_events_model_ts ON token_events(model, ts_epoch);
CREATE INDEX IF NOT EXISTS idx_token_events_client_ts ON token_events(client_label, ts_epoch);
"""

_UPSERT_SQL = """
INSERT INTO token_events (
    request_id, ts_epoch, model, client_label, source, ip, path,
    prompt_tokens, reused_tokens, output_tokens, duration_s, decode_tok_s, finish,
    gpu_energy_wh, gpu_power_w
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(request_id) DO UPDATE SET
    ts_epoch = CASE WHEN excluded.ts_epoch > 0 THEN MIN(token_events.ts_epoch, excluded.ts_epoch) ELSE token_events.ts_epoch END,
    model = CASE WHEN token_events.model = '' THEN excluded.model ELSE token_events.model END,
    client_label = CASE WHEN excluded.client_label != '' AND (token_events.client_label = '' OR token_events.client_label = 'Unknown') THEN excluded.client_label ELSE token_events.client_label END,
    source = CASE WHEN token_events.source = '' THEN excluded.source ELSE token_events.source END,
    ip = CASE WHEN token_events.ip = '' THEN excluded.ip ELSE token_events.ip END,
    path = CASE WHEN token_events.path = '' THEN excluded.path ELSE token_events.path END,
    prompt_tokens = MAX(token_events.prompt_tokens, excluded.prompt_tokens),
    reused_tokens = MAX(token_events.reused_tokens, excluded.reused_tokens),
    output_tokens = MAX(token_events.output_tokens, excluded.output_tokens),
    duration_s = COALESCE(token_events.duration_s, excluded.duration_s),
    decode_tok_s = COALESCE(token_events.decode_tok_s, excluded.decode_tok_s),
    finish = CASE WHEN token_events.finish = '' THEN excluded.finish ELSE token_events.finish END,
    gpu_energy_wh = COALESCE(token_events.gpu_energy_wh, excluded.gpu_energy_wh),
    gpu_power_w = COALESCE(token_events.gpu_power_w, excluded.gpu_power_w)
"""

_write_lock = threading.Lock()
_initialized_paths: set[str] = set()


def classify_client(ev: dict | None) -> tuple[str, str]:
    """Return (client_label, source_kind) where source_kind is 'local' or 'lan'."""
    if not isinstance(ev, dict) or not ev:
        return "", ""
    ip = str(ev.get("ip") or "")
    is_local = ip in ("127.0.0.1", "::1", "localhost")
    source = "local" if is_local else ("lan" if ip else "")

    if ev.get("client_label"):
        return str(ev["client_label"]), source

    ua = str(ev.get("user_agent") or "")
    ua_l = ua.lower()
    ref = str(ev.get("referer") or "").lower()
    orig = str(ev.get("origin") or "").lower()
    proc = str(ev.get("process") or "")
    proc_l = proc.lower()
    cmd = str(ev.get("cmdline") or "").lower()
    x_title = str(ev.get("x_title") or "").strip()

    if x_title:
        return (x_title if is_local else f"{x_title} ({ip})"), source
    if "hermes" in cmd or "hermes" in ua_l:
        return "Hermes Agent", source
    if is_local and any(h in (ref + " " + orig) for h in ("127.0.0.1:", "localhost:")) and any(
        b in ua_l for b in ("mozilla/", "chrome/", "firefox/", "edg/")
    ):
        return "Strata Web UI", source
    if ip and not is_local:
        if "mozilla/" in ua_l:
            return f"LAN Browser ({ip})", source
        if "openai" in ua_l or "python" in ua_l:
            return f"LAN Python/API ({ip})", source
        return f"LAN Device ({ip})", source
    if "powershell" in proc_l or "pwsh" in proc_l:
        return "PowerShell", source
    if "curl" in proc_l or "curl/" in ua_l:
        return "curl", source
    if "node" in proc_l:
        return "Node.js App", source
    if "python" in proc_l:
        return "Python Client", source
    if proc:
        return proc, source
    if ua:
        return ua.split()[0][:32], source
    if ip:
        return f"Local ({ip})", source
    return "", source


def _ensure_schema(conn: sqlite3.Connection) -> None:
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA synchronous=NORMAL")
    conn.execute("PRAGMA busy_timeout=5000")
    conn.executescript(SCHEMA_SQL)
    cols = {str(r[1]) for r in conn.execute("PRAGMA table_info(token_events)").fetchall()}
    if "gpu_energy_wh" not in cols:
        conn.execute("ALTER TABLE token_events ADD COLUMN gpu_energy_wh REAL")
    if "gpu_power_w" not in cols:
        conn.execute("ALTER TABLE token_events ADD COLUMN gpu_power_w REAL")


def record_token_event(db_path: Path | str, event: dict) -> None:
    """Insert or enrich a single token event in ``db_path``."""
    request_id = str(event.get("request_id") or "").strip()
    if not request_id:
        return

    client_info = event.get("client_info")
    if event.get("client_label"):
        client_label = str(event["client_label"])
        source = str(event.get("source") or "")
        ip = str(event.get("ip") or "")
        path = str(event.get("path") or "")
    elif isinstance(client_info, dict):
        client_label, source = classify_client(client_info)
        ip = str(client_info.get("ip") or "")
        path = str(client_info.get("path") or event.get("path") or "")
    else:
        client_label = ""
        source = str(event.get("source") or "")
        ip = str(event.get("ip") or "")
        path = str(event.get("path") or "")

    ts_raw = event.get("ts_epoch")
    ts_epoch = float(ts_raw) if isinstance(ts_raw, (int, float)) and ts_raw > 0 else time.time()
    model = str(event.get("model") or "")
    prompt_tokens = max(0, int(event.get("prompt_tokens") or 0))
    reused_tokens = max(0, int(event.get("reused_tokens") or 0))
    output_tokens = max(0, int(event.get("output_tokens") or 0))
    dur_raw = event.get("duration_s")
    duration_s = float(dur_raw) if isinstance(dur_raw, (int, float)) else None
    tps_raw = event.get("decode_tok_s")
    decode_tok_s = float(tps_raw) if isinstance(tps_raw, (int, float)) else None
    finish = str(event.get("finish") or "")
    e_raw = event.get("gpu_energy_wh")
    gpu_energy_wh = float(e_raw) if isinstance(e_raw, (int, float)) and not isinstance(e_raw, bool) and e_raw >= 0 else None
    pw_raw = event.get("gpu_power_w")
    gpu_power_w = float(pw_raw) if isinstance(pw_raw, (int, float)) and not isinstance(pw_raw, bool) and pw_raw >= 0 else None

    target = Path(db_path)
    resolved = os.path.normcase(str(target.resolve()))

    with _write_lock:
        if resolved not in _initialized_paths:
            target.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(str(target), timeout=5.0)
        try:
            if resolved not in _initialized_paths or not target.exists():
                _ensure_schema(conn)
                _initialized_paths.add(resolved)
            else:
                conn.execute("PRAGMA busy_timeout=5000")
            try:
                conn.execute(
                    _UPSERT_SQL,
                    (
                        request_id, ts_epoch, model, client_label, source, ip, path,
                        prompt_tokens, reused_tokens, output_tokens, duration_s, decode_tok_s, finish,
                        gpu_energy_wh, gpu_power_w,
                    ),
                )
            except sqlite3.OperationalError:
                _ensure_schema(conn)
                _initialized_paths.add(resolved)
                conn.execute(
                    _UPSERT_SQL,
                    (
                        request_id, ts_epoch, model, client_label, source, ip, path,
                        prompt_tokens, reused_tokens, output_tokens, duration_s, decode_tok_s, finish,
                        gpu_energy_wh, gpu_power_w,
                    ),
                )
            conn.commit()
        finally:
            conn.close()


def safe_record_token_event(db_path: Path | str, event: dict) -> bool:
    """Best-effort wrapper that never disrupts inference if logging fails."""
    try:
        record_token_event(db_path, event)
        return True
    except (OSError, sqlite3.Error, ValueError, TypeError):
        return False
