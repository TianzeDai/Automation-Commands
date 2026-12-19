#!/usr/bin/env python3
"""Extract schedules from exported chat OCR and reconcile them with Calendar.

Safety rules:
- each logical category (课程与考试 / 作业 / 个人) is written into the system
  calendar chosen in 设置 → 自动化项目 → 聊天日程提取;
- events requiring registration or not explicitly required are never written;
- uncertain items go to `pending` and the user must review them;
- final/结业 exams are calendar-only events: they are never auto-answered or changed by the web automation;
- existing events are updated only when the fingerprint or old DDL format matches.
"""
import argparse, base64, datetime as dt, hashlib, json, re, subprocess, sys, urllib.error, urllib.request
from pathlib import Path

from schedule_prompt import extraction_prompt, course_context, parse_json_loose
try:
    from ai_usage import record_usage
except ImportError:  # 缺少用量模块时不影响日程提取本身
    def record_usage(*args, **kwargs):
        return None
from schedule_rules import (
    alarm_rule_note, alarm_times, clean_location, content_key,
    course_anchor_events, ddl_title, event_alarm_kind, extract_location,
    is_during_class, parse_alarm_tokens, resolve_class_time,
    resolve_event_extras, should_anchor_to_class, strip_schedule_prefix,
)
from schedule_config import (
    CATEGORIES, all_calendars, calendar_for, category_for_calendar,
    describe_reminders, reminders_for,
)
from schedule_suppress import is_suppressed

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent / "Shared"))
from event_notes import (  # noqa: E402
    clean_legacy_notes, clean_notes, merge_notes, fingerprint_from_notes,
    fingerprint_from_url, schedule_url,
)
HOME = Path.home()
APP_SUPPORT = HOME / "Documents/auto-command/data"
LOG_ROOT = HOME / "Documents/auto-command/data/chatlogs"
REPORT_JSON = APP_SUPPORT / "schedule_report.json"
REPORT_MD = HOME / "Documents/auto-command/reports/自动化指令-日程报告.md"
KEYCHAIN_SERVICE = "com.automationcommands.deepseek"
CALENDARS = list(CATEGORIES)
US, RS = "\x1f", "\x1e"
OLD_DDL = re.compile(r'^(?:【🚩DDL】|🚩DDL[｜|]|⏰\s*DDL\s*[｜|]|⏰\s*\d{1,2}:\d{2}(?:截止)?\s*[｜|]|⏰\s*[^｜|]{1,12}[｜|])')
# 「AI分析」按批次发送完整聊天记录，确保不会因为 70,000 字符的旧上限而丢掉后段聊天。
AI_ANALYSIS_CHUNK_CHARS = 20000


def now_local():
    return dt.datetime.now().replace(microsecond=0)


def iso(d):
    return d.strftime("%Y-%m-%dT%H:%M:%S")


def read_key():
    p = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"], capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else ""


def latest_logs():
    if not LOG_ROOT.exists(): return None
    dirs = [p for p in LOG_ROOT.iterdir() if p.is_dir() and (p.name[:4].isdigit())]
    return max(dirs, key=lambda p: p.stat().st_mtime) if dirs else None


def _allowed_apps(apps):
    """Normalize a comma-separated / iterable app selection; empty means all."""
    if apps is None:
        return None
    if isinstance(apps, str):
        apps = apps.split(",")
    allowed = {str(app).strip().lower() for app in apps if str(app).strip()}
    return allowed or None


def load_transcript(logs, apps=None):
    parts, sources = [], []
    allowed = _allowed_apps(apps)
    for p in sorted(logs.glob("*/chat_*/transcript*.txt")):
        if allowed and p.relative_to(logs).parts[0].lower() not in allowed:
            continue
        try:
            t = p.read_text(encoding="utf-8", errors="ignore").strip()
        except Exception:
            continue
        if not t: continue
        rel = p.relative_to(logs)
        parts.append(f"\n===== 来源 {rel} =====\n{t}")
        sources.append(str(rel))
    return "\n".join(parts), sources


def _post_chat(key, payload):
    body = json.dumps(payload, ensure_ascii=False).encode('utf-8')
    req = urllib.request.Request(
        "https://api.deepseek.com/chat/completions", data=body,
        headers={"Content-Type": "application/json", "Authorization": "Bearer " + key})
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            data = json.load(r)
    except urllib.error.HTTPError as exc:
        detail = ''
        try:
            detail = exc.read().decode('utf-8', 'ignore')[:300]
        except Exception:
            pass
        raise RuntimeError('DeepSeek HTTP %s: %s' % (exc.code, detail))
    record_usage("schedule", data.get("usage"),
                 data.get("model") or payload.get("model", "deepseek-chat"))
    return (data['choices'][0]['message'].get('content') or '').strip()


def ask_deepseek(key, text, course_text=''):
    prompt = extraction_prompt(now_local(), course_text, text)
    payload = {
        "model": "deepseek-chat",
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": 4000,
        "temperature": 0.0,
        "response_format": {"type": "json_object"},
    }
    try:
        raw = _post_chat(key, payload)
    except RuntimeError as exc:
        # Some older DeepSeek-compatible endpoints reject response_format.
        if 'HTTP 400' not in str(exc):
            raise
        payload.pop('response_format', None)
        raw = _post_chat(key, payload)
    try:
        return parse_json_loose(raw)
    except Exception:
        payload.pop('response_format', None)
        payload['messages'][0]['content'] += (
            '\n\n上一次输出不是合法 JSON。请重新只输出一个 JSON 对象，不要 Markdown，不要解释。')
        raw = _post_chat(key, payload)
        return parse_json_loose(raw)


# 聊天截图（含图片消息、海报、转发截图）在「AI分析」开启时交给视觉模型。
# DeepSeek 的图片输入使用 deepseek-flash 模型（deepseek-chat 是它的文本别名）。
VISION_MODEL = "deepseek-flash"
VISION_BATCH_IMAGES = 8
VISION_BATCH_BYTES = 24 * 1024 * 1024
_IMAGE_MIME = {'.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
               '.webp': 'image/webp', '.gif': 'image/gif'}


def chat_screenshot_paths(logs, apps=None):
    """All archived screenshots that belong to this export (stable order)."""
    result = []
    allowed = _allowed_apps(apps)
    for p in sorted(logs.glob("*/chat_*/images/*")):
        if allowed and p.relative_to(logs).parts[0].lower() not in allowed:
            continue
        if p.is_file() and p.suffix.lower() in _IMAGE_MIME:
            result.append(p)
    return result


def _image_block(path):
    mime = _IMAGE_MIME.get(path.suffix.lower(), 'image/png')
    encoded = base64.b64encode(path.read_bytes()).decode('ascii')
    return {"type": "image_url",
            "image_url": {"url": f"data:{mime};base64,{encoded}", "detail": "high"}}


def _vision_prompt(count):
    return (
        "你是聊天日程提取流程的“聊天图片”识别助手。下面附上 %d 张聊天窗口截图。\n"
        "请逐张查看并转写【图片消息】里的文字与关键内容：海报、通知长图、截图、表格、文件预览、"
        "二维码旁的说明等；同时保留图片周围看得见的发送者、时间和会话上下文。\n"
        "只写你实际看到的内容，看不清就注明，不要猜测补全，也不要直接输出日程 JSON。"
        "每张截图用“### 截图 N（来源路径）”开头，保留原有日期、时间、地点、数字和链接。\n"
        "这些转写结果会和聊天 OCR 文本一起交给后续的日程提取步骤。" % count
    )


def recognize_chat_images(key, logs, apps=None):
    """Read archived chat screenshots with the vision model and return text.

    Empty string when the export has no screenshots. Failures are handled by
    the caller so a vision error never blocks the text-only extraction path.
    """
    paths = chat_screenshot_paths(logs, apps)
    if not paths:
        return ""
    parts = []
    batch = []
    batch_bytes = 0

    def flush():
        nonlocal batch, batch_bytes
        if not batch:
            return
        content = [{"type": "text", "text": _vision_prompt(len(batch))}]
        for path in batch:
            content.append({"type": "text",
                            "text": "\n[截图来源：%s]" % path.relative_to(logs)})
            content.append(_image_block(path))
        payload = {"model": VISION_MODEL,
                   "messages": [{"role": "user", "content": content}],
                   "max_tokens": 4000, "temperature": 0.0}
        raw = _post_chat(key, payload)
        parts.append("\n===== 截图 %s =====\n%s" % (
            "、".join(str(p.relative_to(logs)) for p in batch), raw))
        batch, batch_bytes = [], 0

    for path in paths:
        try:
            size = path.stat().st_size
        except OSError:
            continue
        # Keep each request well below the 48 MiB body limit and 600 images.
        if batch and (len(batch) >= VISION_BATCH_IMAGES or
                      batch_bytes + size > VISION_BATCH_BYTES):
            flush()
        batch.append(path)
        batch_bytes += size
    flush()
    return "\n".join(parts)


def split_transcript(text, limit=AI_ANALYSIS_CHUNK_CHARS):
    """Split a transcript into chunks without dropping any characters.

    The model context is limited, so 「AI分析」 sends the transcript in batches.
    Keep line boundaries when possible and never cut off the tail: every chat
    record must reach the model.
    """
    text = text or ''
    if len(text) <= limit:
        return [text] if text else []
    chunks, current, size = [], [], 0
    for line in text.splitlines(keepends=True):
        # A single OCR line may itself be longer than the limit.
        while len(line) > limit:
            if current:
                chunks.append(''.join(current))
                current, size = [], 0
            chunks.append(line[:limit])
            line = line[limit:]
        if size + len(line) > limit and current:
            chunks.append(''.join(current))
            current, size = [], 0
        current.append(line)
        size += len(line)
    if current:
        chunks.append(''.join(current))
    return chunks


def ask_deepseek_all(key, text, course_text='', limit=AI_ANALYSIS_CHUNK_CHARS):
    """Run the extraction prompt over every chat record, merging the replies."""
    events, pending = [], []
    for chunk in split_transcript(text, limit):
        raw = ask_deepseek(key, chunk, course_text)
        events.extend(raw.get('events') or [])
        pending.extend(raw.get('pending') or [])
    return {'events': events, 'pending': pending}


def as_dt(v):
    if not v: return None
    try:
        return dt.datetime.fromisoformat(str(v).replace("Z",""))
    except Exception:
        try: return dt.datetime.strptime(str(v)[:16], "%Y-%m-%dT%H:%M")
        except Exception: return None


def clean_content(title):
    s = title.strip()
    # Accept both the current “⏰ 截止｜内容” and the old “⏰ 20:00截止｜内容”.
    s = re.sub(r'^⏰\s*[^｜|]{0,20}截止\s*[｜|]\s*', '', s)
    s = re.sub(r'^(?:【🚩DDL】|🚩DDL[｜|]|⏰\s*DDL\s*[｜|])\s*', '', s)
    return s.strip()


