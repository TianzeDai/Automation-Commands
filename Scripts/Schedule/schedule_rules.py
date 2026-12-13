#!/usr/bin/env python3
"""Deterministic campus-schedule rules shared by the schedule tools.

The DeepSeek prompts explain these rules to the model, but the model is not the
only line of defence: the same rules are applied here in code so a known idiom
such as "当堂提交" can never silently become a 20:00 DDL again.

"当堂" (and its variants 随堂 / 堂上 / 课上 / 课堂 / 上课时 / 当场 / 现场) means
"when this class starts".  It therefore has to be anchored to the matching
course's class-start time from the calendar, never to a default clock time.
"""
import datetime as dt
import math
import re
from collections import Counter

# ---------------------------------------------------------------------------
# Vocabulary
# ---------------------------------------------------------------------------

DURING_CLASS_RE = re.compile(
    r'当堂|随堂|堂上|课上|课堂(?:上|开始|开始时)?|上课(?:时|开始|开始时)?|当场|现场'
)
# Words that mean "this is a point-in-time deadline", not a time span.
SUBMIT_RE = re.compile(r'提交|上交|交作业|交报告|截止|DDL|ddl|交(?:$|[\s。；;，,）)])')
# Words that mean "this is an activity occupying the class".
QUIZ_RE = re.compile(r'测验|测试|小测|考试|听写|默写|练习|汇报|展示|答辩|实验')
CLOCK_RE = re.compile(
    r'(?<!\d)(\d{1,2})\s*[:：]\s*(\d{2})(?!\d)'
    r'|(?<!\d)(\d{1,2})\s*[点时](?:半|(?:\d{1,2})\s*分)?'
)
WEEKDAY_CN = '一二三四五六日'


def normalize_text(value):
    return re.sub(r'[\s\u3000]+', '', value or '')


# The one and only DDL title format: "⏰ 截止｜内容".  The deadline clock is
# carried by the calendar event itself (start/end), never by the visible text,
# so the title does not repeat the time the calendar already shows.
DDL_TITLE_FORMAT = '⏰ 截止｜%s'
# "⏰" plus an optional short label (a clock, "DDL", a date word …) and the bar.
# The label is optional because the current format has none in front of 截止.
_DDL_PREFIX_RE = re.compile(r'^⏰\s*[^｜|]{0,24}?[｜|]\s*')


def ddl_title(content):
    """Canonical DDL event title: ``⏰ 截止｜内容`` (no clock time)."""
    return DDL_TITLE_FORMAT % (content or '').strip()


def strip_schedule_prefix(title):
    """Remove any generated '⏰ 20:00截止｜' / '⏰ 截止｜' style prefix."""
    s = (title or '').strip()
    s = _DDL_PREFIX_RE.sub('', s)
    s = re.sub(r'^(?:【🚩DDL】|🚩DDL[｜|]|⏰\s*DDL\s*[｜|])\s*', '', s)
    return s.strip()


_PAREN_RE = re.compile(r'[（(][^）)]*[）)]')

# ---------------------------------------------------------------------------
# Location
# ---------------------------------------------------------------------------

_LOCATION_LABEL_RE = re.compile(
    r'(?:地点|地址|上课地点|活动地点|教室)\s*[:：]\s*([^\n]{2,60})'
)
_LOCATION_BUILDING_RE = re.compile(
    r'((?:[一二三四五六七八九十\d]+教(?:学楼)?|综合楼|逸夫楼|教学楼|实验楼'
    r'|学生综合服务楼|图书馆|体育馆|游泳馆|运动场|操场|大礼堂|报告厅'
    r'|活动中心|食堂)\s*[A-Za-z]?\s*\d{1,4}\s*(?:室|教室)?)'
)
_LOCATION_VENUE_RE = re.compile(
    r'((?:东|西|南|北|新|老)?(?:体育馆|游泳馆|图书馆|大礼堂|报告厅'
    r'|活动中心|运动场|操场|食堂)(?:[^\s，。；;、（(]{0,10}(?:馆|场|室))?)'
)
_LOCATION_SPACE_RE = re.compile(
    r'([\u4e00-\u9fff]{2,12}(?:楼|馆|厅|场|中心)[^\n，。；;、（(]{0,12}'
    r'\d{1,4}\s*(?:室|教室)?)'
)
_LOCATION_ROOM_RE = re.compile(r'([\u4e00-\u9fff]{2,12}\d{1,4}\s*室)')
_LOCATION_ONLINE_RE = re.compile(r'((?:腾讯会议|雨课堂|钉钉|Zoom|腾讯课堂|学习通|线上(?:会议)?))')


