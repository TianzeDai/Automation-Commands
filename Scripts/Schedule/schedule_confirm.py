#!/usr/bin/env python3
"""Confirm one pending/voluntary item and write it to Calendar.

The confirmation window lets the user edit the time, calendar and location.
The detailed requirements found by the “再审核” step are written into the
event notes together with the time and place.

The system calendar and the reminders come from the per-category settings written
by 设置 → 自动化项目 → 聊天日程提取.  When the user has not saved a category
setting yet, the old behaviour is kept and the reminder design is inferred from
similar events already on the calendar (same kind and similar title/course or
place), falling back to 20 minutes before for ordinary events, 1 day + 1 hour
for exams and 3 hours + 1 hour for DDLs.

The location is taken from the user's edit, the pending report row, or the
original chat evidence, in that order.  It is never dropped silently again.
"""
import datetime as dt
import hashlib
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))

from schedule_rules import (  # noqa: E402
    alarm_rule_note, alarm_times, clean_location, ddl_title, event_alarm_kind,
    extract_location, normalize_requirements, parse_alarm_tokens,
    resolve_event_extras, strip_schedule_prefix,
)
from schedule_suppress import remove_suppressed  # noqa: E402
from schedule_config import (  # noqa: E402
    all_calendars, calendar_for, category_for_calendar, reminders_for,
)

REPORT = Path.home() / "Documents/auto-command/data/schedule_report.json"
CALENDARS = ("课程与考试", "作业", "个人")
US, RS = "\x1f", "\x1e"


def iso(d):
    return d.strftime("%Y-%m-%dT%H:%M:%S")


def parse(s):
    for f in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M"):
        try:
            return dt.datetime.strptime(s, f)
        except Exception:
            pass
    raise ValueError("bad date")


def read_calendar_events(start, end):
    """Read the three owned calendars with locations and alarm offsets."""
    p = subprocess.run(
        ["osascript", str(ROOT / "applescript/cal_list.applescript"),
         iso(start), iso(end)] + all_calendars(),
        capture_output=True, text=True, timeout=180)
    if p.returncode != 0:
        return []
    events = []
    for rec in p.stdout.split(RS):
        fields = rec.strip("\n").split(US)
        if len(fields) < 6:
            continue
        start_text = fields[3]
        events.append({
            "calendar": fields[0],
            "summary": fields[2],
            "start": start_text,
            "end": fields[4],
            "location": fields[6] if len(fields) > 6 else "",
            "alarm_offsets": parse_alarm_tokens(fields[7], start_text) if len(fields) > 7 else [],
            "kind": event_alarm_kind(fields[2]),
        })
    return events


def report_item(title, source):
    try:
        data = json.loads(REPORT.read_text(encoding="utf-8"))
    except Exception:
        return {}
    candidates = []
    for key in ("pending", "skipped"):
        for row in data.get(key, []) or []:
            if not isinstance(row, dict) or row.get("title") != title:
                continue
            if source and (row.get("source") or "") != source:
                continue
            candidates.append(row)
    return candidates[0] if candidates else {}