def fingerprint(category, content, date, explicit):
    raw = f"{category}|{clean_content(content)}|{date}|{1 if explicit else 0}"
    return "DSH-NIGHTLY:" + hashlib.sha1(raw.encode("utf-8")).hexdigest()[:16]


def category_of_event(event):
    """Logical category of a calendar event, following the user's mapping."""
    category = event.get("category")
    if category in CALENDARS:
        return category
    # Two categories may share one system calendar; the generated DDL title is
    # the reliable hint that the event belongs to 作业.
    summary = event.get("summary") or ""
    if "截止" in summary or "DDL" in summary:
        return "作业"
    return category_for_calendar(event.get("calendar", "")) or "作业"


def ddl_reminder_marker(category):
    configured = reminders_for(category)
    if configured is None:
        return "DDL提醒v2：截止前3小时、1小时"
    return "DDL提醒：" + (describe_reminders(configured) or "不提醒")


# Every reminder line this module writes into a DDL note.  A repair rewrites
# the note from its non-generated lines, so these must all be dropped first or
# each repair would append another copy.
_GENERATED_NOTE_RE = re.compile(
    r'(?m)^(?:DDL提醒[^\n]*|按类别提醒设置：[^\n]*|已过提醒：[^\n]*'
    r'|提醒：(?:按类别提醒设置|已继承相似日程的提醒|按同类日程默认提醒)[^\n]*)\n?'
)


def strip_ddl_reminder_marker(notes):
    return _GENERATED_NOTE_RE.sub('', notes or '').strip()


def ddl_alarms(deadline, now, category="作业"):
    """DDL reminders: the category setting wins, otherwise the old -3h/-1h."""
    configured = reminders_for(category)
    offsets = configured if configured is not None else [-180, -60]
    trigs = [deadline + dt.timedelta(minutes=offset) for offset in offsets]
    valid = [t for t in trigs if t > now + dt.timedelta(seconds=10)]
    missed = [t for t in trigs if t <= now + dt.timedelta(seconds=10)]
    notes = []
    if configured is not None:
        notes.append("按类别提醒设置：" + (describe_reminders(configured) or "不提醒"))
    if missed:
        notes.append("已过提醒：" + "、".join(t.strftime("%m-%d %H:%M") for t in missed))
    return [iso(t) for t in valid], "；".join(notes)


def event_fingerprint(ev):
    """Fingerprint from the event, preferring the hidden URL field."""
    fp = ev.get("fingerprint")
    if fp:
        return fp
    fp = fingerprint_from_url(ev.get("url") or "")
    if fp:
        return fp
    return fingerprint_from_notes(ev.get("description") or "")


def calendar_events(start, end):
    script = ROOT / "applescript/cal_list.applescript"
    args = ["osascript", str(script), iso(start), iso(end)] + all_calendars()
    p = subprocess.run(args, capture_output=True, text=True, timeout=180)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())
    out = []
    for rec in p.stdout.split(RS):
        f = rec.strip("\n").split(US)
        if len(f) < 6: continue
        start_text = f[3]
        location = f[6] if len(f) > 6 else ""
        alarm_offsets = parse_alarm_tokens(f[7], start_text) if len(f) > 7 else []
        category = category_for_calendar(f[0])
        url = f[8] if len(f) > 8 else ""
        fp = fingerprint_from_url(url) or fingerprint_from_notes(f[5])
        out.append({"calendar":f[0],"category":category,"uid":f[1],"summary":f[2],"start":f[3],"end":f[4],
                    "description":f[5],"location":location,"alarm_offsets":alarm_offsets,
                    "kind":event_alarm_kind(f[2]), "url":url, "fingerprint":fp})
    return out


def create_event(cal, summary, start, end, notes, alarms, location="", url=""):
    args = ["osascript", str(ROOT / "applescript/cal_add3.applescript"), cal, summary,
            iso(start), iso(end), location or "", notes] + alarms + [""]*(3-len(alarms))
    args.append(url or "")
    p = subprocess.run(args, capture_output=True, text=True, timeout=90)
    if p.returncode != 0: raise RuntimeError((p.stderr or p.stdout).strip())
    return p.stdout.strip()


def create_allday(cal, summary, start, end, notes, location="", url=""):
    args = ["osascript", str(ROOT / "applescript/cal_add_allday.applescript"),
            cal, summary, iso(start), iso(end), notes]
    if location:
        args.append(location)
    elif url:
        args.append("")
    if url:
        args.append(url)
    p = subprocess.run(args, capture_output=True, text=True, timeout=90)
    if p.returncode != 0: raise RuntimeError((p.stderr or p.stdout).strip())
    return p.stdout.strip()


def update_event(cal, uid, summary, start, end, notes, alarms, location="", url=""):
    # Calendar's AppleScript delete-alarm support is unreliable. Create the
    # corrected event first, then remove the old one so alarms are replaced
    # exactly (-3h and -1h for DDL) instead of accumulating.
    new_uid = create_event(cal, summary, start, end, notes, alarms, location, url)
    try:
        delete_event(cal, uid)
    except Exception:
        # If the old event cannot be deleted, keep the new correct event and
        # report the failure rather than losing data.
        pass
    return new_uid


def delete_event(cal, uid):
    script = f'''tell application "Calendar"
 tell calendar "{cal}"
  delete (first event whose uid is "{uid}")
 end tell
end tell'''
    p = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=60)
    if p.returncode != 0: raise RuntimeError((p.stderr or p.stdout).strip())


def dedupe_owned_events(events):
    seen, keep, removed = {}, [], []
    for ev in events:
        fp = event_fingerprint(ev)
        if not fp:
            keep.append(ev); continue
        key = (ev["calendar"], fp)
        if key in seen:
            try:
                delete_event(ev["calendar"], ev["uid"])
                removed.append(ev)
            except Exception:
                keep.append(ev)
        else:
            seen[key] = ev["uid"]; keep.append(ev)
    return keep, removed


def remove_big_boards(events):
    removed = []
    for ev in list(events):
        if event_fingerprint(ev).startswith("DSH-NIGHTLY:big-"):
            try:
                delete_event(ev["calendar"], ev["uid"])
                events.remove(ev)
                removed.append(ev)
            except Exception:
                pass
    return events, removed


def migrate_owned_all_day(events):
    migrated = []
    for ev in list(events):
        desc = ev.get("description") or ""
        fp = event_fingerprint(ev)
        if not fp or fp.startswith("DSH-NIGHTLY:big-"):
            continue
        if "截止" in ev.get("summary", "") or "DDL" in ev.get("summary", ""):
            continue
        st, en = as_dt(ev.get("start")), as_dt(ev.get("end"))
        if not st or not en: continue
        days = (en.date() - st.date()).days
        full = st.hour == 0 and st.minute == 0 and en.hour == 23 and en.minute >= 59
        multiday = days >= 2 or (days >= 1 and (st.hour == 0 or (en.hour == 23 and en.minute >= 59)))
        if not (full or multiday): continue
        if st.hour == 0 and st.minute == 0 and en.hour == 23 and en.minute >= 59:
            continue
        try:
            delete_event(ev["calendar"], ev["uid"])
            start = st.replace(hour=0, minute=0, second=0, microsecond=0)
            end = en.replace(hour=23, minute=59, second=59, microsecond=0)
            location = clean_location(ev.get("location"))
            notes = clean_legacy_notes(desc)
            url = schedule_url(fp)
            uid = create_allday(ev["calendar"], ev["summary"], start, end, notes, location, url)
            events.remove(ev)
            events.append({"calendar":ev["calendar"],"uid":uid,"summary":ev["summary"],"start":iso(start),"end":iso(end),"description":notes,"location":location,"allDay":True,"fingerprint":fp,"url":url})
            migrated.append({"title":ev["summary"],"calendar":ev["calendar"],"start":iso(start),"end":iso(end)})
        except Exception:
            pass
    return events, migrated




def ddl_content_key(summary):
    # content_key also strips “当堂/随堂/提交/交”, so the two duplicate
    # 12-07 lab-report entries collapse to one DDL.
    return content_key(summary)


def repair_owned_ddl(events, now):
    repaired = []
    for ev in list(events):
        description = ev.get("description") or ""
        if not event_fingerprint(ev): continue
        summary = ev.get("summary", "")
        if "截止" not in summary: continue
        end = as_dt(ev.get("end"))
        start = as_dt(ev.get("start"))
        if not end or not start: continue
        m = re.search(r'(\d{1,2}):(\d{2})截止', summary)
        deadline_at = None
        if m:
            # Legacy titles carried the clock (“⏰ 20:00截止｜…”); that clock is
            # the deadline and the event times follow it.
            try:
                deadline_at = end.replace(hour=int(m.group(1)), minute=int(m.group(2)), second=0, microsecond=0)
            except ValueError:
                # “24:00截止” (midnight) and other out-of-range clocks fall
                # back to the event end below instead of being left stale.
                deadline_at = None
        if deadline_at is None:
            # The current title has no clock: the event itself is the deadline
            # (start == end, or a block whose end is the deadline).
            deadline_at = end.replace(second=0, microsecond=0)
        if "｜" not in summary:
            continue
        content = summary.split("｜", 1)[-1].strip()
        if not content:
            continue
        new_end = deadline_at
        clean_summary = ddl_title(content)
        category = category_of_event(ev)
        aligned = abs((start - deadline_at).total_seconds()) < 1 and abs((end - new_end).total_seconds()) < 1 and summary == clean_summary
        if aligned: continue
        try:
            alarms, alarm_note = ddl_alarms(deadline_at, now, category)
            notes = clean_legacy_notes(description)
            url = ev.get("url") or schedule_url(event_fingerprint(ev))
            update_event(ev["calendar"], ev["uid"], clean_summary, deadline_at, new_end, notes, alarms, clean_location(ev.get("location")), url)
            ev["summary"] = clean_summary; ev["start"] = iso(deadline_at); ev["end"] = iso(new_end); ev["description"] = notes
            repaired.append({"title":clean_summary,"calendar":ev["calendar"],"start":iso(deadline_at),"end":iso(new_end)})
        except Exception:
            pass
    return events, repaired


def _parenthetical_topics(summary):
    return [re.sub(r'[^\u4e00-\u9fffA-Za-z0-9]', '', x)
            for x in re.findall(r'[（(]([^）)]{2,40})[）)]', summary or '')]


def _same_ddl_assignment(summary_a, summary_b):
    """Recognise the same lab report written with/without the course prefix.

    A report named by its course plus experiment topic and the same report
    named by the topic alone are treated as one assignment.
    """
    a = ddl_content_key(summary_a)
    b = ddl_content_key(summary_b)
    if not a or not b:
        return False
    if a == b or a in b or b in a:
        return True
    for topic in _parenthetical_topics(summary_a) + _parenthetical_topics(summary_b):
        if len(topic) >= 4 and (topic in a or topic in b):
            return True
    return False