def clean_location(value):
    """Normalise one location string and drop trailing chat prose."""
    s = (value or '').strip()
    s = re.sub(r'^(?:地点|地址|上课地点|活动地点|教室)\s*[:：]\s*', '', s)
    s = re.sub(r'^(?:在|于|到|去)\s*', '', s)
    # “综合楼101于12月8日12:30……” must stop at the date, not swallow it.
    s = re.split(r'(?=于\s*\d{1,2}\s*月|\s+进行|\s+要求|[，。；;])', s)[0]
    s = re.sub(r'\s+', ' ', s).strip(' ，。；;、:：')
    s = re.sub(r'^(?:在|于)\s*', '', s)
    if len(s) > 40:
        s = s[:40].strip()
    if s in ('', '教室', '地点', '地址', '楼', '馆', '厅', '场'):
        return ''
    return s


def extract_location(*texts):
    """Find an explicit campus location in chat evidence.

    The model is asked to return a location field, but OCR text and older
    pending rows only carry it inside ``evidence``.  These patterns are the
    deterministic fallback so a confirmed item never loses a place such as
    “综合楼101” or “四教A201”.
    """
    text = ' '.join(str(t or '') for t in texts)
    if not text.strip():
        return ''
    for regex in (_LOCATION_LABEL_RE, _LOCATION_BUILDING_RE, _LOCATION_VENUE_RE,
                  _LOCATION_SPACE_RE, _LOCATION_ROOM_RE, _LOCATION_ONLINE_RE):
        for match in regex.finditer(text):
            candidate = clean_location(match.group(1))
            if candidate:
                return candidate
    return ''


_REQUIREMENT_BULLET_RE = re.compile(r'^\s*(?:[-*•·]|\d{1,2}\s*[.、)])\s*')


def normalize_requirements(value):
    """Turn a model's requirement list into one clean newline-separated string.

    The re-review prompt may return a JSON array or a single string.  Calendar
    notes and the card both consume the same canonical form, so bullet markers
    and duplicates are removed here instead of in two different places.
    """
    if value is None:
        return ''
    if isinstance(value, (list, tuple, set)):
        chunks = []
        for entry in value:
            if isinstance(entry, dict):
                entry = entry.get('text') or entry.get('requirement') or ''
            chunks.append(str(entry))
    else:
        chunks = [str(value)]
    lines = []
    seen = set()
    for chunk in chunks:
        for raw in chunk.splitlines():
            line = _REQUIREMENT_BULLET_RE.sub('', raw).strip()
            if not line or line in seen:
                continue
            seen.add(line)
            lines.append(line)
    return '\n'.join(lines)[:2000]


def content_key(title):
    """Collapse '⏰ 20:00截止｜…当堂交' and '…' to the same comparison key."""
    s = strip_schedule_prefix(title)
    s = _PAREN_RE.sub('', s)
    s = re.sub(r'⏰|\d{1,2}\s*[:：]\s*\d{2}\s*截止', '', s)
    s = re.sub(r'当堂|随堂|堂上|课上|课堂|当场|现场', '', s)
    s = re.sub(r'提交|上交|补交|截止|DDL|ddl|作业|任务', '', s)
    s = re.sub(r'交$', '', s)
    return re.sub(r'[^\u4e00-\u9fffA-Za-z0-9]', '', s).lower()


