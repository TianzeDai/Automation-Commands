#!/usr/bin/env python3
"""One-time migration: keep only requirements/original excerpt in notes.

The calendar note must be readable.  Linkage fingerprints and course/exam
ownership move to the event URL field; reminders stay in the real alarms.
This scans app-owned events in the configured calendars, backs up their old
notes, and rewrites only the notes/URL.  It is safe to run repeatedly.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT.parent / "Shared"))

from event_notes import (  # noqa: E402
    COURSE_URL, EXAM_URL, clean_exam_notes, clean_legacy_notes,
    clean_manual_notes, fingerprint_from_notes, fingerprint_from_url,
    is_course_url, is_exam_url, schedule_url,
)
from schedule_config import all_calendars  # noqa: E402

DATA = Path.home() / "Documents/auto-command/data"
US, RS = "\x1f", "\x1e"


def apple_script(name: str) -> Path:
    bundled = ROOT / "applescript" / name
    if bundled.exists():
        return bundled
    return ROOT.parent / "Shared" / "applescript" / name


def iso(d: dt.datetime) -> str:
    return d.strftime("%Y-%m-%dT%H:%M:%S")


def read_events(start: dt.datetime, end: dt.datetime):
    names = sorted(set(all_calendars()) | {"课程与考试"})
    args = ["osascript", str(apple_script("cal_list.applescript")), iso(start), iso(end)] + names
    p = subprocess.run(args, capture_output=True, text=True, timeout=300)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())
    out = []
    for rec in p.stdout.split(RS):
        f = rec.strip("\n").split(US)
        if len(f) < 6:
            continue
        out.append({
            "calendar": f[0], "uid": f[1], "summary": f[2],
            "start": f[3], "end": f[4], "description": f[5],
            "location": f[6] if len(f) > 6 else "",
            "url": f[8] if len(f) > 8 else "",
        })
    return out


def update_event(cal: str, uid: str, summary: str, notes: str, url: str):
    p = subprocess.run(
        ["osascript", str(apple_script("cal_update_label.applescript")),
         cal, uid, summary, notes, url],
        capture_output=True, text=True, timeout=90)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())


def is_chat_event(ev) -> bool:
    notes = ev.get("description") or ""
    if fingerprint_from_url(ev.get("url") or "") or fingerprint_from_notes(notes):
        return True
    title = ev.get("summary") or ""
    strong = ("原文：", "原文:", "详细要求", "DDL提醒", "按类别提醒设置",
              "用户确认后写入", "提醒：", "提醒:")
    if any(marker in notes for marker in strong):
        return True
    # A lone “来源：” is ambiguous, but in these calendars it is usually an
    # older extractor note.  Emoji-prefixed exam titles are exam imports.
    if "来源：" in notes or "来源:" in notes:
        return not title.startswith(("🚨", "📝", "🎯", "💻", "🧪", "🗣️"))
    return False


def is_course_event(ev) -> bool:
    notes = ev.get("description") or ""
    title = ev.get("summary") or ""
    if is_course_url(ev.get("url") or ""):
        return True
    return ("周次：" in notes and "周上课" in notes
            and (re.search(r'（\d{1,2}-\d{1,2}节）', title)
                 or re.search(r'（\d{2}:\d{2}-\d{2}:\d{2}）', title)))


def is_exam_event(ev) -> bool:
    notes = ev.get("description") or ""
    if is_exam_url(ev.get("url") or ""):
        return True
    title = ev.get("summary") or ""
    if ("座位号：" in notes and "考试名称：" in notes):
        return True
    # Legacy exam imports carried course codes/teachers and a source file,
    # not chat requirements; their notes should be empty as well.
    return (title.startswith(("🚨", "📝", "🎯", "💻", "🧪", "🗣️"))
            and ("来源：" in notes or "来源:" in notes))


def is_manual_event(ev) -> bool:
    return "DSH-MANUAL:" in (ev.get("description") or "")


def migrated(ev) -> tuple[str, str, str]:
    """Return (kind, new_notes, new_url); kind is empty when nothing changes."""
    notes = ev.get("description") or ""
    url = ev.get("url") or ""
    summary = ev.get("summary") or ""
    if is_chat_event(ev):
        fp = fingerprint_from_url(url) or fingerprint_from_notes(notes)
        new_notes = clean_legacy_notes(notes)
        new_url = schedule_url(fp) if fp else url
        if new_notes == notes and new_url == url:
            return "", notes, url
        return "schedule", new_notes, new_url
    if is_course_event(ev):
        new_notes, new_url = clean_legacy_notes(notes), COURSE_URL
        if new_notes == notes and new_url == url:
            return "", notes, url
        return "course", new_notes, new_url
    if is_manual_event(ev):
        new_notes = clean_manual_notes(notes)
        if new_notes == notes:
            return "", notes, url
        return "manual", new_notes, url
    if is_exam_event(ev):
        new_notes, new_url = clean_exam_notes(notes), EXAM_URL
        if new_notes == notes and new_url == url:
            return "", notes, url
        return "exam", new_notes, new_url
    return "", notes, url


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--days", type=int, default=1095,
                        help="scan this many days before and after today")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    now = dt.datetime.now().replace(microsecond=0)
    start = now - dt.timedelta(days=args.days)
    end = now + dt.timedelta(days=args.days)
    events = read_events(start, end)
    changed = []
    errors = []
    planned = []
    for ev in events:
        kind, new_notes, new_url = migrated(ev)
        if not kind:
            continue
        planned.append({
            "calendar": ev["calendar"], "uid": ev["uid"], "title": ev["summary"],
            "kind": kind, "old_notes": ev["description"], "old_url": ev.get("url", ""),
            "new_notes": new_notes, "new_url": new_url,
        })

    backup_path = ""
    if planned and not args.dry_run:
        DATA.mkdir(parents=True, exist_ok=True)
        backup_path = str(DATA / ("event_notes_backup_%s.json" % now.strftime("%Y%m%d-%H%M%S")))
        Path(backup_path).write_text(json.dumps(planned, ensure_ascii=False, indent=2), encoding="utf-8")

    for item in planned:
        if args.dry_run:
            changed.append(item)
            continue
        try:
            update_event(item["calendar"], item["uid"], item["title"],
                         item["new_notes"], item["new_url"])
            changed.append(item)
        except Exception as exc:
            errors.append({"calendar": item["calendar"], "uid": item["uid"],
                           "title": item["title"], "error": str(exc)})

    summary = {
        "scanned": len(events),
        "changed": len(changed),
        "errors": errors,
        "backup": backup_path,
        "dry_run": args.dry_run,
        "counts": {
            "schedule": sum(1 for x in changed if x["kind"] == "schedule"),
            "course": sum(1 for x in changed if x["kind"] == "course"),
            "exam": sum(1 for x in changed if x["kind"] == "exam"),
            "manual": sum(1 for x in changed if x["kind"] == "manual"),
        },
    }
    if args.json:
        print(json.dumps(summary, ensure_ascii=False))
    else:
        print("scanned=%d changed=%d errors=%d %s" % (
            summary["scanned"], summary["changed"], len(errors), summary["counts"]))
        if backup_path:
            print("backup=" + backup_path)
    return 0 if not errors else 1


if __name__ == "__main__":
    sys.exit(main())