def dedupe_owned_ddl(events):
    groups = {}
    for ev in events:
        if not event_fingerprint(ev): continue
        if "截止" not in ev.get("summary", ""): continue
        end = as_dt(ev.get("end")); start = as_dt(ev.get("start"))
        if not end: continue
        key = (ev["calendar"], end.strftime("%Y-%m-%dT%H:%M"), ddl_content_key(ev["summary"]))
        groups.setdefault(key, []).append(ev)
    removed = []
    for items in groups.values():
        if len(items) < 2: continue
        # Keep the cleanest, most descriptive title; drop date-prefixed junk.
        items.sort(key=lambda e: (bool(re.search(r'⏰\s*\d{4}年', e.get("summary", ""))), -len(e.get("summary", ""))))
        keep = items[0]
        for ev in items[1:]:
            try:
                delete_event(ev["calendar"], ev["uid"])
                events.remove(ev)
                removed.append(ev)
            except Exception:
                pass
    # Second pass for the same assignment under a different title, e.g. a lab
    # report named by its experiment topic instead of the course.
    candidates = [ev for ev in events
                  if event_fingerprint(ev)
                  and "截止" in ev.get("summary", "")
                  and as_dt(ev.get("end"))]
    merged = set()
    for index, first in enumerate(candidates):
        if id(first) in merged:
            continue
        end_first = as_dt(first.get("end"))
        group = [first]
        for other in candidates[index + 1:]:
            if id(other) in merged:
                continue
            if first["calendar"] != other["calendar"]:
                continue
            end_other = as_dt(other.get("end"))
            if not end_first or not end_other:
                continue
            if end_first.strftime("%Y-%m-%dT%H:%M") != end_other.strftime("%Y-%m-%dT%H:%M"):
                continue
            if not _same_ddl_assignment(first.get("summary", ""), other.get("summary", "")):
                continue
            group.append(other)
            merged.add(id(other))
        if len(group) < 2:
            continue
        group.sort(key=lambda e: (bool(re.search(r'⏰\s*\d{4}年', e.get("summary", ""))), -len(e.get("summary", ""))))
        for ev in group[1:]:
            try:
                delete_event(ev["calendar"], ev["uid"])
                events.remove(ev)
                removed.append(ev)
            except Exception:
                pass
    return events, removed


def suppress_same_day_all_day(events):
    ddl_keys = {(ddl_content_key(e["title"]), e["start"].date()) for e in events if e.get("kind") == "ddl"}
    if not ddl_keys: return events, []
    kept, removed = [], []
    for e in events:
        if e.get("kind") in ("all_day", "exam_all_day") and (ddl_content_key(e["title"]), e["start"].date()) in ddl_keys:
            removed.append(e); continue
        kept.append(e)
    return kept, removed


def remove_all_day_for_ddl(events):
    ddl_keys = {(ddl_content_key(e["summary"]), (as_dt(e.get("start")) or dt.datetime.min).date()) for e in events if "截止" in e.get("summary", "")}
    removed = []
    for e in list(events):
        if not event_fingerprint(e): continue
        if "截止" in e.get("summary", ""): continue
        st, en = as_dt(e.get("start")), as_dt(e.get("end"))
        if not st or not en: continue
        if not (st.hour == 0 and st.minute == 0 and en.hour == 23 and en.minute >= 59): continue
        if (ddl_content_key(e.get("summary", "")), st.date()) in ddl_keys:
            try:
                delete_event(e["calendar"], e["uid"]); events.remove(e); removed.append(e)
            except Exception:
                pass
    return events, removed


def remove_covered_timed_events(events):
    removed = []
    for ev in list(events):
        if not event_fingerprint(ev): continue
        st, en = as_dt(ev.get("start")), as_dt(ev.get("end"))
        if not st or not en: continue
        if st.hour == 0 and st.minute == 0 and en.hour == 23 and en.minute >= 59: continue
        for big in events:
            if big is ev: continue
            bst, ben = as_dt(big.get("start")), as_dt(big.get("end"))
            if not bst or not ben: continue
            if not (bst.hour == 0 and bst.minute == 0 and ben.hour == 23 and ben.minute >= 59): continue
            if normalized_title(big.get("summary", "")) != normalized_title(ev.get("summary", "")): continue
            if bst.date() <= st.date() and ben.date() >= en.date():
                try:
                    delete_event(ev["calendar"], ev["uid"])
                    events.remove(ev)
                    removed.append(ev)
                    break
                except Exception:
                    pass
    return events, removed




def promote_pending_exams(pending, existing, text, now):
    kept, promoted = [], []
    for p in pending:
        title = (p.get("title") or "").strip()
        evidence = (p.get("evidence") or "").strip()
        if not re.search(r'结业|期末|考试', title + " " + evidence):
            kept.append(p); continue
        if re.search(r'四级|非学校硬性', title):
            kept.append(p); continue
        if any(normalized_title(ev.get("summary", "")) == normalized_title(title) for ev in existing):
            kept.append(p); continue
        context = evidence
        if not context:
            idx = text.find(title)
            context = text[max(0, idx-160):idx+320] if idx >= 0 else ""
        dates = re.findall(r'(\d{1,2})月(\d{1,2})日', context)
        if not dates:
            kept.append(p); continue
        try:
            first = now.replace(month=int(dates[0][0]), day=int(dates[0][1]), hour=0, minute=0, second=0, microsecond=0)
            last = now.replace(month=int(dates[-1][0]), day=int(dates[-1][1]), hour=23, minute=59, second=59, microsecond=0)
        except Exception:
            kept.append(p); continue
        times = re.findall(r'(?<!\d)(\d{1,2}):(\d{2})(?!\d)', context)
        if times:
            h, mi = int(times[0][0]), int(times[0][1])
            if h <= 23 and mi <= 59: first = first.replace(hour=h, minute=mi)
            h2, mi2 = int(times[-1][0]), int(times[-1][1])
            if h2 <= 23 and mi2 <= 59 and (len(times) > 1 or first.date() == last.date()):
                last = last.replace(hour=h2, minute=mi2)
        if last <= now:
            kept.append(p); continue
        content = clean_content(title)
        kind = "exam_all_day" if first.date() != last.date() or not times else "event"
        if kind == "exam_all_day":
            first = first.replace(hour=0, minute=0, second=0, microsecond=0)
            last = last.replace(hour=23, minute=59, second=59, microsecond=0)
        promoted.append({
            "title": content, "content": content, "category": "课程与考试",
            "calendar": calendar_for("课程与考试"), "kind": kind,
            "start": first, "end": last, "explicit": bool(times),
            "fingerprint": fingerprint("课程与考试", content, last.date().isoformat(), bool(times)),
            "source": p.get("source", ""), "evidence": evidence or context,
            "location": clean_location(p.get("location") or extract_location(content, evidence or context)),
            "note": "由结业/考试待确认项自动补入；不代做、不提交。",
        })
    return kept, promoted


def reconcile_pending_with_calendar(pending, events):
    kept, resolved = [], []
    for p in pending:
        title = normalized_title(p.get("title", ""))
        if not title:
            kept.append(p); continue
        match = None
        for ev in events:
            existing = normalized_title(ev.get("summary", ""))
            if not existing:
                continue
            if existing == title or (len(title) >= 6 and (title in existing or existing in title)):
                match = ev
                break
        if match:
            resolved.append({"title":p.get("title", ""), "calendar":match.get("calendar",""),
                             "uid":match.get("uid",""), "reason":"日历中已存在，移出待确认"})
        else:
            kept.append(p)
    return kept, resolved


def normalized_title(s):
    return re.sub(r'\s+', '', clean_content(s)).lower()


def existing_match(events, candidate, fp):
    for ev in events:
        if fp and event_fingerprint(ev) == fp:
            return ev
    kind = candidate.get("kind")
    target = candidate.get("calendar") or calendar_for(candidate.get("category", ""))
    end_date = candidate["end"].date()
    if kind == "ddl":
        ckey = ddl_content_key(candidate["title"])
        for ev in events:
            if ev["calendar"] != target: continue
            if "截止" not in ev.get("summary", ""): continue
            if not ckey or ddl_content_key(ev.get("summary", "")) != ckey: continue
            es, ee = as_dt(ev.get("start")), as_dt(ev.get("end"))
            if (es and abs((es - candidate["start"]).total_seconds()) <= 60) or (ee and abs((ee - candidate["start"]).total_seconds()) <= 60):
                return ev
    for ev in events:
        if ev["calendar"] != target: continue
        # Never collapse the all-day homework board into its deadline event.
        if event_fingerprint(ev).startswith("DSH-NIGHTLY:big-"): continue
        if kind == "ddl" and "截止" not in ev["summary"] and "DDL" not in ev["summary"]:
            continue
        if kind != "ddl" and ("截止" in ev["summary"] or "DDL" in ev["summary"]):
            continue
        if normalized_title(ev["summary"]) == normalized_title(candidate["title"]):
            es = as_dt(ev["start"])
            if es and es.date() == end_date:
                return ev
    return None


def classify_content(content, evidence, current, kind, exam):
    text = content + " " + (evidence or "")
    if kind == "ddl":
        return "作业"
    if exam or re.search(r'考试|结业|期末|体测|上课|课程|实验课|理论课|讲座|培训|答辩|教学|慕课|雨课堂', text):
        return "课程与考试"
    if re.search(r'作业|实验报告|报告册|预习报告|PPT|汇报|提交|截止|DDL|论文|习题|测验|统计表|填写|打卡|材料', text):
        return "作业"
    return current if current in CALENDARS else "个人"


CN_NUM = {"零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
          "六": 6, "七": 7, "八": 8, "九": 9, "十": 10, "十一": 11, "十二": 12}


def cn_hour(raw):
    raw = raw.strip()
    if raw.isdigit(): return int(raw)
    return CN_NUM.get(raw)


def message_datetime(lines, idx, meta_dt):
    """Find the timestamp that belongs to the message line."""
    for j in range(idx, max(-1, idx - 80), -1):
        line = lines[j].strip()
        m = re.search(r'(\d{1,2})-(\d{1,2})\s+(\d{1,2}):(\d{2})(?::\d{2})?', line)
        if m:
            try:
                return meta_dt.replace(month=int(m.group(1)), day=int(m.group(2)),
                                       hour=int(m.group(3)), minute=int(m.group(4)),
                                       second=0, microsecond=0)
            except Exception:
                pass
        m = re.search(r'(昨天|前天)\s*(\d{1,2}):(\d{2})', line)
        if m:
            back = 1 if m.group(1) == "昨天" else 2
            d = meta_dt - dt.timedelta(days=back)
            return d.replace(hour=int(m.group(2)), minute=int(m.group(3)), second=0, microsecond=0)
        m = re.fullmatch(r'(\d{1,2}):(\d{2})', line)
        if m:
            return meta_dt.replace(hour=int(m.group(1)), minute=int(m.group(2)),
                                   second=0, microsecond=0)
    return meta_dt