def has_clock(value):
    return bool(CLOCK_RE.search(value or ''))


def has_clock_near_class_word(value, window=32):
    """True when a real clock time sits next to the 当堂 phrase.

    Chat OCR often carries a timestamp such as 19:20 on a different line; that
    must not stop us from resolving "当堂" to the class start.  Standalone
    leading timestamps are removed before looking for a real clock.
    """
    text = value or ''
    # A bare clock that ends a line is a chat timestamp, not a schedule time.
    text = re.sub(r'(?m)(?<!\d)\d{1,2}:\d{2}(?::\d{2})?(?=\s*$)', '', text)
    text = re.sub(r'(?m)^\s*\d{1,2}:\d{2}(?::\d{2})?\s*$', '', text)
    for m in DURING_CLASS_RE.finditer(text):
        left = max(0, m.start() - window)
        right = min(len(text), m.end() + window)
        if has_clock(text[left:right]):
            return True
    return False


def is_during_class(value):
    return bool(DURING_CLASS_RE.search(value or ''))


def is_submission(value):
    return bool(SUBMIT_RE.search(value or ''))


def is_quiz_or_experiment(value):
    return bool(QUIZ_RE.search(value or ''))


def should_anchor_to_class(title, evidence):
    """Only override the model when it is a 当堂 item without a literal clock."""
    text = (title or '') + ' ' + (evidence or '')
    return is_during_class(text) and not has_clock_near_class_word(text)


# ---------------------------------------------------------------------------
# Course matching
# ---------------------------------------------------------------------------

_COURSE_NOISE_RE = re.compile(
    r'预习报告|实验报告|设计实验|报告册|报告|作业|任务|提交|上交|补交|订正'
    r'|截止|当堂|随堂|堂上|课上|课堂|复习|预习|PPT|ppt|汇报|材料|考试|测验'
)
_SECTION_RE = re.compile(r'第?\s*\d+\s*[-–—~至]\s*\d+\s*节')
_WEEK_RE = re.compile(r'第?\s*\d+\s*周')
_PAREN_RE = re.compile(r'[（(][^）)]*[）)]')


def course_core(value):
    """Reduce a title to the part that identifies the course."""
    s = strip_schedule_prefix(value)
    s = _PAREN_RE.sub('', s)
    s = _SECTION_RE.sub('', s)
    s = _WEEK_RE.sub('', s)
    s = _COURSE_NOISE_RE.sub('', s)
    return re.sub(r'[^\u4e00-\u9fffA-Za-z0-9]', '', s)


def _common_prefix_len(a, b):
    limit = min(len(a), len(b))
    i = 0
    while i < limit and a[i] == b[i]:
        i += 1
    return i


def _as_dt(value):
    if not value:
        return None
    if isinstance(value, dt.datetime):
        return value
    try:
        return dt.datetime.fromisoformat(str(value).replace('Z', ''))
    except Exception:
        try:
            return dt.datetime.strptime(str(value)[:16], '%Y-%m-%dT%H:%M')
        except Exception:
            return None


def course_anchor_events(events):
    """Timed events in 课程与考试 usable as a 当堂 anchor."""
    anchors = []
    for ev in events or []:
        if ev.get('calendar') != '课程与考试':
            continue
        summary = ev.get('summary', '')
        if not summary or '截止' in summary or 'DDL' in summary:
            continue
        start = _as_dt(ev.get('start'))
        end = _as_dt(ev.get('end'))
        if not start or not end or end <= start:
            continue
        # All-day boards are not class meetings.
        if start.hour == 0 and start.minute == 0 and end.hour == 23 and end.minute >= 59:
            continue
        anchors.append({
            'calendar': ev.get('calendar', '课程与考试'),
            'summary': summary,
            'start': start,
            'end': end,
            'uid': ev.get('uid', ''),
        })
    return anchors