def main():
    mode, cal, title, when, source = sys.argv[1:6]
    item_title = sys.argv[6] if len(sys.argv) > 6 else title
    requested_end = sys.argv[7] if len(sys.argv) > 7 and sys.argv[7] else ""
    location_arg = sys.argv[8] if len(sys.argv) > 8 else ""
    requirements_arg = sys.argv[9] if len(sys.argv) > 9 else ""
    sel = parse(when)
    now = dt.datetime.now().replace(microsecond=0)
    # The confirmation window passes the logical category (课程与考试/作业/个人);
    # the settings page maps it to the user's system Calendar.
    category = cal if cal in CALENDARS else category_for_calendar(cal)
    if category not in CALENDARS:
        raise SystemExit("日历不在允许范围")
    target_calendar = calendar_for(category)

    item = report_item(item_title, source)
    evidence = (item.get("evidence") or "") if isinstance(item, dict) else ""
    content = strip_schedule_prefix(title) or title
    location = clean_location(
        location_arg
        or (item.get("location") if isinstance(item, dict) else "")
        or extract_location(title, evidence, item.get("note", "") if isinstance(item, dict) else "")
    )
    requirements = normalize_requirements(
        requirements_arg
        or (item.get("requirements") if isinstance(item, dict) else "")
        or (item.get("requirement") if isinstance(item, dict) else "")
    )

    if mode == "deadline":
        # A deadline is the instant the user picked: the event sits exactly on
        # it (no fake 1-hour block), and the title never repeats the clock.
        start = end = sel
        final = ddl_title(content)
        alarm_base = end
        kind = "ddl"
    else:
        start = sel
        end = parse(requested_end) if requested_end else sel + dt.timedelta(hours=2)
        if end < start:
            end = start + dt.timedelta(hours=2)
        final = content
        alarm_base = start
        kind = event_alarm_kind(content, category, evidence)

    # Look at similar events in the user's calendar so the new item inherits
    # the same location/reminder pattern instead of being written bare.
    events = []
    try:
        events = read_calendar_events(start - dt.timedelta(days=60),
                                      end + dt.timedelta(days=60))
    except Exception:
        pass
    probe = {
        "title": item_title or content,
        "category": category,
        "calendar": target_calendar,
        "kind": kind,
        "location": location,
    }
    extras = resolve_event_extras(probe, events)
    if not location:
        location = extras.get("location", "")
    configured_reminders = reminders_for(category)
    if configured_reminders is not None:
        extras["alarm_offsets"] = configured_reminders
        extras["alarm_source"] = "config"
    offsets = extras.get("alarm_offsets") or []
    alarms = alarm_times(alarm_base, offsets, now,
                         late_minutes=5 if mode == "deadline" else 1,
                         fallback=configured_reminders is None)
    rule_note = alarm_rule_note(extras)

    fp_src = f"confirm|{category}|{content}|{sel.date()}"
    fp = "DSH-NIGHTLY:" + hashlib.sha1(fp_src.encode()).hexdigest()[:16]
    if mode == "deadline":
        time_note = f"截止：{end:%Y-%m-%d %H:%M}"
    elif start.date() == end.date():
        time_note = f"时间：{start:%Y-%m-%d %H:%M}–{end:%H:%M}"
    else:
        time_note = f"时间：{start:%Y-%m-%d %H:%M}–{end:%Y-%m-%d %H:%M}"
    notes = f"{fp}\n用户确认后写入。\n{time_note}"
    if location:
        notes += f"\n地点：{location}"
    if requirements:
        notes += "\n详细要求："
        for line in requirements.split("\n"):
            notes += f"\n• {line}"
    elif evidence:
        # Even without a successful review, the original wording is more
        # useful in the calendar than silently dropping the requirement.
        notes += f"\n详细要求（原文）：\n{evidence.strip()}"
    notes += f"\n来源：{source}"
    if rule_note:
        notes += f"\n提醒：{rule_note}"
    if mode == "deadline":
        notes += "\nDDL：截止时刻本身；不代做、不提交。"

    args = ["osascript", str(ROOT / "applescript/cal_add3.applescript"),
            target_calendar, final, iso(start), iso(end), location, notes]
    args += [iso(a) for a in alarms] + [""] * (3 - len(alarms))
    p = subprocess.run(args, capture_output=True, text=True, timeout=90)
    if p.returncode != 0:
        raise SystemExit((p.stderr or p.stdout).strip())

    # Remove from report and record the confirmation.
    try:
        data = json.loads(REPORT.read_text(encoding="utf-8"))
        for key in ("pending", "skipped"):
            data[key] = [x for x in data.get(key, []) if x.get("title") != item_title]
        data.setdefault("created", []).append({
            "title": final,
            "calendar": category,
            "start": iso(start),
            "end": iso(end),
            "location": location,
            "requirements": requirements,
            "alarms": [iso(a) for a in alarms],
            "alarm_note": rule_note or "用户在确认窗口中添加",
        })
        REPORT.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    except Exception as e:
        print("calendar ok; report update failed:", e)

    # Re-adding an item must also clear its old "removed" record.
    try:
        remove_suppressed(item_title)
    except Exception:
        pass
    print("ok")


if __name__ == "__main__":
    main()