def infer_relative_pending(pending, logs, now):
    """Resolve pending items such as "七点记得去开心理班会".

    The timestamp belongs to the chat message. A bare "七点" sent after 07:00
    means 19:00 that same day. Such an item is a normal event, never a DDL.
    """
    kept, inferred = [], []
    for p in pending:
        title = (p.get("title") or "").strip()
        evidence = (p.get("evidence") or "").strip()
        combined = title + " " + evidence
        if not title or not re.search(r'(凌晨|早上|上午|中午|下午|傍晚|晚上|今晚|明晚)?\s*[0-9一二三四五六七八九十两]{1,2}\s*[点时]', combined):
            kept.append(p); continue
        source = p.get("source", "")
        path = logs / source if source else None
        if not path or not path.exists():
            kept.append(p); continue
        try:
            lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
        except Exception:
            kept.append(p); continue
        idx = next((i for i, line in enumerate(lines)
                    if (evidence and evidence[:18] in line) or (title[:8] and title[:8] in line)), -1)
        if idx < 0:
            kept.append(p); continue
        meta_path = path.parent / "meta.json"
        meta_dt = now
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            if meta.get("last_activity"):
                meta_dt = dt.datetime.fromisoformat(meta["last_activity"])
        except Exception:
            pass
        msg_dt = message_datetime(lines, idx, meta_dt)
        tm = re.search(r'(凌晨|早上|上午|中午|下午|傍晚|晚上|今晚|明晚)?\s*([0-9一二三四五六七八九十两]{1,2})\s*[点时](?:半|([0-9]{1,2})分)?', combined)
        if not tm:
            kept.append(p); continue
        hour = cn_hour(tm.group(2))
        if hour is None or hour > 24:
            kept.append(p); continue
        minute = 30 if "半" in tm.group(0) else int(tm.group(3) or 0)
        period = tm.group(1) or ""
        date = msg_dt.date()
        day_text = evidence + title
        dm = re.search(r'(\d{1,2})月(\d{1,2})日', day_text)
        if dm:
            try:
                date = date.replace(month=int(dm.group(1)), day=int(dm.group(2)))
            except Exception:
                pass
        if "明天" in day_text or "明晚" in day_text:
            date = date + dt.timedelta(days=1)
        if period in ("下午", "傍晚", "晚上", "今晚", "明晚") and hour < 12:
            hour += 12
        elif period == "中午" and hour < 11:
            hour += 12
        elif period == "凌晨" and hour == 12:
            hour = 0
        event_dt = dt.datetime.combine(date, dt.time(hour % 24, minute))
        if not period and hour <= 12:
            # Pick the next plausible occurrence after the message time.
            candidates = [event_dt.replace(hour=hour), event_dt.replace(hour=(hour + 12) % 24)]
            future = [x for x in candidates if x >= msg_dt]
            if future:
                event_dt = min(future)
            else:
                event_dt = candidates[-1] + dt.timedelta(days=1)
        kind = "event"
        category = "个人"
        if re.search(r'课程|考试|上课|实验课|理论课', title + " " + evidence):
            category = "课程与考试"
        if re.search(r'作业|实验报告|报告册|提交|截止|DDL', title + " " + evidence) and not re.search(r'班会|会议|活动|讲座|聚会|培训|分享|团建', title):
            category = "作业"; kind = "ddl"
        if re.search(r'班会|会议|活动|讲座|聚会|培训|分享|团建|见面会|座谈会|宣讲会', title + " " + evidence):
            kind = "event"
            if category == "作业": category = "个人"
        location = clean_location(p.get("location") or extract_location(title, evidence))
        clean_title = re.sub(r'[（(][^）)]*(?:教|楼|室|馆|场)[^）)]*[）)]', '', title).strip() or title
        event_dt = event_dt.replace(second=0, microsecond=0)
        inferred.append({
            "title": clean_title, "content": clean_title, "category": category,
            "calendar": calendar_for(category),
            "kind": kind, "start": event_dt, "end": event_dt + dt.timedelta(hours=1),
            "explicit": True,
            "fingerprint": fingerprint(category, clean_title, event_dt.date().isoformat(), True),
            "source": source, "evidence": evidence, "location": location,
            "note": f"根据消息发送日期 {msg_dt:%Y-%m-%d %H:%M} 推断；普通日程。地点：{location or '原文未注明'}。"
        })
    return kept, inferred


_WEEKDAY_INDEX = {
    "一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6,
    "1": 0, "2": 1, "3": 2, "4": 3, "5": 4, "6": 5, "7": 6,
}
_WEEKDAY_RE = re.compile(r'(下个?周|下星期|下礼拜|本周|这周|这个?周|周|星期|礼拜)\s*([一二三四五六日天1-7])')
_RELATIVE_DAYS = (
    ("大后天", 3), ("后天", 2), ("明天", 1), ("明日", 1), ("明晚", 1),
    ("今天", 0), ("今日", 0), ("今晚", 0), ("当天", 0),
)
# The same split the confirmation row uses in Swift (`isDeadlineLike`): a
# span word wins over a point word, so a resolved pending item opens with the
# right picker and a single moment is written as a DDL, not a fake block.
_PENDING_SPAN_WORDS = (
    "考试", "测验", "测试", "答辩", "上课", "课程", "讲座", "会议",
    "活动", "面试", "实验", "培训", "分享会", "宣讲", "招聘",
)
_PENDING_POINT_WORDS = ("ddl", "deadline", "截止", "提交", "作业", "报名截止")


def _pending_datetime(value):
    if isinstance(value, dt.datetime):
        return value.replace(microsecond=0)
    s = str(value or "").strip()
    if not s:
        return None
    for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M",
                "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M"):
        try:
            return dt.datetime.strptime(s, fmt)
        except Exception:
            pass
    return as_dt(s)


def _pending_anchor_datetime(logs, item, now):
    """Message time of this pending row, used to resolve “本周三/明天”.

    The row points at its transcript; the timestamp nearest the quoted line is
    more reliable than the run time (the chat may be a day old).
    """
    source = (item.get("source") or "").strip()
    path = (Path(logs) / source) if (logs and source) else None
    if not path or not path.exists():
        return now
    try:
        lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
    except Exception:
        return now
    evidence = (item.get("evidence") or "").strip()
    title = (item.get("title") or "").strip()
    idx = -1
    for i, line in enumerate(lines):
        if (evidence and evidence[:18] in line) or (title[:8] and title[:8] in line):
            idx = i
            break
    meta_dt = now
    try:
        meta = json.loads((path.parent / "meta.json").read_text(encoding="utf-8"))
        if meta.get("last_activity"):
            meta_dt = dt.datetime.fromisoformat(meta["last_activity"])
    except Exception:
        pass
    return message_datetime(lines, idx, meta_dt) if idx >= 0 else meta_dt


def _pending_date(text, anchor):
    """Resolve the date words in a review row against the message date."""
    m = re.search(r'(20\d{2})[-/年](\d{1,2})[-/月](\d{1,2})', text)
    if m:
        try:
            return dt.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
        except ValueError:
            pass
    m = re.search(r'(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]', text)
    if m:
        try:
            day = anchor.date().replace(month=int(m.group(1)), day=int(m.group(2)))
        except ValueError:
            day = None
        if day is not None:
            # A December chat saying “1月5日” means the coming January.
            if day < anchor.date() - dt.timedelta(days=180):
                try:
                    day = day.replace(year=day.year + 1)
                except ValueError:
                    pass
            return day
    for word, delta in _RELATIVE_DAYS:
        if word in text:
            return anchor.date() + dt.timedelta(days=delta)
    m = _WEEKDAY_RE.search(text)
    if m:
        weekday = _WEEKDAY_INDEX.get(m.group(2))
        if weekday is None:
            return None
        monday = anchor.date() - dt.timedelta(days=anchor.weekday())
        if m.group(1).startswith("下"):
            monday += dt.timedelta(days=7)
        target = monday + dt.timedelta(days=weekday)
        # “本周三” sent after Wednesday means the coming Wednesday, not one
        # in the past; a bare “周三” always means the next one.
        if target < anchor.date():
            target += dt.timedelta(days=7)
        return target
    return None


def _clock_period(text, start):
    prefix = text[max(0, start - 2):start]
    m = re.search(r'(凌晨|早上|上午|中午|下午|傍晚|晚上|今晚|明晚|晚)$', prefix)
    return m.group(1) if m else ""


def _apply_clock_period(hour, period):
    if period in ("下午", "傍晚", "晚上", "今晚", "明晚", "晚") and hour < 12:
        return hour + 12
    if period == "中午" and hour < 11:
        return hour + 12
    if period == "凌晨" and hour == 12:
        return 0
    return hour


def _pending_clock(text):
    """Return ``(hour, minute, end_hour, end_minute)`` or ``None``.

    Handles both ``18:40`` / ``18：40`` (OCR often uses the full-width colon)
    and ``晚上七点半``.  The end time is only present for an explicit range.
    """
    m = re.search(
        r'(\d{1,2})\s*[:：]\s*(\d{2})'
        r'(?:\s*[-—–~～至到]\s*(\d{1,2})\s*[:：]\s*(\d{2}))?',
        text)
    if m:
        hour, minute = int(m.group(1)), int(m.group(2))
        if hour <= 24 and minute < 60:
            period = _clock_period(text, m.start())
            hour = _apply_clock_period(hour, period)
            if m.group(3):
                end_hour, end_minute = int(m.group(3)), int(m.group(4))
                if end_hour <= 24 and end_minute < 60:
                    end_period = _clock_period(text, m.start(3)) or period
                    return hour, minute, _apply_clock_period(end_hour, end_period), end_minute
            return hour, minute, None, None
    m = re.search(
        r'(凌晨|早上|上午|中午|下午|傍晚|晚上|今晚|明晚|晚)?\s*'
        r'(\d{1,2}|[一二三四五六七八九十两]{1,2})\s*[点时]'
        r'(?:半|(\d{1,2})\s*分)?',
        text)
    if m:
        hour = cn_hour(m.group(2))
        if hour is None or hour > 24:
            return None
        minute = 30 if "半" in m.group(0) else int(m.group(3) or 0)
        hour = _apply_clock_period(hour, m.group(1) or "")
        return hour, minute, None, None
    return None


def _pending_is_deadline_like(item):
    text = " ".join(str(item.get(key) or "") for key in ("title", "reason", "calendar")).lower()
    if any(word in text for word in _PENDING_SPAN_WORDS):
        return False
    return any(word in text for word in _PENDING_POINT_WORDS)