def match_course(title, anchors, anchor_date=None, now=None, max_days=21):
    """Find the class meeting that a 当堂 item belongs to.

    Matching uses the longest shared prefix of the cleaned titles (plus a bonus
    for containment), then prefers the occurrence closest to anchor_date.
    """
    core = course_core(title)
    if len(core) < 4:
        return None
    base_day = anchor_date or (now or dt.datetime.now()).date()
    best = None
    for anchor in anchors or []:
        acore = course_core(anchor['summary'])
        if len(acore) < 2:
            continue
        contained = acore in core or core in acore
        prefix = _common_prefix_len(core, acore)
        if not contained and prefix < 4:
            continue
        if contained and prefix < 2:
            continue
        score = prefix + (6 if contained else 0)
        day = anchor['start'].date()
        distance = abs((day - base_day).days)
        # Prefer the class on the same day or the next one, not a past week.
        if day < base_day - dt.timedelta(days=1):
            distance += 4
        if distance > max_days:
            continue
        key = (score, -distance, -abs((anchor['start'] - (now or dt.datetime.now())).total_seconds()))
        if best is None or key > best[0]:
            best = (key, anchor)
    if best:
        return best[1]
    # Lab-report fallback: a title such as “XX 实验预习报告当堂交” names the
    # experiment but not the course.  If that day has exactly one lab course,
    # it is the class the report is handed in at.
    if is_during_class(title) and re.search(r'实验|预习报告|实验报告', title):
        same_day = [a for a in anchors or []
                    if a['start'].date() == base_day and '实验' in a['summary']]
        distinct = {a['summary'] for a in same_day}
        if len(distinct) == 1:
            return same_day[0]
        nearby = [a for a in anchors or []
                  if 0 <= (a['start'].date() - base_day).days <= 2 and '实验' in a['summary']]
        distinct_near = {a['summary'] for a in nearby}
        if len(distinct_near) == 1:
            return min(nearby, key=lambda a: a['start'])
    return None


def resolve_class_time(title, evidence, anchor_date, anchors, now=None):
    """Return start/end/kind for a 当堂 item, or None when no class matches."""
    course = match_course(title, anchors, anchor_date, now)
    if not course:
        return None
    text = (title or '') + ' ' + (evidence or '')
    if is_quiz_or_experiment(text) and not is_submission(text):
        kind = 'event'
    elif is_submission(text):
        kind = 'ddl'
    elif is_quiz_or_experiment(text):
        kind = 'event'
    else:
        kind = 'event'
    start = course['start']
    end = start if kind == 'ddl' else course['end']
    return {
        'start': start,
        'end': end,
        'kind': kind,
        'course': course['summary'],
        'course_start': course['start'],
        'course_end': course['end'],
    }


def describe_anchor(rule):
    course = rule.get('course', '')
    start = rule.get('start')
    if not isinstance(start, dt.datetime):
        return course
    return '%s %s' % (course, start.strftime('%m-%d %H:%M'))


# ---------------------------------------------------------------------------
# Reminder design rules
# ---------------------------------------------------------------------------
#
# The app already had three de-facto reminder patterns in Calendar:
#   * courses / ordinary timed events: 20 minutes before;
#   * exams: 1 day and 1 hour before;
#   * DDLs: 3 hours and 1 hour before.
# A confirmed pending item used to be written with no alarms at all, so it did
# not look like the similar events already on the user's calendar.  These
# helpers first look for similar events (same kind and same title/course or
# same place) and reuse the offsets they share, then fall back to the pattern
# above.

FALLBACK_ALARM_OFFSETS = {
    'ddl': (-180, -60),
    'exam': (-1440, -60),
    'event': (-20,),
}

ALARM_KIND_LABEL = {'ddl': 'DDL', 'exam': '考试', 'event': '普通日程'}


