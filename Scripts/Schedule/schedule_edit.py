#!/usr/bin/env python3
"""Edit, remove or dismiss one schedule shown in the schedule report.

Removal is deliberately defensive:

* the calendar event is found by UID first, then by content + date (never by an
  exact title alone), so renamed or all-day events still match;
* every list in schedule_report.json is patched (今天/明天/后天/已创建/已更新/
  待确认/已忽略), because the report page merges all of them — patching only
  "created" was why a removed row stayed visible;
* the removal is written to schedule_suppressed.json so the next nightly run
  does not recreate the item from the same chat message.
"""
import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT.parent / "Shared"))

from schedule_rules import clean_location, content_key, strip_schedule_prefix  # noqa: E402
from schedule_suppress import add_suppressed  # noqa: E402
from event_notes import clean_legacy_notes  # noqa: E402
from schedule_config import (  # noqa: E402
    all_calendars, calendar_for, category_for_calendar,
)

REPORT = Path.home() / 'Documents/auto-command/data/schedule_report.json'
CALENDARS = ['课程与考试', '作业', '个人']
REPORT_LISTS = ['created', 'updated', 'pending', 'skipped', 'today', 'tomorrow', 'day_after']
US, RS = '\x1f', '\x1e'


def iso(d):
    return d.strftime('%Y-%m-%dT%H:%M:%S')


def parse(s):
    for f in ('%Y-%m-%dT%H:%M:%S', '%Y-%m-%dT%H:%M'):
        try:
            return dt.datetime.strptime(str(s)[:19], f)
        except Exception:
            pass
    for f in ('%Y-%m-%d %H:%M:%S', '%Y-%m-%d'):
        try:
            return dt.datetime.strptime(str(s)[:19], f)
        except Exception:
            pass
    raise ValueError('bad date: %s' % s)


def entry_day(entry):
    for key in ('start', 'end'):
        value = entry.get(key)
        if value:
            return str(value)[:10]
    return ''


def entry_content_key(title):
    return content_key(title)


def _remove_matching(data, title, day=''):
    """Remove one item from every visible list; returns number of rows removed."""
    target = entry_content_key(title)
    removed = 0
    for key in REPORT_LISTS:
        rows = data.get(key)
        if not isinstance(rows, list):
            continue
        kept = []
        for row in rows:
            if not isinstance(row, dict):
                kept.append(row)
                continue
            row_key = entry_content_key(row.get('title', ''))
            row_day = entry_day(row)
            same_day = (not day or not row_day or day == row_day)
            if row_key and row_key == target and same_day:
                removed += 1
                continue
            kept.append(row)
        data[key] = kept
    return removed


def load_report():
    try:
        data = json.loads(REPORT.read_text(encoding='utf-8'))
    except Exception:
        return None
    return data if isinstance(data, dict) else None


def save_report(data):
    try:
        REPORT.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding='utf-8')
    except Exception as exc:
        raise RuntimeError('保存日程报告失败: %s' % exc)


def list_events(day):
    start = (day - dt.timedelta(days=3)).replace(hour=0, minute=0, second=0, microsecond=0)
    end = (day + dt.timedelta(days=3)).replace(hour=23, minute=59, second=59, microsecond=0)
    p = subprocess.run(['osascript', str(ROOT / 'applescript/cal_list.applescript'), iso(start), iso(end)]
                       + all_calendars(),
                       capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())
    rows = []
    for rec in p.stdout.split(RS):
        f = rec.strip('\n').split(US)
        if len(f) >= 6:
            rows.append(dict(calendar=f[0], uid=f[1], summary=f[2], start=f[3], end=f[4],
                             description=f[5], location=f[6] if len(f) > 6 else "",
                             url=f[8] if len(f) > 8 else ""))
    return rows


def _summary_matches(summary, title):
    if not summary or not title:
        return False
    a = entry_content_key(summary)
    b = entry_content_key(title)
    if a and b and a == b:
        return True
    return re.sub(r'\s+', '', strip_schedule_prefix(summary)) == re.sub(r'\s+', '', strip_schedule_prefix(title))