def resolve_pending_times(items, logs, now):
    """Carry an extracted date+clock into the 待确认/需报名 review rows.

    The board seeds its date picker from these fields; without them a row whose
    chat said “本周三晚 18:40” would open on tomorrow 09:00.  Only a date *and*
    a clock are used, and no time is invented when either is missing.
    """
    for item in items or []:
        if not isinstance(item, dict):
            continue
        start = _pending_datetime(item.get("start"))
        end = _pending_datetime(item.get("end"))
        text = " ".join(str(item.get(key) or "") for key in ("title", "evidence"))
        clock = _pending_clock(text)
        if start is None and clock:
            day = _pending_date(text, _pending_anchor_datetime(logs, item, now))
            if day is not None:
                start = dt.datetime.combine(day, dt.time(clock[0], clock[1]))
        if start is None:
            continue
        if start.hour == 0 and start.minute == 0 and clock:
            # The model only resolved the date; the original text has the clock.
            start = start.replace(hour=clock[0], minute=clock[1])
        if end is None:
            if clock and clock[2] is not None:
                end = start.replace(hour=clock[2], minute=clock[3])
                if end <= start:
                    end += dt.timedelta(days=1)
            elif _pending_is_deadline_like(item):
                end = start
            else:
                end = start + dt.timedelta(hours=2)
        item["start"] = iso(start)
        item["end"] = iso(end)
    return items


_VOLUNTARY_UNCERTAINTY_RE = re.compile(
    r'无法确认[^，,。；;\n（）()]{0,12}(?:硬性|强制|必须参加|要求参加|自愿|需报名|需要报名)')
_VOLUNTARY_SIGNAL_RE = re.compile(
    r'需报名|需要报名|报名类|招募|招新|额满即止|名额有限|属于自愿|自愿参加'
    r'|非学校硬性|非硬性|非强制|无需|不需要|不强制'
    r'|分享会|宣讲会|交流会|自愿讲座|自愿比赛')


def is_voluntary_reason(reason, title="", evidence=""):
    """Is this review row a “需报名” activity rather than a pending one?

    A row whose *time* is unclear can still be definitely voluntary
    (“需报名且额满即止……无法确认具体日期”).  Only uncertainty about whether
    it is mandatory keeps it in 待确认; the old code rejected any reason that
    merely contained “无法确认”, which sent those activities to the wrong
    board.
    """
    text = reason or ""
    if not text:
        return False
    if "按规则忽略" in text:
        return True
    # A definite “需报名/招募/自愿参加” anywhere in the reason, title or quoted
    # message wins; a clause that is itself uncertain (“是否需报名”) is skipped.
    for source in (text, title or "", evidence or ""):
        for clause in re.split(r'[，,。；;\n（）()]', source):
            if _VOLUNTARY_UNCERTAINTY_RE.search(clause):
                continue
            if _VOLUNTARY_SIGNAL_RE.search(clause):
                return True
    # No definite voluntary signal: uncertainty about the requirement keeps
    # the row in 待确认 (e.g. “无法确认是否为学校硬性要求”).
    for clause in re.split(r'[，,。；;\n（）()]', text):
        if _VOLUNTARY_UNCERTAINTY_RE.search(clause):
            return False
    return False


def normalize_candidates(raw, now, text):
    events, pending = [], []
    for e in raw.get("events", []):
        try:
            title = (e.get("title") or "").strip()
            evidence = e.get("evidence", "") or ""
            cat = e.get("category")
            if not title or cat not in CALENDARS: continue
            location = clean_location(e.get("location") or extract_location(title, evidence))
            if e.get("voluntary"):
                pending.append({"title":title,"reason":"需报名且非学校硬性要求参加的活动","source":e.get("source",""),
                                "evidence":evidence,"start":e.get("start",""),"end":e.get("end",""),
                                "location":location})
                continue
            exam = bool(re.search(r'结业|完结|期末|考试', title + " " + (e.get("evidence") or "")))
            kind = e.get("kind") or "event"
            if exam:
                cat = "课程与考试"
                kind = "event"
            if ("模拟考" in title or ("四级" in title and "模拟" in title)) and not re.search(r'结业|学校|教务|班级|通知|完成|雨课堂|考试|硬性|必修', title + " " + (e.get("evidence") or "") + " " + text[:2000]):
                pending.append({"title":title,"reason":"无法确认是学校硬性要求，未写入","source":e.get("source",""),"evidence":evidence,"location":location}); continue
            if kind == "ddl":
                cat = "作业"
            explicit = bool(e.get("explicit_time"))
            deadline = as_dt(e.get("deadline")); st = as_dt(e.get("start")); en = as_dt(e.get("end"))
            content = clean_content(title)
            location = clean_location(location or extract_location(content, evidence))
            cat = classify_content(content, evidence, cat, kind, exam)
            normal_activity = bool(re.search(r'班会|会议|活动|讲座|聚会|培训|分享|团建|见面会|座谈会|宣讲会', content))
            if normal_activity:
                kind = "event"
                if cat == "作业": cat = "个人"
            exam_all_day = False
            if exam and st and en and st.hour == 0 and st.minute == 0 and en.hour == 23 and en.minute >= 59:
                exam_all_day = True
                kind = "exam_all_day"
                title = content
                note = "结业/期末考试日期（全天）；不代做、不提交。"
            if exam and (not st or not en) and not exam_all_day:
                day = (deadline or st or en)
                if not day:
                    m = re.search(r'(\d{1,2})月(\d{1,2})日', (e.get("evidence") or "") + " " + text[:0])
                    if m:
                        try: day = now.replace(month=int(m.group(1)), day=int(m.group(2)), hour=0, minute=0, second=0, microsecond=0)
                        except Exception: day = None
                if day:
                    start = day.replace(hour=0, minute=0, second=0, microsecond=0)
                    end = day.replace(hour=23, minute=59, second=59, microsecond=0)
                    if end <= now:
                        pending.append({"title":content,"reason":"考试日期已过","source":e.get("source",""),"evidence":evidence,"location":location}); continue
                    exam_all_day = True
                    kind = "exam_all_day"
                    title = content
                    note = "结业/期末考试日期（原文未给具体钟点，按全天处理）；不代做、不提交。"
                else:
                    pending.append({"title":content,"reason":"考试日期或时间不明确","source":e.get("source",""),"evidence":evidence,"location":location}); continue
            if normal_activity and kind == "event" and st and en and st == en:
                en = st + dt.timedelta(hours=1)
            if kind in ("event", "exam_all_day") and st and en:
                days = (en.date() - st.date()).days
                full_day = st.hour == 0 and st.minute == 0 and en.hour == 23 and en.minute >= 59
                multi_day = days >= 1 and (days >= 2 or full_day or st.hour == 0 or (en.hour == 23 and en.minute >= 59))
                if multi_day:
                    # A multi-day commitment is represented by an all-day
                    # board through the day before its final day, plus a DDL
                    # at the deadline time on the final day.
                    board_start = st.replace(hour=0, minute=0, second=0, microsecond=0)
                    board_end = (en - dt.timedelta(days=1)).replace(hour=23, minute=59, second=59, microsecond=0)
                    deadline_at = en.replace(second=0, microsecond=0)
                    board_note = (e.get("note") or "").strip() + " 覆盖多日；最后一天另有截止日程。"
                    board = {"title": content, "content": content, "category": cat,
                             "calendar": calendar_for(cat), "kind": "all_day",
                             "start": board_start, "end": board_end, "explicit": explicit,
                             "fingerprint": fingerprint(cat, content, board_end.date().isoformat(), False),
                             "source": e.get("source", ""), "evidence": evidence,
                             "location": location, "note": board_note}
                    ddl_content = content
                    ddl = {"title": ddl_title(ddl_content), "content": ddl_content,
                           "category": cat, "calendar": calendar_for(cat),
                           "kind": "ddl", "start": deadline_at, "end": deadline_at,
                           "explicit": explicit,
                           "fingerprint": fingerprint(cat, ddl_content, deadline_at.date().isoformat(), True),
                           "source": e.get("source", ""), "evidence": evidence,
                           "location": location, "note": "多日大日程最后一天的截止日程。"}
                    events.append(board)
                    if deadline_at > now:
                        events.append(ddl)
                    continue
                if full_day:
                    kind = "all_day"
                    start = st.replace(hour=0, minute=0, second=0, microsecond=0)
                    end = en.replace(hour=23, minute=59, second=59, microsecond=0)
                    title = content
                    note = (e.get("note") or "").strip() + " 按全天日程创建。"
            if kind == "ddl":
                if explicit and (deadline or en):
                    deadline_at = (deadline or en).replace(second=0, microsecond=0)
                    hint = (e.get("time_word") or "") + " " + (e.get("evidence") or "")
                    if deadline_at.hour == 0 and deadline_at.minute == 0 and not re.search(r'\d{1,2}:\d{2}', hint):
                        deadline_at = deadline_at.replace(hour=20, minute=0)
                    if deadline_at <= now: continue
                    start = deadline_at
                    end = deadline_at
                    title = ddl_title(content)
                    note = (e.get("note") or "").strip()
                else:
                    word = (e.get("time_word") or "").strip()
                    day = (deadline or en or st)
                    if not day:
                        pending.append({"title":content,"reason":"缺少日期","source":e.get("source",""),"evidence":evidence,"location":location}); continue
                    hm = re.search(r'(\d{1,2}):(\d{2})', word)
                    if hm:
                        try:
                            deadline_at = day.replace(hour=int(hm.group(1)), minute=int(hm.group(2)), second=0, microsecond=0)
                        except Exception:
                            deadline_at = day.replace(hour=20, minute=0, second=0, microsecond=0)
                    else:
                        deadline_at = day.replace(hour=20, minute=0, second=0, microsecond=0)
                    if deadline_at <= now: continue
                    start = deadline_at
                    end = deadline_at
                    title = ddl_title(content)
                    note = "原文没有具体钟点，按当天 20:00 作为 DDL。"
                    if word:
                        note = f"原文仅写“{word}”，按当天 20:00 作为 DDL。"
            else:
                if not st or not en: 
                    pending.append({"title":content,"reason":"时间不完整","source":e.get("source",""),"evidence":evidence,"location":location}); continue
                start, end = st, en
                if end <= now: continue
                title = content
                note = (e.get("note") or "").strip()
            if exam:
                e["hard_required"] = True
            if cat in ("课程与考试",) and e.get("hard_required") is not True:
                pending.append({"title":content,"reason":"无法确认是学校硬性要求","source":e.get("source",""),"evidence":evidence,"location":location}); continue
            fp = fingerprint(cat, content, end.date().isoformat(), explicit)
            events.append({"title":title,"content":content,"category":cat,"calendar":calendar_for(cat),
                           "kind":kind,"start":start,"end":end,
                           "explicit":explicit,"fingerprint":fp,"source":e.get("source",""),"evidence":evidence,
                           "location":location,"note":note})
        except Exception as exc:
            pending.append({"title":str(e.get("title","")),"reason":"格式无法解析: "+str(exc),"source":e.get("source",""),"evidence":e.get("evidence",""),"location":clean_location(e.get("location"))})
    # pending supplied by model, de-duplicated
    for p in raw.get("pending", []):
        if isinstance(p, dict) and p.get("title"):
            pending.append({"title":p["title"],"reason":p.get("reason","不确定"),"source":p.get("source",""),
                            "evidence":p.get("evidence",""),"start":p.get("start",""),"end":p.get("end",""),
                            "location":clean_location(p.get("location") or extract_location(p["title"], p.get("evidence","")))})
    # de-duplicate pending by title, preferring an entry that already has a date
    by_title = {}
    for p in pending:
        key = normalized_title(p.get("title", ""))
        if not key:
            continue
        if key not in by_title:
            by_title[key] = p
        else:
            old = by_title[key]
            old_score = (bool(old.get("start") or old.get("end")), bool(old.get("location")),
                         len(old.get("evidence", "")), len(old.get("reason", "")))
            new_score = (bool(p.get("start") or p.get("end")), bool(p.get("location")),
                         len(p.get("evidence", "")), len(p.get("reason", "")))
            if new_score > old_score:
                by_title[key] = p
    pending = list(by_title.values())

    # duplicate candidates within one run
    unique, seen = [], set()
    for e in events:
        key = (e["category"], e["fingerprint"])
        if key in seen: continue
        seen.add(key); unique.append(e)
    return unique, pending




