"""Read side of history.db, used by server.py for GET /api/history (CONTRACT 5).

Opens the database read only. Anything that cannot be read gives empty lists:
"unknown" must never look like "nothing was backed up" or "0 GB free".
"""
import datetime
import pathlib
import sqlite3
import time

EMPTY = ("disk", "nights", "cpu")
RANK = {"failed": 1, "partial": 2, "ok": 3}


def history_payload(db_path, days=30, now=None):
    """{"disk":[[t,free_gb]],"nights":[{"date","state"}],"cpu":[[t,pct]]}"""
    try:
        days = min(max(int(days), 1), 730)
    except (TypeError, ValueError):
        days = 30
    now = int(time.time() if now is None else now)
    # Finest resolution that still covers the whole range.
    table = "samples_1m" if days <= 2 else "samples_15m" if days <= 90 else "samples_1d"
    bucket = {"samples_1m": 60, "samples_15m": 900, "samples_1d": 86400}[table]
    try:
        uri = pathlib.Path(db_path).resolve().as_uri() + "?mode=ro"
        con = sqlite3.connect(uri, uri=True, timeout=3)
        try:
            since = now - days * 86400
            rows = con.execute(f"SELECT t, disk, cpu FROM {table} WHERE t >= ? ORDER BY t",
                               (since - since % bucket,)).fetchall()
            nights = con.execute("SELECT date, state FROM nights").fetchall()
        finally:
            con.close()
    except (sqlite3.Error, OSError, ValueError):
        return {k: [] for k in EMPTY}

    best = {}
    for date, state in nights:           # one good set makes the day good
        if RANK.get(state, 0) > RANK.get(best.get(date), 0):
            best[date] = state
    today = datetime.date.fromtimestamp(now)
    dates = [(today - datetime.timedelta(days=i)).isoformat() for i in range(days - 1, -1, -1)]
    return {"disk": [[t, round(d, 2)] for t, d, _ in rows if d is not None],
            "nights": [{"date": d, "state": best.get(d, "none")} for d in dates] if best else [],
            "cpu": [[t, round(c, 1)] for t, _, c in rows if c is not None]}
