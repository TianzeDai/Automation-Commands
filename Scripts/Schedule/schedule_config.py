#!/usr/bin/env python3
"""Per-category settings for the chat schedule extraction.

The native app writes ``~/Documents/auto-command/data/schedule_category_settings.json``
from 设置 → 自动化项目 → 聊天日程提取.  Each row maps one logical schedule
category (课程与考试 / 作业 / 个人) to a system Calendar name and a list of
reminder offsets in minutes relative to the event start.

The file is optional: when it is missing, the historical behaviour is kept
(events are written into the calendar with the same name as the category and
the reminder design is inferred from similar existing events).
"""
import json
from pathlib import Path

HOME = Path.home()
CONFIG = HOME / "Documents/auto-command/data/schedule_category_settings.json"

CATEGORIES = ("课程与考试", "作业", "个人")
DEFAULT_REMINDERS = {
    "课程与考试": [-60],
    "作业": [-180, -60],
    "个人": [-20],
}

# Reminders supported by cal_add3.applescript / cal_update_full.applescript.
MAX_REMINDERS = 3
MAX_OFFSET_MINUTES = 60 * 24 * 30

_cache = None


def _read_rows():
    try:
        data = json.loads(CONFIG.read_text(encoding="utf-8"))
    except Exception:
        return None
    rows = data.get("categories") if isinstance(data, dict) else None
    if not isinstance(rows, list):
        return None
    return rows


def _load():
    global _cache
    if _cache is not None:
        return _cache
    configured = False
    calendars = {name: name for name in CATEGORIES}
    reminders = {}
    rows = _read_rows()
    if rows is not None:
        configured = True
        for row in rows:
            if not isinstance(row, dict):
                continue
            category = (row.get("category") or "").strip()
            if category not in CATEGORIES:
                continue
            calendar = (row.get("calendar") or "").strip()
            if calendar:
                calendars[category] = calendar
            if "reminders" not in row:
                continue
            values = []
            for value in row.get("reminders") or []:
                try:
                    minutes = int(value)
                except (TypeError, ValueError):
                    continue
                if abs(minutes) > MAX_OFFSET_MINUTES:
                    continue
                values.append(minutes)
            reminders[category] = sorted(set(values))[:MAX_REMINDERS]
    _cache = (configured, calendars, reminders)
    return _cache


def reload():
    """Drop the cache, e.g. after the app rewrote the settings file."""
    global _cache
    _cache = None


def is_configured():
    return _load()[0]


def calendar_for(category):
    """System Calendar name that should receive one logical category."""
    _, calendars, _ = _load()
    return calendars.get(category or "", category or "")


def category_for_calendar(calendar):
    """Best-effort reverse mapping used when reading existing events."""
    _, calendars, _ = _load()
    for category, name in calendars.items():
        if name == calendar:
            return category
    return calendar if calendar in CATEGORIES else ""


def target_calendar(value):
    """Accept a logical category or a system calendar and return the target."""
    if not value:
        return value
    if value in CATEGORIES:
        return calendar_for(value)
    _, calendars, _ = _load()
    if value in calendars.values():
        return value
    return value


def reminders_for(category):
    """Configured reminder offsets, or ``None`` when the user has not set any.

    ``[]`` is a real setting meaning "do not add a calendar alarm".
    """
    configured, _, reminders = _load()
    if not configured or category not in reminders:
        return None
    return list(reminders[category])


def all_calendars():
    """Calendars that must be read: every target plus every legacy category.

    Keeping the legacy names lets an event written before the user changed the
    mapping still be found and updated/moved instead of duplicated.
    """
    _, calendars, _ = _load()
    names = set(calendars.values()) | set(CATEGORIES)
    return sorted(name for name in names if name)


def describe_reminders(offsets):
    """Human readable reminder summary used in tests and calendar notes."""
    parts = []
    for offset in sorted(set(offsets or [])):
        minutes = abs(int(offset))
        if minutes == 0:
            parts.append("日程开始时")
            continue
        if minutes % 1440 == 0:
            label = "%d天" % (minutes // 1440)
        elif minutes % 60 == 0:
            label = "%d小时" % (minutes // 60)
        else:
            label = "%d分钟" % minutes
        parts.append(("提前" if offset < 0 else "延后") + label)
    return "、".join(parts)