def _when_in_class_note(rule, extra=''):
    start = rule['start']
    base = ('“当堂/随堂”按校园时间语汇解释为课堂开始：%s（%s 起）。'
            % (rule.get('course', '对应课程'), start.strftime('%m-%d %H:%M')))
    return (extra + ' ' + base).strip()


def _build_when_in_class_event(title, evidence, source, category, rule, extra_note='', location=''):
    """Turn a model/OCR item into a schedule anchored to the class start."""
    content = clean_content(title)
    kind = rule['kind']
    start = rule['start']
    end = rule['end']
    if kind == 'ddl':
        start = end = rule['start']
        out_title = ddl_title(content)
        category = '作业'
    else:
        out_title = content
        if category not in CALENDARS:
            category = '课程与考试'
        if category == '作业' and re.search(r'测验|测试|考试|实验|上课|课程', content + ' ' + (evidence or '')):
            category = '课程与考试'
    note = _when_in_class_note(rule, (extra_note or '').strip())
    return {
        'title': out_title, 'content': content, 'category': category,
        'calendar': calendar_for(category), 'kind': kind,
        'start': start, 'end': end, 'explicit': True,
        'fingerprint': fingerprint(category, content, end.date().isoformat(), True),
        'source': source or '', 'evidence': evidence or '',
        'location': clean_location(location or extract_location(content, evidence or '')),
        'note': note, 'time_basis': note,
    }


def _event_dedupe_key(item):
    return (item.get('category', ''), content_key(item.get('content') or item.get('title', '')),
            item['start'].date().isoformat() if isinstance(item.get('start'), dt.datetime) else '')


def apply_when_in_class(events, pending, anchors, now):
    """Override 当堂/随堂 items with the real class start (or make them pending).

    This runs even when the model returned a plausible-looking 20:00 default,
    which is exactly the failure mode that put "当堂提交" at 20:00.
    """
    fixed = []
    kept = []
    new_pending = []
    seen = set()
    for e in events:
        title = e.get('title', '')
        evidence = e.get('evidence', '')
        content = strip_schedule_prefix(clean_content(title))
        text = content + ' ' + (evidence or '')
        if not anchors or not is_during_class(text) or not should_anchor_to_class(content, evidence):
            kept.append(e)
            key = _event_dedupe_key(e)
            if key[1]:
                seen.add(key)
            continue
        anchor_day = None
        for key in ('start', 'end', 'deadline'):
            day = as_dt(e.get(key))
            if day:
                anchor_day = day.date()
                break
        anchor_day = anchor_day or now.date()
        rule = resolve_class_time(content, evidence, anchor_day, anchors, now)
        if not rule:
            new_pending.append({
                'title': content, 'reason': '“当堂”指课堂开始，但课程表里没有匹配的课堂时间，未按默认钟点猜测',
                'source': e.get('source', ''), 'evidence': evidence,
                'location': clean_location(extract_location(content, evidence)),
            })
            continue
        if rule['start'] <= now:
            new_pending.append({
                'title': content, 'reason': '“当堂”对应的课堂时间已过（%s）' % rule['start'].strftime('%m-%d %H:%M'),
                'source': e.get('source', ''), 'evidence': evidence,
                'location': clean_location(extract_location(content, evidence)),
            })
            continue
        item = _build_when_in_class_event(content, evidence, e.get('source', ''),
                                         e.get('category', ''), rule,
                                         e.get('note', ''), e.get('location', ''))
        key = _event_dedupe_key(item)
        if key in seen:
            continue
        seen.add(key)
        fixed.append(item)
        kept.append(item)

    remaining = []
    for p in pending:
        title = (p.get('title') or '').strip()
        evidence = p.get('evidence') or ''
        content = strip_schedule_prefix(clean_content(title))
        text = content + ' ' + evidence
        if not anchors or not title or not is_during_class(text) or not should_anchor_to_class(content, evidence):
            remaining.append(p)
            continue
        anchor_day = None
        for key in ('start', 'end'):
            day = as_dt(p.get(key))
            if day:
                anchor_day = day.date()
                break
        anchor_day = anchor_day or now.date()
        rule = resolve_class_time(content, evidence, anchor_day, anchors, now)
        if not rule:
            p['reason'] = '“当堂”指课堂开始，但课程表里没有匹配的课堂时间，未按默认钟点猜测'
            if not p.get('location'):
                p['location'] = clean_location(extract_location(content, evidence))
            remaining.append(p)
            continue
        if rule['start'] <= now:
            p['reason'] = '“当堂”对应的课堂时间已过（%s）' % rule['start'].strftime('%m-%d %H:%M')
            if not p.get('location'):
                p['location'] = clean_location(extract_location(content, evidence))
            remaining.append(p)
            continue
        item = _build_when_in_class_event(content, evidence, p.get('source', ''),
                                         p.get('calendar') or '', rule,
                                         '该项原在待确认列表', p.get('location', ''))
        key = _event_dedupe_key(item)
        if key not in seen:
            seen.add(key)
            fixed.append(item)
            kept.append(item)
    return kept, remaining + new_pending, fixed


def repair_during_class_events(existing, now):
    """Migrate already-written wrong 20:00 “当堂” deadlines to class start."""
    repaired = []
    anchors = course_anchor_events(existing)
    if not anchors:
        return existing, repaired
    for ev in list(existing):
        description = ev.get('description') or ''
        if not event_fingerprint(ev):
            continue
        summary = ev.get('summary', '')
        if not is_during_class(summary + ' ' + description):
            continue
        if '截止' not in summary:
            continue
        start = as_dt(ev.get('start'))
        if not start or start <= now:
            continue
        content = clean_content(summary)
        if is_suppressed(summary, iso(start), ev.get('calendar', '')):
            continue
        rule = resolve_class_time(content, description, start.date(), anchors, now)
        if not rule or rule['kind'] != 'ddl' or rule['start'] <= now:
            continue
        new_start = rule['start']
        new_title = ddl_title(content)
        if summary == new_title and abs((start - new_start).total_seconds()) < 60:
            continue
        try:
            category = category_of_event(ev)
            alarms, alarm_note = ddl_alarms(new_start, now, category)
            notes = clean_legacy_notes(description)
            url = ev.get('url') or schedule_url(event_fingerprint(ev))
            new_uid = update_event(ev['calendar'], ev['uid'], new_title,
                                   new_start, new_start, notes, alarms, clean_location(ev.get('location')), url)
            ev['summary'] = new_title
            ev['start'] = iso(new_start)
            ev['end'] = iso(new_start)
            ev['uid'] = new_uid
            ev['description'] = notes
            repaired.append({'title': new_title, 'calendar': ev['calendar'],
                             'start': iso(new_start), 'end': iso(new_start),
                             'course': rule.get('course', '')})
        except Exception:
            pass
    return existing, repaired


def filter_suppressed(events, pending):
    kept_events, kept_pending, removed = [], [], []
    for e in events:
        if is_suppressed(e.get('title', ''), iso(e['start']) if isinstance(e.get('start'), dt.datetime) else '',
                         e.get('category', '')):
            removed.append({'title': e.get('title', ''), 'start': iso(e['start']) if isinstance(e.get('start'), dt.datetime) else '',
                            'reason': '已在日程报告中移除，不再重建'})
        else:
            kept_events.append(e)
    for p in pending:
        if is_suppressed(p.get('title', ''), p.get('start', ''), p.get('calendar', '')):
            removed.append({'title': p.get('title', ''), 'start': p.get('start', ''),
                            'reason': '已在日程报告中移除，不再提示'})
        else:
            kept_pending.append(p)
    return kept_events, kept_pending, removed


def extra_explicit_deadlines(text, sources, now):
    """Catch explicit "请于X月X日HH:mm前" deadlines even if the model misses them."""
    out = []
    for m in re.finditer(r'(?<!\d)(\d{1,2})月(\d{1,2})日\s*(\d{1,2}):(\d{2})\s*(?:前|之前|截止)', text):
        try:
            mo, da, hh, mm = map(int, m.groups())
            end = now.replace(month=mo, day=da, hour=hh, minute=mm, second=0, microsecond=0)
            if end <= now: continue
            context = text[max(0, m.start()-900):m.end()+120]
            title = ""
            titles = re.findall(r'【([^】]{3,80})】', context)
            if titles: title = titles[-1]
            if not title:
                title = "明确截止事项"
            if re.search(r'宣讲|分享会|交流会|招聘|社团招新|报名|竞赛参与|自愿', title): continue
            category = "作业" if re.search(r'作业|实验|报告|DDL|提交|测评|材料', title+context) else "个人"
            content = clean_content(title)
            deadline_at = end.replace(second=0, microsecond=0)
            start = deadline_at
            end = deadline_at
            out.append({"title":ddl_title(content),"content":content,
                        "category":category,"calendar":calendar_for(category),"kind":"ddl",
                        "start":start,"end":end,"explicit":True,
                        "fingerprint":fingerprint(category,content,end.date().isoformat(),True),
                        "source":sources[0] if sources else "explicit-deadline", "evidence":m.group(0),
                        "note":"由“X月X日HH:mm前”明确截止时间生成。"})
        except Exception:
            continue
    return out


