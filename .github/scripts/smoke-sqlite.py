"""Check only synthetic databases built by the hosted Windows smoke job."""
import sqlite3
import sys
from contextlib import closing
from pathlib import Path

path = Path(sys.argv[1]).resolve(strict=True)
action = sys.argv[2]
mode = "rw" if action == "seed" else "ro"
with closing(sqlite3.connect(f"{path.as_uri()}?mode={mode}", uri=True)) as db:
    if db.execute("SELECT id FROM app_settings WHERE id = 1").fetchone() != (1,):
        raise RuntimeError("Expected initialized app settings")
    if action == "seed":
        db.execute("CREATE TABLE smoke_fixture (marker TEXT NOT NULL)")
        db.execute("INSERT INTO smoke_fixture VALUES ('legacy-preserved')")
        db.commit()
    elif action == "check-marker":
        if db.execute("SELECT marker FROM smoke_fixture").fetchall() != [("legacy-preserved",)]:
            raise RuntimeError("Synthetic database marker changed")
    elif action != "check":
        raise ValueError("Unknown fixture action")