def find_event(cal, uid, title, start):
    """Find the calendar event behind one report row."""
    try:
        day = parse(start)
    except Exception:
        day = dt.datetime.now().replace(microsecond=0)
    events = list_events(day)
    matches = [ev for ev in events if _summary_matches(ev['summary'], title)]
    if uid:
        by_uid = [ev for ev in matches if ev['uid'] == uid]
        if by_uid:
            return by_uid[0]
        # A stale/missing UID must fall through to the content match.
    if cal:
        same_cal = [ev for ev in matches if ev['calendar'] == cal]
        if same_cal:
            matches = same_cal
    if not matches:
        return None

    def score(ev):
        try:
            delta = abs((parse(ev['start']) - day).total_seconds())
        except Exception:
            delta = 10 ** 9
        return (delta, 0 if ev['calendar'] == cal else 1)

    matches.sort(key=score)
    return matches[0]


def delete_event(cal, uid):
    if cal not in all_calendars():
        raise RuntimeError('日历不在允许范围')
    if not re.fullmatch(r'[A-Fa-f0-9\-]{8,64}', uid or ''):
        raise RuntimeError('事件 UID 无效')
    script = 'tell application "Calendar"\n tell calendar "%s"\n  delete (first event whose uid is "%s")\n end tell\nend tell' % (cal, uid)
    p = subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=60)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())


def update_event(cal, uid, title, start, end, location='', notes=''):
    p = subprocess.run(['osascript', str(ROOT / 'applescript/cal_update_full.applescript'),
                        cal, uid, title, iso(start), iso(end), notes, '', '', '', location],
                       capture_output=True, text=True, timeout=90)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())


def create_event(cal, title, start, end, location='', notes='', url=''):
    p = subprocess.run(['osascript', str(ROOT / 'applescript/cal_add3.applescript'),
                        cal, title, iso(start), iso(end), location, notes, '', '', '', url or ''],
                       capture_output=True, text=True, timeout=90)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())


def update_location_only(cal, uid, location, notes):
    p = subprocess.run(['osascript', str(ROOT / 'applescript/cal_update_location.applescript'),
                        cal, uid, location, notes],
                       capture_output=True, text=True, timeout=90)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())


def update_location_notes(notes, location):
    """The place is a calendar field; keep the note to requirements/original."""
    return clean_legacy_notes(notes)


def patch_report_location(title, start, location):
    data = load_report()
    if data is None:
        return 0
    target = entry_content_key(title)
    day = (start or '')[:10]
    changed = 0
    for key in REPORT_LISTS:
        rows = data.get(key)
        if not isinstance(rows, list):
            continue
        for row in rows:
            if not isinstance(row, dict):
                continue
            row_day = entry_day(row)
            same_day = (not day or not row_day or day == row_day)
            if entry_content_key(row.get('title', '')) == target and same_day:
                row['location'] = location
                changed += 1
    if changed:
        save_report(data)
    return changed


def patch_report_after_remove(title, start=''):
    data = load_report()
    if data is None:
        return 0
    day = (start or '')[:10]
    removed = _remove_matching(data, title, day)
    save_report(data)
    return removed


def find_report_row(title, start):
    """Return the report row that produced one visible schedule row."""
    data = load_report()
    if data is None:
        return {}
    target = entry_content_key(title)
    day = (start or '')[:10]
    for key in REPORT_LISTS:
        for row in data.get(key) or []:
            if not isinstance(row, dict):
                continue
            if entry_content_key(row.get('title', '')) != target:
                continue
            row_day = entry_day(row)
            if day and row_day and row_day != day:
                continue
            return row
    return {}


def patch_report_after_update(old_title, old_start, new_entry):
    data = load_report()
    if data is None:
        return 0
    removed = _remove_matching(data, old_title, (old_start or '')[:10])
    if new_entry:
        data.setdefault('created', []).append(new_entry)
    save_report(data)
    return removed


def remove_mode(argv):
    title, start, uid, cal = argv[2:6]
    category = cal if cal in CALENDARS else category_for_calendar(cal)
    target_calendar = calendar_for(category) if category in CALENDARS else cal
    found = find_event(target_calendar or cal, uid, title, start)
    calendar_removed = False
    if found:
        delete_event(found['calendar'], found['uid'])
        calendar_removed = True
    patched = patch_report_after_remove(title, start)
    suppressed = add_suppressed(title, start, cal or (found['calendar'] if found else ''),
                                reason='用户在日程报告中移除')
    print(json.dumps({
        'ok': True,
        'calendar_removed': calendar_removed,
        'event': found['summary'] if found else '',
        'calendar': found['calendar'] if found else '',
        'report_rows_removed': patched,
        'suppressed': suppressed,
    }, ensure_ascii=False))
    return 0