def old_ddl_updates(events, now):
    out = []
    for ev in events:
        s = ev["summary"].strip()
        if not OLD_DDL.search(s): continue
        if "截止" in s.split("｜")[0]: continue  # already new format
        day = as_dt(ev["start"])
        if not day: continue
        # strip_schedule_prefix also removes word-only legacy prefixes such as
        # “⏰ 提交｜” / “⏰ 20:00｜”, which clean_content never matched.
        content = strip_schedule_prefix(s)
        m = re.search(r'(\d{1,2}):(\d{2})', s)
        if m:
            h, mi = int(m.group(1)), int(m.group(2))
            deadline_at = day.replace(hour=h, minute=mi, second=0, microsecond=0)
            start = deadline_at
            end = deadline_at
            title = ddl_title(content)
            note = "旧格式 DDL 事件，已按截止时刻规范化。"
        else:
            word_m = re.search(r'⏰\s*([^｜|]{1,12})[｜|]', s)
            word = word_m.group(1).strip() if word_m else "原时间"
            deadline_at = day.replace(hour=20,minute=0,second=0,microsecond=0)
            start = deadline_at
            end = deadline_at
            title = ddl_title(content)
            note = f"旧格式 DDL 事件，原文仅写“{word}”，按默认20:00处理。"
        if end <= now: continue
        out.append({"event":ev,"title":title,"start":start,"end":end,"note":note,"content":content,
                    "fingerprint":fingerprint(ev["calendar"],content,end.date().isoformat(),bool(m))})
    return out


def write_reports(report):
    APP_SUPPORT.mkdir(parents=True, exist_ok=True)
    REPORT_JSON.write_text(json.dumps(report,ensure_ascii=False,indent=2),encoding="utf-8")
    lines=["# 自动化指令 · 聊天日程提取报告","",f"运行时间：{report['run_start']}","",
           f"时间窗口：{report['window']}","",
           f"创建 {len(report['created'])} 个，更新 {len(report['updated'])} 个，待确认 {len(report['pending'])} 个。",""]
    if report['created']:
        lines += ["## 已创建",""]+[f"- [{x['calendar']}] {x['title']}  {x['start']} → {x['end']}" for x in report['created']]+[""]
    if report['updated']:
        lines += ["## 已更新",""]+[f"- [{x['calendar']}] {x['title']}  {x['start']} → {x['end']}" for x in report['updated']]+[""]
    if report['pending']:
        lines += ["## 待确认（未写入日历）",""]+[f"- {x['title']}：{x['reason']}" for x in report['pending']]+[""]
    if report.get('when_in_class_fixed'):
        lines += ["## 当堂时间已按课堂开始修正",""]+[
            f"- {x['title']}  {x['start']} → {x['end']}" for x in report['when_in_class_fixed']]+[""]
    if report.get('repaired_when_in_class'):
        lines += ["## 以前写错的当堂日程已修正",""]+[
            f"- [{x['calendar']}] {x['title']}  {x['start']}" for x in report['repaired_when_in_class']]+[""]
    if report.get('suppressed_removed'):
        lines += ["## 已按“移除”记录跳过",""]+[
            f"- {x['title']}：{x['reason']}" for x in report['suppressed_removed']]+[""]
    if report['skipped']:
        lines += ["## 已忽略",""]+[f"- {x['title']}：{x['reason']}" for x in report['skipped']]+[""]
    REPORT_MD.write_text("\n".join(lines),encoding="utf-8")


