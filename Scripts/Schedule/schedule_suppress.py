#!/usr/bin/env python3
"""Persistent "the user removed this" list for the schedule pipeline.

Without this file a removed item comes straight back on the next nightly run,
because the same chat message is still inside the 24-hour window.  Entries are
scoped to a date when one is known (a weekly class is a new instance next
week); date-less pending items are remembered for a limited number of days.
"""
import datetime as dt
import json
import re
from pathlib import Path

from schedule_rules import content_key, is_during_class

DATA_DIR = Path.home() / 'Documents/auto-command/data'
SUPPRESS_PATH = DATA_DIR / 'schedule_suppressed.json'
KEEP_DAYS = 60


def _now():
    return dt.datetime.now().replace(microsecond=0)


def load_suppressed(path=None):
    path = Path(path) if path else SUPPRESS_PATH
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except Exception:
        return []
    if not isinstance(data, list):
        return []
    cutoff = _now() - dt.timedelta(days=KEEP_DAYS)
    keep = []
    for item in data:
        if not isinstance(item, dict):
            continue
        try:
            removed = dt.datetime.fromisoformat(str(item.get('removed_at', '')))
        except Exception:
            removed = None
        if removed and removed < cutoff:
            continue
        keep.append(item)
    return keep


def save_suppressed(items, path=None):
    path = Path(path) if path else SUPPRESS_PATH
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(items, ensure_ascii=False, indent=2), encoding='utf-8')


def add_suppressed(title, start='', calendar='', source='', reason='', path=None):
    """Record one removal; returns True when a new record was written."""
    key = content_key(title)
    if not key:
        return False
    day = (start or '')[:10]
    items = load_suppressed(path)
    for item in items:
        if item.get('key') != key:
            continue
        if (item.get('date') or '') != day:
            continue
        if (item.get('calendar') or '') != (calendar or ''):
            continue
        return False
    items.append({
        'key': key,
        'title': title,
        'date': day,
        'calendar': calendar or '',
        'source': source or '',
        'reason': reason or '用户在日程报告中移除',
        'removed_at': _now().isoformat(),
    })
    save_suppressed(items, path)
    return True


def is_suppressed(title, start='', calendar='', path=None):
    """True when this item was removed by the user and must not come back.

    A removal is scoped by content key and, when both sides know one, by date.
    Calendar names are deliberately ignored: a user who moved or removed an
    event must not see it recreated just because the calendar differs.
    """
    key = content_key(title)
    if not key:
        return False
    day = (start or '')[:10]
    for item in load_suppressed(path):
        if item.get('key') != key:
            continue
        rec_day = item.get('date') or ''
        if rec_day and day and rec_day != day:
            # A 当堂 item may be anchored to a class on the next morning;
            # allow a one-day drift so the removal still sticks.
            delta = 99
            try:
                delta = abs((dt.date.fromisoformat(day) - dt.date.fromisoformat(rec_day)).days)
            except Exception:
                pass
            if not (delta <= 1 and is_during_class(title)):
                continue
        return True
    return False


def remove_suppressed(title, start='', calendar='', path=None):
    key = content_key(title)
    day = (start or '')[:10]
    items = load_suppressed(path)
    kept = [item for item in items
            if not (item.get('key') == key
                    and (not day or not item.get('date') or item.get('date') == day)
                    and (not calendar or not item.get('calendar') or item.get('calendar') == calendar))]
    save_suppressed(kept, path)
    return len(kept) != len(items)


def main():
    import argparse
    ap = argparse.ArgumentParser(description='Manage the schedule removal list')
    ap.add_argument('action', choices=['add', 'remove', 'list'])
    ap.add_argument('--title', default='')
    ap.add_argument('--start', default='')
    ap.add_argument('--calendar', default='')
    ap.add_argument('--source', default='')
    ap.add_argument('--reason', default='')
    args = ap.parse_args()
    if args.action == 'list':
        print(json.dumps(load_suppressed(), ensure_ascii=False, indent=2))
    elif args.action == 'add':
        print(json.dumps({'ok': add_suppressed(args.title, args.start, args.calendar,
                                                args.source, args.reason)}, ensure_ascii=False))
    else:
        print(json.dumps({'ok': remove_suppressed(args.title, args.start, args.calendar)},
                         ensure_ascii=False))


if __name__ == '__main__':
    main()