def dismiss_mode(argv):
    title = argv[2]
    source = argv[3] if len(argv) > 3 else ''
    calendar = argv[4] if len(argv) > 4 else ''
    patched = patch_report_after_remove(title)
    suppressed = add_suppressed(title, '', calendar, source=source,
                                reason='用户在日程报告中移除待确认项')
    print(json.dumps({'ok': True, 'report_rows_removed': patched, 'suppressed': suppressed},
                     ensure_ascii=False))
    return 0


def suppress_mode(argv):
    title = argv[2]
    start = argv[3] if len(argv) > 3 else ''
    calendar = argv[4] if len(argv) > 4 else ''
    suppressed = add_suppressed(title, start, calendar, reason='用户在日程报告中移除')
    print(json.dumps({'ok': True, 'suppressed': suppressed}, ensure_ascii=False))
    return 0


def update_mode(argv):
    old_title, old_start, cal, new_title, new_start, new_end = argv[2:8]
    # The location is edited in the same sheet as title/time; an omitted arg
    # keeps the event's current location (old callers stay compatible).
    new_location_arg = argv[8] if len(argv) > 8 else None
    st, en = parse(new_start), parse(new_end)
    category = cal if cal in CALENDARS else category_for_calendar(cal)
    target_calendar = calendar_for(category) if category in CALENDARS else cal
    found = find_event(target_calendar, '', old_title, old_start)
    if not found:
        raise SystemExit('找不到原事件')
    old_row = find_report_row(old_title, old_start)
    if new_location_arg is None:
        location = clean_location(found.get('location', ''))
        notes = clean_legacy_notes(found.get('description', ''))
    else:
        location = clean_location(new_location_arg)
        notes = update_location_notes(found.get('description', ''), location)
    if found['calendar'] == target_calendar:
        update_event(target_calendar, found['uid'], new_title, st, en, location, notes)
    else:
        create_event(target_calendar, new_title, st, en, location, notes, found.get('url', ''))
        delete_event(found['calendar'], found['uid'])
    new_entry = {
        'title': new_title, 'calendar': category or cal, 'start': iso(st), 'end': iso(en),
        'location': location, 'alarm_note': '用户修改',
    }
    for field in ('requirements', 'source', 'evidence'):
        value = old_row.get(field)
        if value:
            new_entry[field] = value
    if found.get('uid'):
        new_entry['uid'] = found['uid']
    if old_row.get('all_day'):
        new_entry['all_day'] = old_row['all_day']
    patch_report_after_update(old_title, old_start, new_entry)
    print(json.dumps({'ok': True, 'location': location}, ensure_ascii=False))
    return 0


def location_mode(argv):
    old_title, old_start, uid, cal, new_location = argv[2:7]
    location = clean_location(new_location)
    category = cal if cal in CALENDARS else category_for_calendar(cal)
    target_calendar = calendar_for(category) if category in CALENDARS else cal
    found = find_event(target_calendar, uid, old_title, old_start)
    if not found:
        raise SystemExit('找不到原事件')
    notes = update_location_notes(found.get('description', ''), location)
    update_location_only(found['calendar'], found['uid'], location, notes)
    patched = patch_report_location(old_title, old_start, location)
    print(json.dumps({'ok': True, 'location': location,
                      'event': found['summary'], 'report_rows': patched},
                     ensure_ascii=False))
    return 0


def main():
    if len(sys.argv) < 2:
        raise SystemExit('usage: schedule_edit.py remove|remove-pending|suppress|update|location ...')
    mode = sys.argv[1]
    if mode == 'remove':
        return remove_mode(sys.argv)
    if mode in ('remove-pending', 'dismiss'):
        return dismiss_mode(sys.argv)
    if mode == 'suppress':
        return suppress_mode(sys.argv)
    if mode == 'location':
        return location_mode(sys.argv)
    return update_mode(sys.argv)


if __name__ == '__main__':
    sys.exit(main())