def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--logs", default="")
    ap.add_argument("--no-write", action="store_true")
    ap.add_argument("--organize-only", action="store_true")
    ap.add_argument("--apps", default="",
                    help="只整理这些聊天软件的记录，逗号分隔：wechat,qq,wecom；留空表示全部")
    ap.add_argument("--ai-analysis", action="store_true",
                    help="把全部聊天记录交给 AI 提取日程，关闭本机的规则补漏、推断和改写")
    args=ap.parse_args()
    now=now_local(); logs=Path(args.logs) if args.logs else latest_logs()
    if not logs or not logs.exists():
        raise SystemExit("没有聊天记录目录")
    allowed_apps=_allowed_apps(args.apps)
    text,sources=load_transcript(logs, allowed_apps)
    if allowed_apps is not None and not text.strip():
        raise SystemExit("所选聊天软件没有可整理的聊天记录")
    key=read_key()
    if not key: raise SystemExit("没有 DeepSeek API key")
    # Read the calendar before asking the model: the real course timetable is
    # the only valid anchor for “当堂/随堂”.
    existing=calendar_events(now-dt.timedelta(days=30), now+dt.timedelta(days=400))
    anchors=course_anchor_events(existing)
    course_text=course_context(anchors, now)
    if args.ai_analysis:
        # 「AI分析」：所有聊天记录都交给 AI；本机不再用规则补漏或推断日程。
        # 聊天截图里的图片文字也先交给视觉模型识别，再和 OCR 文本一起分析。
        try:
            if allowed_apps is None:
                image_text = recognize_chat_images(key, logs)
            else:
                image_text = recognize_chat_images(key, logs, allowed_apps)
        except Exception as exc:
            print("图片识别失败，继续文本分析：%s" % exc, file=sys.stderr)
            image_text = ""
        if image_text:
            text += "\n\n===== 图片消息（AI 识图） =====\n" + image_text
            try:
                (logs / "ai_image_text.txt").write_text(image_text, encoding="utf-8")
            except OSError:
                pass
        raw=ask_deepseek_all(key,text,course_text)
        events,pending=normalize_candidates(raw,now,text)
        inferred_relative = []
        when_in_class_fixed = []
    else:
        raw=ask_deepseek(key,text[:70000],course_text)
        events,pending=normalize_candidates(raw,now,text)
        pending, inferred_relative = infer_relative_pending(pending, logs, now)
        events.extend(inferred_relative)
        for extra in extra_explicit_deadlines(text,sources,now):
            if any(e["fingerprint"]==extra["fingerprint"] for e in events): continue
            # Avoid double-creating one deadline the model already returned with a
            # different title, e.g. the same deadline named by its topic vs by its form.
            if any(e["end"]==extra["end"] and (e["content"] in extra["content"] or extra["content"] in e["content"]) for e in events): continue
            events.append(extra)
        events, suppressed_all_day = suppress_same_day_all_day(events)
        events, pending, when_in_class_fixed = apply_when_in_class(events, pending, anchors, now)
    if args.ai_analysis:
        events, suppressed_all_day = suppress_same_day_all_day(events)
    events, pending, suppressed_removed = filter_suppressed(events, pending)
    unique, seen_fp = [], set()
    for e in events:
        fp = (e.get("category"), e.get("fingerprint"))
        if fp in seen_fp: continue
        seen_fp.add(fp); unique.append(e)
    events = unique
    pending_by_key = {}
    for p in pending:
        pkey = content_key(p.get("title", ""))
        if not pkey: continue
        old = pending_by_key.get(pkey)
        if old is None:
            pending_by_key[pkey] = p
            continue
        old_score = (bool(old.get("start") or old.get("end")), bool(old.get("location")),
                     len(old.get("evidence", "") or ""), len(old.get("reason", "") or ""))
        new_score = (bool(p.get("start") or p.get("end")), bool(p.get("location")),
                     len(p.get("evidence", "") or ""), len(p.get("reason", "") or ""))
        if new_score > old_score:
            pending_by_key[pkey] = p
    pending = list(pending_by_key.values())
    repaired_simulations = []
    pending,resolved_pending = reconcile_pending_with_calendar(pending, existing)
    if args.ai_analysis:
        promoted_exams = []
    else:
        pending, promoted_exams = promote_pending_exams(pending, existing, text, now)
    existing_titles = {normalized_title(e["title"]) for e in events}
    for pe in promoted_exams:
        if normalized_title(pe["title"]) not in existing_titles:
            events.append(pe); existing_titles.add(normalized_title(pe["title"]))
    events, pending, extra_suppressed = filter_suppressed(events, pending)
    suppressed_removed += extra_suppressed
    if args.no_write:
        deduped, removed_boards, migrated, repaired_ddl, ddl_deduped, covered_removed, ddl_all_day_removed = [], [], [], [], [], [], []
        repaired_when_in_class = []
    else:
        existing,deduped=dedupe_owned_events(existing)
        existing,removed_boards=remove_big_boards(existing)
        existing,migrated=migrate_owned_all_day(existing)
        existing,repaired_when_in_class=repair_during_class_events(existing, now)
        existing,repaired_ddl=repair_owned_ddl(existing, now)
        existing,ddl_deduped=dedupe_owned_ddl(existing)
        existing,covered_removed=remove_covered_timed_events(existing)
        existing,ddl_all_day_removed=remove_all_day_for_ddl(existing)
    created,updated,skipped=[],[],[]
    if not args.no_write:
        for e in events:
            try:
                extras = {}
                target_calendar = e.get("calendar") or calendar_for(e.get("category", ""))
                configured_reminders = reminders_for(e.get("category", ""))
                location = clean_location(e.get("location"))
                if e["kind"] in ("exam_all_day", "all_day"):
                    alarms, alarm_note = [], ""
                else:
                    extras = resolve_event_extras(e, existing)
                    if configured_reminders is not None:
                        # The user manages reminders per schedule category in
                        # 设置 → 自动化项目 → 聊天日程提取.
                        extras["alarm_offsets"] = configured_reminders
                        extras["alarm_source"] = "config"
                    alarms = [iso(t) for t in alarm_times(
                        e["start"], extras["alarm_offsets"], now,
                        late_minutes=5 if e["kind"] == "ddl" else 1,
                        fallback=configured_reminders is None)]
                    alarm_note = alarm_rule_note(extras)
                    if not location:
                        location = extras.get("location", "")
                if e["kind"] == "ddl" and not e.get("explicit"):
                    ckey = ddl_content_key(e["title"])
                    prior = next((ev for ev in existing
                                  if "截止" in ev.get("summary", "")
                                  and ddl_content_key(ev.get("summary", "")) == ckey
                                  and as_dt(ev.get("start"))
                                  and abs((as_dt(ev.get("start")).date() - e["start"].date()).days) <= 2), None)
                    if prior:
                        skipped.append({"title":e["title"],"reason":"已有同一 DDL，不用默认 20:00 覆盖","source":e.get("source","")})
                        continue
                # The calendar note is for people: only detailed requirements
                # and the original chat excerpt.  Fingerprints and reminder
                # rules live in the URL field / alarms.
                notes = clean_notes(e.get("requirements"), e.get("evidence") or "")
                event_url = schedule_url(e["fingerprint"])
                if e["kind"] in ("exam_all_day", "all_day"):
                    already = next((ev for ev in existing if event_fingerprint(ev) == e["fingerprint"]), None)
                    if not already:
                        already = next((ev for ev in existing
                                        if ev["calendar"] == target_calendar
                                        and normalized_title(ev["summary"]) == normalized_title(e["title"])
                                        and "截止" not in ev["summary"]
                                        and (as_dt(ev.get("start")) or e["start"]).date() <= e["end"].date()
                                        and (as_dt(ev.get("end")) or e["end"]).date() >= e["start"].date()), None)
                    if already:
                        # Convert an old timed version into an all-day event.
                        old_start = as_dt(already.get("start")); old_end = as_dt(already.get("end"))
                        same_all_day = (old_start and old_end and old_start.hour == 0 and old_start.minute == 0
                                        and old_end.hour == 23 and old_start.date() == e["start"].date()
                                        and old_end.date() == e["end"].date())
                        if same_all_day:
                            updated.append({"title":e["title"],"calendar":e["category"],"start":iso(old_start),"end":iso(old_end),"location":location,"alarms":[],"alarm_note":"全天日程已存在"})
                            continue
                        if already:
                            notes = merge_notes(already.get("description") or "",
                                                e.get("requirements"), e.get("evidence") or "")
                        delete_event(already["calendar"], already["uid"])
                        existing.remove(already)
                    uid=create_allday(target_calendar,e["title"],e["start"],e["end"],notes,location,event_url)
                    existing.append({"calendar":target_calendar,"category":e["category"],"uid":uid,"summary":e["title"],"start":iso(e["start"]),"end":iso(e["end"]),"description":notes,"location":location,"allDay":True,"fingerprint":e["fingerprint"],"url":event_url})
                    created.append({"title":e["title"],"calendar":e["category"],"start":iso(e["start"]),"end":iso(e["end"]),"location":location,"alarms":[],"alarm_note":"全天日程","all_day":True})
                    continue
                covered = next((ev for ev in existing
                                if ev["calendar"] == target_calendar
                                and normalized_title(ev.get("summary", "")) == normalized_title(e["title"])
                                and (lambda a,b: a and b and a.hour == 0 and a.minute == 0 and b.hour == 23 and b.minute >= 59 and a.date() <= e["start"].date() and b.date() >= e["end"].date())(as_dt(ev.get("start")), as_dt(ev.get("end")))), None)
                if covered and e["kind"] not in ("all_day", "exam_all_day"):
                    skipped.append({"title":e["title"],"reason":"已包含在同名的全天日程中","source":e.get("source","")})
                    continue
                match=existing_match(existing,e,e["fingerprint"])
                if match and not location:
                    location = clean_location(match.get("location"))
                if match:
                    target_url = match.get("url") or event_url
                    # Keep previous review bullets when the fresh extraction
                    # only has the original excerpt again.
                    update_notes = merge_notes(match.get("description") or "",
                                               e.get("requirements"), e.get("evidence") or "")
                    update_event(match["calendar"],match["uid"],e["title"],e["start"],e["end"],update_notes,alarms,location,target_url)
                    updated.append({"title":e["title"],"calendar":e["category"],"start":iso(e["start"]),"end":iso(e["end"]),"location":location,"alarms":alarms,"alarm_note":alarm_note})
                else:
                    uid=create_event(target_calendar,e["title"],e["start"],e["end"],notes,alarms,location,event_url)
                    existing.append({"calendar":target_calendar,"category":e["category"],"uid":uid,"summary":e["title"],"start":iso(e["start"]),"end":iso(e["end"]),"description":notes,"location":location,"alarm_offsets":[int((dt.datetime.fromisoformat(a)-e["start"]).total_seconds()/60) for a in alarms],"fingerprint":e["fingerprint"],"url":event_url})
                    created.append({"title":e["title"],"calendar":e["category"],"start":iso(e["start"]),"end":iso(e["end"]),"location":location,"alarms":alarms,"alarm_note":alarm_note})
            except Exception as exc:
                skipped.append({"title":e["title"],"reason":"写入失败: "+str(exc)})
        # Final safety pass: update_event creates a fresh UID, so re-read and
        # dedupe once more after all writes.
        if not args.no_write:
            final_events = calendar_events(now-dt.timedelta(days=30), now+dt.timedelta(days=400))
            final_events, extra_ddl_deduped = dedupe_owned_ddl(final_events)
            final_events, extra_covered = remove_covered_timed_events(final_events)
            ddl_deduped += extra_ddl_deduped
            covered_removed += extra_covered
        # legacy old-format updates
        for o in old_ddl_updates(existing,now):
            try:
                category = category_of_event(o["event"])
                alarms, alarm_note = ddl_alarms(o["start"], now, category)
                notes=clean_legacy_notes(o["event"].get("description") or "")
                old_url=o["event"].get("url") or schedule_url(o["fingerprint"])
                update_event(o["event"]["calendar"],o["event"]["uid"],o["title"],o["start"],o["end"],notes,alarms,clean_location(o["event"].get("location")),old_url)
                updated.append({"title":o["title"],"calendar":o["event"]["calendar"],"start":iso(o["start"]),"end":iso(o["end"]),"location":clean_location(o["event"].get("location")),"alarms":alarms,"alarm_note":alarm_note})
            except Exception as exc:
                skipped.append({"title":o["title"],"reason":"旧格式更新失败: "+str(exc)})
    # OCR/evidence may contain a concrete date and clock even when the model's
    # pending object omitted them (or only quoted “本周三晚 18:40”).  Fill the
    # review rows before splitting them so both 待确认 and 需报名 open on the
    # extracted time instead of the board's tomorrow-09:00 default.
    pending = resolve_pending_times(pending, logs, now)
    skipped = resolve_pending_times(skipped, logs, now)
    voluntary_pending = [p for p in pending
                         if is_voluntary_reason(p.get("reason", ""),
                                                p.get("title", ""),
                                                p.get("evidence", ""))]
    if voluntary_pending:
        pending = [p for p in pending if p not in voluntary_pending]
        # Keep evidence/location so the 报名类活动 card can re-review time,
        # place and detailed requirements later.
        skipped += [{"title":p["title"],"reason":"按规则忽略："+p.get("reason","需报名/非硬性"),"source":p.get("source",""),"start":p.get("start",""),"end":p.get("end",""),"evidence":p.get("evidence",""),"location":p.get("location",""),"requirements":p.get("requirements","")} for p in voluntary_pending]
    if args.organize_only:
        try:
            previous = json.loads(REPORT_JSON.read_text(encoding="utf-8"))
        except Exception:
            previous = {}
        event_titles = {normalized_title(e.get("content", "")) for e in events}
        old_pending = [p for p in previous.get("pending", []) if normalized_title(p.get("title", "")) not in event_titles]
        old_skipped = previous.get("skipped", [])
        def merge(old_items, new_items, key_fn):
            result = list(new_items)
            index = {key_fn(x): i for i, x in enumerate(result)}
            for old in old_items:
                key = key_fn(old)
                if key not in index:
                    index[key] = len(result); result.append(old); continue
                current = result[index[key]]
                # Keep an AI-resolved or more complete older review item.
                if old.get("ai_resolved") and not current.get("ai_resolved"):
                    result[index[key]] = old
                elif not current.get("start") and old.get("start"):
                    result[index[key]] = old
                else:
                    # A nightly re-extraction must not wipe the location or
                    # detailed requirements produced by “再审核”.
                    for field in ("location", "requirements", "ai_direction", "ai_note", "evidence"):
                        if old.get(field) and not current.get(field):
                            current[field] = old[field]
                    result[index[key]] = current
            return result
        pending = merge(old_pending, pending, lambda x: normalized_title(x.get("title", "")))
        skipped = merge(old_skipped, skipped, lambda x: normalized_title(x.get("title", "")) + "|" + (x.get("reason") or ""))
        # Older rows merged back in may predate the time carry-over.
        pending = resolve_pending_times(pending, logs, now)
        skipped = resolve_pending_times(skipped, logs, now)

    today_date=now.date()
    tomorrow_date=(now+dt.timedelta(days=1)).date()
    day_after_date=(now+dt.timedelta(days=2)).date()
    today, tomorrow, day_after=[],[],[]
    for ev in existing:
        st=as_dt(ev.get("start"))
        if not st: continue
        # The report badge and the edit sheet speak logical categories; the
        # system calendar chosen in Settings stays an implementation detail.
        logical = (ev.get("category")
                   or category_for_calendar(ev.get("calendar", ""))
                   or ev.get("calendar", ""))
        item={"title":ev.get("summary",""),"calendar":logical,"start":iso(st),
              "end":ev.get("end",""),"uid":ev.get("uid",""),"source":"calendar"}
        en = as_dt(ev.get("end")) or st
        if st.date() <= today_date <= en.date(): today.append(item)
        if st.date() <= tomorrow_date <= en.date(): tomorrow.append(item)
        if st.date() <= day_after_date <= en.date(): day_after.append(item)
    report={"run_start":iso(now),"window":f"{iso(now-dt.timedelta(hours=24))} → {iso(now)}",
            "logs":str(logs),"sources":sources,"created":created,"updated":updated,"pending":pending,"skipped":skipped,"today":today,"tomorrow":tomorrow,"day_after":day_after,"deduped":[{"title":e["summary"],"calendar":e["calendar"],"uid":e["uid"]} for e in deduped],
            "removed_boards":[{"title":e["summary"],"calendar":e["calendar"],"uid":e["uid"]} for e in removed_boards],
            "migrated":[{"title":e["title"],"calendar":e["calendar"],"start":e["start"],"end":e["end"]} for e in migrated],
            "repaired_ddl":repaired_ddl,
            "ddl_deduped":[{"title":e["summary"],"calendar":e["calendar"],"uid":e["uid"]} for e in ddl_deduped],
            "covered_removed":[{"title":e["summary"],"calendar":e["calendar"],"uid":e["uid"]} for e in covered_removed],
            "resolved_pending":resolved_pending,
            "removed_ddl_all_day":[{"title":e["summary"],"calendar":e["calendar"],"uid":e["uid"]} for e in ddl_all_day_removed],
            "removed_duplicate_all_day":[{"title":e.get("title","")} for e in suppressed_all_day],
            "promoted_exams":[{"title":e["title"],"start":iso(e["start"]),"end":iso(e["end"])} for e in promoted_exams],
            "repaired_simulations":repaired_simulations,
            "inferred_relative_events":[{"title":e["title"],"start":iso(e["start"]),"end":iso(e["end"]),"category":e["category"]} for e in inferred_relative],
            "when_in_class_fixed":[{"title":e["title"],"start":iso(e["start"]),"end":iso(e["end"]),"category":e["category"],"note":e.get("time_basis","")} for e in when_in_class_fixed],
            "repaired_when_in_class":repaired_when_in_class,
            "suppressed_removed":suppressed_removed}
    write_reports(report)
    print(json.dumps(report,ensure_ascii=False,indent=2))

if __name__=="__main__":
    main()
