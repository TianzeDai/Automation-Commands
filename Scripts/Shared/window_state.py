#!/usr/bin/env python3
"""Save and restore the visible window/frontmost-app state for UI automations."""
import json, subprocess, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import uia

ROOT = Path(__file__).resolve().parent


def save(path):
    info = uia.winlist()
    state = {
        "frontmost": info.get("frontmost", ""),
        "windows": [
            {k: w.get(k) for k in ("owner", "name", "pid", "x", "y", "w", "h", "onscreen")}
            for w in info.get("windows", []) if w.get("onscreen")
        ],
    }
    Path(path).write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")


def restore(path):
    try:
        state = json.loads(Path(path).read_text(encoding="utf-8"))
    except Exception:
        return
    owner = state.get("frontmost", "")
    if owner:
        subprocess.run(["open", "-a", owner], capture_output=True, timeout=20)
    helper = ROOT / "bin" / "setwindowpositions"
    if helper.exists():
        subprocess.run([str(helper), path], capture_output=True, timeout=20)


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("save", "restore"):
        raise SystemExit(2)
    (save if sys.argv[1] == "save" else restore)(sys.argv[2])