def parse_alarm_tokens(value, start):
    """Turn AppleScript alarm output into offsets in minutes from ``start``.

    ``cal_list.applescript`` emits tokens such as ``rel:-20`` and
    ``abs:2026-12-08T12:10:00``.  A plain list/tuple is also accepted so tests
    and callers can pass offsets directly.
    """
    if not value:
        return []
    if isinstance(value, (list, tuple, set)):
        offsets = []
        for item in value:
            try:
                offsets.append(int(item))
            except (TypeError, ValueError):
                continue
        return sorted(set(offsets))
    start_dt = _as_dt(start)
    offsets = []
    for token in str(value).replace(',', ';').split(';'):
        token = token.strip()
        if not token:
            continue
        if token.startswith('rel:'):
            try:
                offsets.append(int(round(float(token[4:].strip()))))
            except ValueError:
                continue
        elif token.startswith('abs:'):
            if not start_dt:
                continue
            try:
                when = dt.datetime.fromisoformat(token[4:].strip())
            except ValueError:
                continue
            offsets.append(int(round((when - start_dt).total_seconds() / 60.0)))
        else:
            try:
                offsets.append(int(round(float(token))))
            except ValueError:
                continue
    return sorted(set(offsets))


def event_alarm_kind(title, category='', mode=''):
    if mode == 'deadline':
        return 'ddl'
    raw = title or ''
    # The generated DDL prefix (“⏰ 20:00截止｜…”) must be detected before
    # strip_schedule_prefix removes the word 截止.
    if '截止' in raw or 'DDL' in raw or raw.startswith('⏰'):
        return 'ddl'
    text = strip_schedule_prefix(raw)
    if re.search(r'考试|结业|期末|期中|补考|机考|口试|统考', text):
        return 'exam'
    return 'event'


def fallback_alarm_offsets(kind):
    return list(FALLBACK_ALARM_OFFSETS.get(kind or 'event', FALLBACK_ALARM_OFFSETS['event']))


def _title_similarity(candidate, other):
    a = content_key(candidate or '')
    b = content_key(other or '')
    if not a or not b:
        return 0
    if a == b:
        return 10
    if min(len(a), len(b)) >= 4 and (a in b or b in a):
        return 7
    prefix = _common_prefix_len(a, b)
    if prefix >= 4:
        return 4
    return 0


def item_alarm_kind(item):
    raw = item.get('kind') or ''
    if raw in ('ddl', 'exam'):
        return raw
    return event_alarm_kind(item.get('title') or item.get('content') or '',
                            item.get('calendar', ''))


def similar_event_score(item, event):
    """How strongly an existing calendar event resembles the new item."""
    kind = item_alarm_kind(item)
    other_kind = event.get('kind') or event_alarm_kind(
        event.get('summary', ''), event.get('calendar', ''))
    if kind != other_kind:
        return 0
    title = item.get('title') or item.get('content') or ''
    summary = event.get('summary') or event.get('title') or ''
    score = _title_similarity(title, summary)
    loc_a = clean_location(item.get('location'))
    loc_b = clean_location(event.get('location'))
    if loc_a and loc_b and normalize_text(loc_a) == normalize_text(loc_b):
        score += 3
    same_calendar = bool(item.get('calendar')) and item.get('calendar') == event.get('calendar')
    if score and same_calendar:
        score += 1
    if score == 0 and same_calendar and kind in ('ddl', 'exam'):
        # DDLs and exams share one reminder design even when the title is new.
        score = 2
    return score


def _similar_candidates(item, events):
    scored = []
    kind = item_alarm_kind(item)
    for event in events or []:
        if kind == 'ddl':
            # Older confirmed DDLs were written as a one-hour block ending at
            # the deadline; their alarm offsets are relative to the block
            # start and must not be re-used as deadline offsets.
            start = _as_dt(event.get('start'))
            end = _as_dt(event.get('end'))
            if start and end and start != end:
                continue
        score = similar_event_score(item, event)
        if score >= 2:
            scored.append((score, event))
    scored.sort(key=lambda pair: -pair[0])
    return scored


def similar_reminder_offsets(item, events):
    """Return (shared offsets, similar events) for one item.

    Only similar events that actually carry alarms can establish the design
    rule.  An old event written by the buggy confirmation path has no alarms;
    it must not outvote the complete event it duplicates.
    """
    candidates = _similar_candidates(item, events)
    if not candidates:
        return [], []
    with_alarms = [
        (score, event) for score, event in candidates
        if any(o <= 0 for o in (event.get('alarm_offsets') or []))
    ]
    if not with_alarms:
        return [], candidates
    if len(with_alarms) == 1:
        offsets = [o for o in set(with_alarms[0][1].get('alarm_offsets') or []) if o <= 0]
        return sorted(offsets), candidates

    counts = Counter()
    for _, event in with_alarms:
        for offset in set(event.get('alarm_offsets') or []):
            if offset <= 0:
                counts[offset] += 1
    threshold = max(2, math.ceil(len(with_alarms) / 2.0))
    shared = sorted(offset for offset, count in counts.items() if count >= threshold)
    return shared, candidates


def resolve_event_extras(item, events):
    """Resolve the location and the reminder offsets for a new schedule item.

    ``item`` is a plain dict with at least ``title``, ``calendar`` and
    ``kind`` (or enough title text for ``event_alarm_kind``).
    """
    kind = item_alarm_kind(item)
    offsets, candidates = similar_reminder_offsets(item, events)
    alarm_source = 'similar' if offsets else 'default'
    if not offsets:
        offsets = fallback_alarm_offsets(kind)

    location = clean_location(item.get('location'))
    location_source = 'item' if location else ''
    if not location:
        for score, event in candidates:
            if score >= 6 and clean_location(event.get('location')):
                location = clean_location(event.get('location'))
                location_source = 'similar'
                break
    return {
        'location': location,
        'location_source': location_source,
        'alarm_offsets': offsets,
        'alarm_source': alarm_source,
        'similar_count': len(candidates),
    }


def alarm_times(base, offsets, now, late_minutes=5, fallback=True):
    """Absolute alarm datetimes for ``base`` + offsets, skipping past ones.

    ``fallback=False`` is used when the user configured the reminder list for
    this schedule category: an empty list (or a list whose alarms already
    passed) must stay empty instead of silently adding a late reminder.
    """
    if not isinstance(base, dt.datetime):
        base = _as_dt(base)
    if not base:
        return []
    times = []
    for offset in offsets or []:
        try:
            when = base + dt.timedelta(minutes=int(offset))
        except (TypeError, ValueError):
            continue
        if when > now + dt.timedelta(seconds=10):
            times.append(when)
    times = sorted(set(times))
    if not times and fallback and base > now + dt.timedelta(seconds=60):
        # Confirming a schedule that starts within the normal lead time still
        # deserves a reminder; do not silently write an event with none.
        times = [now + dt.timedelta(minutes=late_minutes)]
    return times[:3]


def describe_alarm_offsets(offsets):
    parts = []
    for offset in sorted(set(int(o) for o in (offsets or []))):
        minutes = abs(offset)
        if minutes == 0:
            parts.append('日程开始时')
            continue
        if minutes % 1440 == 0:
            label = '%d天' % (minutes // 1440)
        elif minutes % 60 == 0:
            label = '%d小时' % (minutes // 60)
        else:
            label = '%d分钟' % minutes
        parts.append(('提前' if offset < 0 else '延后') + label)
    return '、'.join(parts)


def alarm_rule_note(extras):
    offsets = (extras or {}).get('alarm_offsets') or []
    if not offsets:
        return ''
    source = (extras or {}).get('alarm_source')
    if source == 'config':
        prefix = '按类别提醒设置'
    elif source == 'similar':
        prefix = '已继承相似日程的提醒'
    else:
        prefix = '按同类日程默认提醒'
    return '%s：%s' % (prefix, describe_alarm_offsets(offsets))
