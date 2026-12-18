#!/usr/bin/env python3
"""Import the next three weeks of timetable blocks and upcoming exams.

The script reuses a locally cached timetable when one exists. Otherwise it
uses the Cookie session captured by the app's login window to query the
academic system, or — when --page-json is given — asks DeepSeek to extract
courses and exams from the page rendered by the app's hidden WKWebView.
Calendar writes are limited to 课程与考试; existing events are never deleted.
"""
import argparse, datetime as dt, http.cookiejar, json, os, re, subprocess, sys, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "Shared"))
from event_notes import (  # noqa: E402
    COURSE_URL, EXAM_URL, clean_legacy_notes, is_course_url, is_exam_url,
)

try:
    from ai_usage import record_usage
except ImportError:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "Shared"))
    try:
        from ai_usage import record_usage
    except ImportError:  # 缺少用量模块时不影响课表识别本身
        def record_usage(*args, **kwargs):
            return None

HOME = Path.home()
DATA = HOME / "Documents/auto-command/data"
# 本地课表缓存目录，可由环境变量覆盖；不再依赖某个固定工作区。
ACADEMIC = Path(os.environ.get("AL_ACADEMIC_DIR") or (DATA / "academic"))
CAL = "课程与考试"
KEYCHAIN_SERVICE = "com.automationcommands.deepseek"
DEEPSEEK_URL = "https://api.deepseek.com/chat/completions"
# 发送给模型的网页内容上限，避免超出上下文。
MAX_TABLE_CHARS = 22000
MAX_TEXT_CHARS = 10000
MAX_API_CHARS = 40000
# 课表页面由用户在设置里填写，代码里不预置任何学校的网址。
TT_URL = os.environ.get("AL_COURSE_URL", "").strip()
# 登录窗口的 Cookie 会话。应用不再保存账号和密码。
COOKIE_HEADER = os.environ.get("AL_COURSE_COOKIES", "").strip()
_parsed = urllib.parse.urlparse(TT_URL)
BASE = f"{_parsed.scheme}://{_parsed.netloc}"
EXAM_PAGE = BASE + "/kwgl/kscx_cxXsksxxIndex.html?gnmkdm=N358105&layout=default"
EXAM_POST = BASE + "/kwgl/kscx_cxXsksxxIndex.html?doType=query"
TIMETABLE_API = BASE + "/kbcx/xskbcx_cxXsKb.html"
WEEKDAY_NAMES = ["星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期日"]
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
COOKIE_JAR = http.cookiejar.CookieJar()
OPENER = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(COOKIE_JAR))


def request_headers(extra=None):
    headers = {"User-Agent": UA, "Accept": "text/html,application/xhtml+xml,application/json"}
    if COOKIE_HEADER:
        headers["Cookie"] = COOKIE_HEADER
    if extra:
        headers.update(extra)
    return headers


def now_local():
    return dt.datetime.now().replace(microsecond=0)


def iso(d):
    return d.strftime("%Y-%m-%dT%H:%M:%S")


def log(msg):
    print(msg, flush=True)


def http_get(url, timeout=30):
    req = urllib.request.Request(url, headers=request_headers())
    r = OPENER.open(req, timeout=timeout)
    return r.geturl(), r.read().decode("utf-8", "ignore")


def http_post(url, data, referer="", timeout=30):
    body = urllib.parse.urlencode(data).encode()
    headers = request_headers({"Content-Type": "application/x-www-form-urlencoded"})
    if referer: headers["Referer"] = referer
    req = urllib.request.Request(url, data=body, headers=headers)
    r = OPENER.open(req, timeout=timeout)
    return r.geturl(), r.read().decode("utf-8", "ignore")


def login():
    if not TT_URL:
        raise RuntimeError("还没有填写课表页面网址，请先在“设置 → 自动化项目 → 课程录入”里填写。")
    if not COOKIE_HEADER:
        raise RuntimeError("未登录教务系统，请先在“设置 → 自动化项目 → 课程录入”打开登录窗口登录。")
    return True


def semester(now):
    """Return (year label, local term marker, week 1 start, xnm, xqm).

    The numeric xnm/xqm pair follows the common 教务系统 convention
    (3 = autumn, 12 = spring). Schools that use different codes can pass
    --xnm/--xqm explicitly.
    """
    if now.month >= 8:
        return f"{now.year}-{now.year+1}", 1, dt.date(now.year, 8, 31), str(now.year), "3"
    if now.month == 1:
        return f"{now.year-1}-{now.year}", 1, dt.date(now.year-1, 8, 31), str(now.year-1), "3"
    # Spring start is checked from the school calendar when possible.
    return f"{now.year-1}-{now.year}", 2, dt.date(now.year, 2, 22), str(now.year-1), "12"


def term_week_start(xnm, xqm):
    try:
        y = int(xnm)
        q = int(xqm)
    except Exception:
        return None
    if q == 3:
        return dt.date(y, 8, 31)
    if q == 12:
        return dt.date(y + 1, 2, 22)
    if q == 16:
        return dt.date(y + 1, 7, 6)
    return None


def find_schedule_file(now, marker, year_label):
    if not ACADEMIC.exists():
        return None
    candidates = []
    for p in ACADEMIC.iterdir():
        if not p.is_file() or p.name.startswith("."):
            continue
        if "考试" in p.name:
            continue
        stem = p.stem
        if stem.endswith(str(marker)) and ("课表" in p.name or "schedule" in p.name.lower()):
            candidates.append(p)
    # Prefer the current academic year.
    candidates.sort(key=lambda p: (year_label in p.name, p.stat().st_mtime), reverse=True)
    return candidates[0] if candidates else None


def load_courses_from_file(path):
    try:
        if path.suffix.lower() == ".json":
            obj = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(obj, dict) and isinstance(obj.get("courses"), list):
                return obj["courses"], obj
            if isinstance(obj, list):
                return obj, {"courses": obj}
    except Exception:
        pass
    return [], None


def scrape_schedule(xnm, xqm):
    if not login():
        raise RuntimeError("教务系统登录失败，请打开登录窗口重新登录。")
    final, raw = http_post(TIMETABLE_API, {"xnm": str(xnm), "xqm": str(xqm)}, referer=TT_URL)
    if "login_slogin" in final or "统一身份认证登录" in raw:
        raise RuntimeError("教务系统登录已过期，请打开登录窗口重新登录")
    try:
        data = json.loads(raw)
    except Exception:
        raise RuntimeError("课表接口未返回 JSON，可能未登录或登录已过期")
    rows = data.get("kbList") or []
    if not rows:
        raise RuntimeError("本学期课表为空或尚未开放")
    courses = []
    for item in rows:
        periods = parse_periods(item.get("jc") or item.get("jcs") or item.get("jcor") or "")
        weeks = parse_weeks(item.get("zcd") or "")
        weekday = int(str(item.get("xqj") or "0").strip() or 0)
        if not periods or not weeks or not (1 <= weekday <= 7):
            continue
        courses.append({
            "name": (item.get("kcmc") or "").strip(),
            "teacher": (item.get("xm") or "").strip(),
            "location": (item.get("cdmc") or "").strip(),
            "weeks": weeks, "weekday": weekday, "periods": periods,
            "raw": item,
        })
    if not courses:
        raise RuntimeError("课表数据中没有可解析的课程")
    return {"tables": [], "text": "", "courses": courses, "raw": data}, ""


def parse_weeks(text):
    ranges = []
    spans = []
    for m in re.finditer(r'(\d{1,2})\s*-\s*(\d{1,2})\s*周(?:\(([^)]*)\))?', text):
        start, end, flag = int(m.group(1)), int(m.group(2)), (m.group(3) or "")
        parity = "单" if "单" in flag else ("双" if "双" in flag else "")
        ranges.append((start, end, parity))
        spans.append((m.start(), m.end()))
    for m in re.finditer(r'(\d{1,2})\s*周(?:\(([^)]*)\))?', text):
        if any(a <= m.start() < b for a, b in spans):
            continue
        start = int(m.group(1)); flag = m.group(2) or ""
        parity = "单" if "单" in flag else ("双" if "双" in flag else "")
        ranges.append((start, start, parity))
    return ranges


def week_matches(week, ranges):
    for start, end, parity in ranges:
        if start <= week <= end and (not parity or (parity == "单" and week % 2 == 1) or (parity == "双" and week % 2 == 0)):
            return True
    return False


def parse_periods(text):
    m = re.search(r'(\d{1,2})\s*-\s*(\d{1,2})', text)
    if m:
        return int(m.group(1)), int(m.group(2))
    m = re.search(r'(\d{1,2})\s*节', text)
    if m:
        n = int(m.group(1)); return n, n
    return None


def parse_cell(text, periods, weekday):
    if not text.strip() or not periods:
        return []
    weeks = parse_weeks(text)
    if not weeks:
        return []
    raw_lines = [re.sub(r'\s+', ' ', x).strip() for x in text.splitlines()]
    lines = [x for x in raw_lines if x and not re.fullmatch(r'[-—_=]{3,}', x)]
    if not lines:
        return []
    teacher = ""; location = ""
    for line in lines:
        m = re.search(r'(?:教师|老师)[:：]?\s*(.+)', line)
        if m: teacher = m.group(1).strip()
        if re.search(r'(楼|室|校区|教室|实验|场|馆|中心)', line) and not re.search(r'周|节|教师|老师', line):
            location = line
    body = [x for x in lines
            if not re.match(r'^(教师|老师|上课地点|地点)[:：]', x)
            and x not in (teacher, location)
            and not re.search(r'^\d{1,2}(-\d{1,2})?节?$', x)]
    name = body[0] if body else lines[0]
    name = re.sub(r'[（(]\d{1,2}-\d{1,2}周[^）)]*[）)]', '', name).strip()
    if not name:
        return []
    return [{"name": name, "teacher": teacher, "location": location, "weeks": weeks,
             "weekday": weekday, "periods": periods, "raw": text}]


def parse_tables(page):
    courses = []
    for table in page.get("tables", []):
        rows = table.get("rows", [])
        header_index = None; weekday_cols = {}
        for i, row in enumerate(rows[:5]):
            for j, cell in enumerate(row):
                for wi, wd in enumerate(WEEKDAY_NAMES):
                    if wd in cell:
                        weekday_cols[j] = wi + 1
            if len(weekday_cols) >= 3:
                header_index = i; break
        if header_index is None:
            continue
        for row in rows[header_index + 1:]:
            period_text = " ".join(row[:min(weekday_cols)]) if weekday_cols else row[0] if row else ""
            periods = parse_periods(period_text)
            for col, weekday in weekday_cols.items():
                if col < len(row):
                    courses.extend(parse_cell(row[col], periods, weekday))
    # De-duplicate cells that appear in multiple nested tables.
    unique, seen = [], set()
    for c in courses:
        key = (c["name"], c["teacher"], tuple(c["periods"]), c["weekday"], tuple(c["weeks"]))
        if key in seen: continue
        seen.add(key); unique.append(c)
    return unique


REQUEST = DATA / "calendar_request.json"
RESULT = DATA / "calendar_result.json"


def calendar_helper(name, *args):
    op = None
    if name == "cal_list.applescript":
        op = "list"
    elif name == "cal_add3.applescript":
        op = "add"
    elif name == "cal_update_label.applescript":
        op = "update"
    elif name == "__delete__":
        op = "delete"
    if op is None:
        raise RuntimeError("不支持的日历操作")
    import uuid
    token = str(uuid.uuid4())
    payload = {"id": token, "op": op, "args": [str(a) for a in args]}
    DATA.mkdir(parents=True, exist_ok=True)
    try:
        RESULT.unlink()
    except FileNotFoundError:
        pass
    REQUEST.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
    deadline = time.time() + 120
    while time.time() < deadline:
        try:
            result = json.loads(RESULT.read_text(encoding="utf-8"))
        except Exception:
            result = None
        if result and result.get("id") == token:
            try:
                RESULT.unlink()
            except FileNotFoundError:
                pass
            if not result.get("ok"):
                raise RuntimeError(result.get("error") or "日历操作失败")
            return result.get("output", "")
        time.sleep(0.15)
    raise RuntimeError("等待日历服务超时；请保持“自动化指令”主程序运行。")


def calendar_events(start, end):
    raw = calendar_helper("cal_list.applescript", iso(start), iso(end))
    out = []
    for rec in raw.split("\x1e"):
        f = rec.strip("\n").split("\x1f")
        if len(f) >= 6:
            out.append({"calendar": f[0], "uid": f[1], "summary": f[2], "start": f[3], "end": f[4],
                        "description": f[5], "url": f[8] if len(f) > 8 else ""})
    return out


def create_event(summary, start, end, location, notes, alarms, url=""):
    a = list(alarms) + [""] * (3 - len(alarms))
    return calendar_helper("cal_add3.applescript", CAL, summary, iso(start), iso(end), location, notes,
                           *a[:3], url or "")


def update_label(uid, summary, notes, url=""):
    return calendar_helper("cal_update_label.applescript", CAL, uid, summary, notes, url or "")


def delete_event(uid):
    return calendar_helper("__delete__", uid)


def normalized(s):
    return re.sub(r'\s+', '', s or "").lower()


PERIOD_START = {1: "08:00", 3: "10:00", 5: "14:30", 7: "16:30", 9: "19:00", 11: "20:40"}
PERIOD_END = {2: "09:40", 4: "11:40", 6: "16:10", 8: "18:10", 10: "20:35", 12: "22:15"}


def period_time(run, mapping=None):
    if mapping:
        start = (mapping.get(run[0]) or (None, None))[0]
        end = (mapping.get(run[1]) or (None, None))[1]
        if start and end:
            return start, end
    start = PERIOD_START.get(run[0])
    end = PERIOD_END.get(run[1])
    if start and end:
        return start, end
    # A single odd/even period or an unusual range: fall back to its block.
    pair_start = run[0] if run[0] % 2 == 1 else run[0] - 1
    pair_end = run[1] if run[1] % 2 == 0 else run[1] + 1
    return PERIOD_START.get(pair_start), PERIOD_END.get(pair_end)


def purge_owned_course_events(events, start, end):
    """Remove this app's previously written course blocks before re-importing.

    Old runs may have written events with wrong weekdays/weeks. They carry the
    notes signature "周次：…第N周上课。"; deleting them inside the new horizon
    makes the import idempotent instead of leaving stale weekend classes.
    """
    if isinstance(start, dt.date) and not isinstance(start, dt.datetime):
        start = dt.datetime.combine(start, dt.time.min)
    if isinstance(end, dt.date) and not isinstance(end, dt.datetime):
        end = dt.datetime.combine(end, dt.time.max)
    kept, removed = [], []
    for ev in events:
        try:
            day = dt.datetime.fromisoformat(ev.get("start") or "")
        except Exception:
            day = None
        summary = ev.get("summary") or ""
        notes = ev.get("description") or ""
        # New events carry the ownership marker in the URL; old events used
        # the teacher/week note signature.  Both are accepted during migration.
        owned = (is_course_url(ev.get("url") or "") or ("周次：" in notes and "周上课" in notes))
        owned = owned and (re.search(r'（\d{1,2}-\d{1,2}节）', summary)
                           or re.search(r'（\d{2}:\d{2}-\d{2}:\d{2}）', summary))
        if owned and day and start <= day <= end:
            try:
                delete_event(ev["uid"])
                removed.append(ev)
                continue
            except Exception:
                pass
        kept.append(ev)
    return kept, removed


def course_slot(course):
    """Return ("period", (a,b)) or ("clock", (HH:MM, HH:MM)) for a course entry.

    页面同时给出节次和作息时间时优先用真实时间，避免不同学校节次时间不同。
    """
    start_time = course.get("start_time")
    end_time = course.get("end_time")
    if start_time and end_time:
        return ("clock", (start_time, end_time))
    periods = course.get("periods")
    if periods:
        try:
            a, b = int(periods[0]), int(periods[1])
            if a > 0 and b >= a:
                return ("period", (a, b))
        except Exception:
            pass
    return None


def add_courses(courses, now, week_start, scope="threeWeeks", period_map=None):
    current_week = ((now.date() - week_start).days // 7) + 1
    # A future term may start after today; still import its first weeks.
    if current_week < 1:
        current_week = 1
    def max_week_of(items):
        best = current_week
        for c in items:
            for w in c.get("weeks") or []:
                try: best = max(best, int(w[1]))
                except Exception: pass
        return best
    max_week = max_week_of(courses)
    if scope == "week1":
        horizon = now + dt.timedelta(days=7)
        last_week = current_week + 1
    elif scope == "semester":
        horizon = dt.datetime.combine(week_start + dt.timedelta(weeks=20), dt.time(0, 0))
        last_week = min(max_week, 20)
    elif scope == "all":
        horizon = dt.datetime.combine(week_start + dt.timedelta(weeks=max_week + 1), dt.time(0, 0))
        last_week = max_week
    else:
        horizon = now + dt.timedelta(days=21)
        last_week = current_week + 4
    last_week = max(current_week, min(last_week, max_week))
    target_start = now.date()
    target_end = horizon.date()
    existing = calendar_events(now - dt.timedelta(days=1), target_end + dt.timedelta(days=2))
    existing, _ = purge_owned_course_events(existing, now, target_end + dt.timedelta(days=2))
    existing_keys = set()
    for ev in existing:
        try:
            s = dt.datetime.fromisoformat(ev["start"])
            existing_keys.add((normalized(ev["summary"]), s.replace(second=0, microsecond=0)))
        except Exception:
            pass
    added = 0; skipped = 0
    # 同一门课同一天：有节次的合并连续节次；只有钟点的按时间直接排。
    grouped = {}
    for c in courses:
        if not c.get("weekday") or not c.get("weeks"):
            continue
        slot = course_slot(c)
        if not slot:
            continue
        key = (c.get("name", ""), c.get("teacher", ""), c.get("location", ""), c["weekday"],
               tuple(map(tuple, c["weeks"])), slot[0],
               slot[1] if slot[0] == "clock" else None)
        grouped.setdefault(key, []).append(c)
    for (name, teacher, location, weekday, _, kind, clock_slot), items in grouped.items():
        weeks = items[0]["weeks"]
        timed = []
        if kind == "period":
            periods = sorted({tuple(i["periods"]) for i in items})
            # Build course runs from contiguous period pairs.
            runs = []
            for p in periods:
                if runs and p[0] == runs[-1][1] + 1:
                    runs[-1] = (runs[-1][0], p[1])
                else:
                    runs.append(p)
            timed = [("period", run) for run in runs]
        else:
            for t in sorted({(i["start_time"], i["end_time"]) for i in items}):
                timed.append(("clock", t))
        for week_no in range(current_week, last_week + 1):
            if not week_matches(week_no, weeks):
                continue
            for slot_kind, value in timed:
                if slot_kind == "period":
                    start_end = period_time(value, period_map)
                    summary = f"{name}（{value[0]}-{value[1]}节）"
                    time_note = ""
                else:
                    start_end = value
                    summary = f"{name}（{value[0]}-{value[1]}）"
                    time_note = f"时间：{value[0]}-{value[1]}。"
                if not start_end or not start_end[0] or not start_end[1]:
                    continue
                date = week_start + dt.timedelta(days=(week_no - 1) * 7 + (weekday - 1))
                sh, sm = map(int, start_end[0].split(":")); eh, em = map(int, start_end[1].split(":"))
                start = dt.datetime.combine(date, dt.time(sh, sm))
                end = dt.datetime.combine(date, dt.time(eh, em))
                if start < now or start >= horizon:
                    continue
                key = (normalized(summary), start.replace(second=0, microsecond=0))
                if key in existing_keys:
                    skipped += 1; continue
                notes = ""
                create_event(summary, start, end, location or "", notes,
                             [iso(start - dt.timedelta(minutes=20))], COURSE_URL)
                existing_keys.add(key); added += 1
    return added, skipped, target_start, target_end, current_week


def exam_type(name, course):
    text = name + " " + course
    if re.search(r'机考', text):
        return "💻", "机考"
    if re.search(r'实验考', text):
        return "🧪", "实验考"
    if re.search(r'口试|面试', text):
        return "🗣️", "口试" if "口试" in text else "面试"
    if re.search(r'目标|选拔', text):
        return "🎯", "考试"
    if re.search(r'期中|期末|结业|补考', text):
        kind = "考试"
        for k in ("结业考试", "期末考试", "期中考试", "补考"):
            if k in text: kind = k; break
        return "🚨", kind
    if re.search(r'单元测|随堂测|随堂', text):
        return "📝", "随堂测"
    return "📝", "考试"


def make_exam_title(exam):
    course = exam.get("course", "")
    name = exam.get("name", "")
    emoji, kind = exam_type(name, course)
    return f"{emoji} {kind}｜{course}"


def parse_exam_time(value):
    s = (value or "").strip().replace("～", "-").replace("—", "-").replace("~", "-")
    dates = re.search(r'(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})', s)
    if not dates: return None, None
    y,m,d = map(int, dates.groups())
    times = re.findall(r'(\d{1,2}):(\d{2})', s)
    if not times: return None, None
    start = dt.datetime(y,m,d,int(times[0][0]),int(times[0][1]))
    if len(times) > 1:
        end = dt.datetime(y,m,d,int(times[-1][0]),int(times[-1][1]))
    else:
        end = start + dt.timedelta(hours=2)
    return start, end


def fetch_exams(now, academic_year, xqm):
    login()
    final, raw = http_post(EXAM_POST, {"xnm": str(academic_year), "xqm": str(xqm), "page": "1", "rows": "100"}, referer=EXAM_PAGE)
    if "login_slogin" in final or "统一身份认证登录" in raw:
        raise RuntimeError("教务系统登录已过期，请打开登录窗口重新登录")
    try:
        obj = json.loads(raw)
    except Exception:
        raise RuntimeError("考试查询未返回 JSON，可能未登录或考试未开放")
    rows = obj.get("rows") or obj.get("items") or obj.get("data") or []
    exams = []
    for r in rows:
        if not isinstance(r, dict): continue
        lower = {str(k).lower(): v for k,v in r.items()}
        def pick(*keys):
            for k in keys:
                if k in lower and lower[k] not in (None, "", "null"): return str(lower[k]).strip()
            return ""
        raw_time = pick("kssj", "ksrq", "examtime", "exam_time", "kstime")
        start, end = parse_exam_time(raw_time)
        if not start or start <= now: continue
        course = pick("kcmc", "course", "kcmc_name")
        name = pick("ksmc", "examname", "exam_name")
        if not name: name = course + "考试"
        exams.append({
            "course": course, "name": name, "start": start, "end": end,
            "location": pick("ksdd", "cdmc", "place", "examplace"),
            "seat": pick("zwh", "zw", "seat", "seatno"),
            "teacher": "、".join(
                part.split("/")[-1].strip()
                for part in re.split(r"[;,；]", pick("jsxx", "jsmc", "teacher"))
                if part.split("/")[-1].strip()
            ),
            "raw": r,
        })
    return exams


def add_exams(exams, now, notify_end, source="教务系统考试查询"):
    existing = calendar_events(now - dt.timedelta(days=1), now + dt.timedelta(days=120))
    added = 0; updated = 0
    added_list = []
    all_upcoming = []
    for ex in exams:
        title = make_exam_title(ex)
        key_start = ex["start"].replace(second=0, microsecond=0)
        match = None
        for ev in existing:
            if ev["calendar"] != CAL: continue
            try: es = dt.datetime.fromisoformat(ev["start"])
            except Exception: continue
            if abs((es.replace(second=0,microsecond=0)-key_start).total_seconds()) <= 60 and (not ex["course"] or ex["course"] in ev["summary"] or "考试" in ev["summary"]):
                match = ev; break
        notes = ""
        if ex["start"].date() <= notify_end:
            all_upcoming.append({"title":title,"start":iso(ex["start"]),"location":ex["location"]})
        if match:
            # Keep requirements added by the in-app re-review; strip only the
            # legacy teacher/seat/source metadata.
            desired_notes = clean_legacy_notes(match.get("description", ""))
            if ((not match["summary"].startswith(("📝","🚨","🎯","💻","🧪","🗣️")))
                    or (not is_exam_url(match.get("url") or ""))
                    or desired_notes != match.get("description", "")):
                update_label(match["uid"], title, desired_notes, EXAM_URL)
                updated += 1
            continue
        create_event(title, ex["start"], ex["end"], ex["location"], notes,
                     [iso(ex["start"] - dt.timedelta(days=1)), iso(ex["start"] - dt.timedelta(hours=1))], EXAM_URL)
        existing.append({"summary":title,"start":iso(ex["start"]),"calendar":CAL,"description":"","url":EXAM_URL})
        added += 1; added_list.append({"title":title,"start":iso(ex["start"]),"location":ex["location"]})
    return added, updated, all_upcoming



# MARK: - 任意网页课表识别（DeepSeek）

AI_SYSTEM_PROMPT = '''你是严谨的大学课表解析器。只依据用户提供的网页文字和表格提取信息，不猜测、不补全。
只输出一个 JSON 对象，不要 Markdown，不要解释。
字段规则：
- weekday：1=周一 … 7=周日。
- periods：页面有明确节次时填 [起始节, 结束节]；没有就填 null。
- start_time/end_time：24 小时制 HH:MM；只有页面没有节次时才用。
- weeks：[[起周, 止周, "单"|"双"|""]]；页面只写总周数、没写起止时不要编造。
- 同一门课同一天连续节次可以合并；不同教师、地点分开。
- name 只填课程名，不要带周次、节次、地点或教师；课程名前如果有“本/研”类型标签要忽略。
- 课程单元格里形如“（3-4节）5-7周,8-11周,13-17周”的文字，是节次和明确周次，必须原样填进 periods 和 weeks；不要因为页面显示“第15周/本周”就把 weeks 改成 15。
- 只有单元格和页面都没有逐课周次、且页面明确是单周视图时，才用 [[current_week,current_week,""]]；学期总课表没有周次时用 [[1,学期总周数,""]]。
- 如果页面同时有“周课表/学期课表”，优先使用“学期课表”的数据；看到“（1-2节）6-11周”这种单元格时按它填。
- 如果提供了接口返回的 JSON，优先使用它；常见字段：kcmc=课程名、jsxm=教师、jsmc/地点、xqj=星期、zc=周次、sjd=节次（如 1-2）、nyr=日期。一条记录通常是一次课，请按课程合并周次。
- 如果页面给了作息时间表（第 1 节 08:00-08:45），把每一节填进 period_times；不同学校节次时间不同，这比默认时间更可靠。
- week_start：第 1 周周一的日期 YYYY-MM-DD，只有页面能确定时才填；不确定填 null。
- current_week：页面显示的当前教学周，没有就填 null。
- 如果页面是登录页、验证码页、错误页或没有课表，返回 {"ok":false,"reason":"..."}。
输出格式：
{"ok":true,"week_start":null,"current_week":null,"notes":"",
 "period_times":[{"period":1,"start":"08:00","end":"08:45"}],
 "courses":[{"name":"","teacher":"","location":"","weekday":1,"periods":[1,2],
             "start_time":null,"end_time":null,"weeks":[[1,16,""]],"weeks_text":""}],
 "exams":[{"course":"","name":"","date":"YYYY-MM-DD","start_time":"09:00","end_time":"11:00","location":"","seat":""}]}
没有考试时 exams 返回空数组。'''


def load_page_json(path):
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except Exception as exc:
        raise RuntimeError("读取网页内容失败：" + str(exc))
    if not isinstance(data, dict):
        raise RuntimeError("网页内容格式不正确。")
    if not str(data.get("text") or "").strip() and not data.get("tables"):
        raise RuntimeError("网页内容为空，可能没有加载完成或需要登录。")
    return data


def read_deepseek_key():
    p = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
                       capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else ""


def parse_json_loose(raw):
    text = (raw or "").strip()
    text = re.sub(r'^```(?:json)?\s*', '', text)
    text = re.sub(r'\s*```$', '', text)
    try:
        return json.loads(text)
    except Exception:
        pass
    start = text.find('{')
    if start < 0:
        raise ValueError('AI 回复中没有 JSON')
    depth = 0
    in_string = False
    escaped = False
    for i in range(start, len(text)):
        ch = text[i]
        if in_string:
            if escaped:
                escaped = False
            elif ch == '\\':
                escaped = True
            elif ch == '"':
                in_string = False
            continue
        if ch == '"':
            in_string = True
        elif ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
            if depth == 0:
                return json.loads(text[start:i + 1])
    raise ValueError('AI 回复的 JSON 不完整')


def call_deepseek(key, prompt):
    body = json.dumps({
        "model": "deepseek-chat",
        "messages": [
            {"role": "system", "content": AI_SYSTEM_PROMPT},
            {"role": "user", "content": prompt},
        ],
        "temperature": 0.1,
        "max_tokens": 8192,
    }, ensure_ascii=False).encode("utf-8")
    last = ""
    for attempt in range(3):
        try:
            req = urllib.request.Request(
                DEEPSEEK_URL, data=body,
                headers={"Content-Type": "application/json", "Authorization": "Bearer " + key})
            with urllib.request.urlopen(req, timeout=120) as resp:
                data = json.load(resp)
            record_usage("course-import", data.get("usage"), data.get("model") or "deepseek-chat")
            return data["choices"][0]["message"]["content"]
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", "ignore")[:400]
            if exc.code in (401, 403):
                raise RuntimeError("DeepSeek API key 无效或没有权限，请先在设置里重新填写。")
            if exc.code == 429:
                raise RuntimeError("DeepSeek API 限流、余额不足或请求过于频繁，请稍后再试。")
            last = f"HTTP {exc.code}: {detail}"
        except Exception as exc:
            last = str(exc)
        time.sleep(2 + attempt * 2)
    raise RuntimeError("DeepSeek API 调用失败：" + last)


def _int(value, default=0):
    try:
        return int(value)
    except Exception:
        try:
            return int(float(value))
        except Exception:
            return default


def normalize_weekday(value):
    text = str(value or "").strip()
    m = re.search(r'[一二三四五六日天]', text)
    if m:
        return {"一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7}[m.group(0)]
    number = _int(text)
    if 1 <= number <= 7:
        return number
    if number == 0:
        return 7
    return 0


def parse_date_value(value):
    text = str(value or "").strip()
    m = re.search(r'(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})', text)
    if not m:
        return None
    try:
        return dt.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    except Exception:
        return None


def normalize_time(value):
    text = str(value or "").strip()
    m = re.match(r'^(\d{1,2})\s*[:：]\s*(\d{2})$', text)
    if not m:
        return None
    h, mi = int(m.group(1)), int(m.group(2))
    if 0 <= h <= 23 and 0 <= mi <= 59:
        return f"{h:02d}:{mi:02d}"
    return None


def normalize_periods(value):
    if isinstance(value, (list, tuple)) and len(value) >= 2:
        a, b = _int(value[0]), _int(value[1])
        return (a, b) if a > 0 and b >= a else None
    if isinstance(value, (int, float)):
        n = _int(value)
        return (n, n) if n > 0 else None
    text = str(value or "")
    m = re.search(r'(\d{1,2})\s*[-~至到]\s*(\d{1,2})', text)
    if m:
        a, b = int(m.group(1)), int(m.group(2))
        return (a, b) if a > 0 and b >= a else None
    m = re.search(r'(\d{1,2})\s*节', text)
    if m:
        n = int(m.group(1))
        return (n, n) if n > 0 else None
    return None


def normalize_weeks(value):
    items = value if isinstance(value, (list, tuple)) else [value]
    out = []
    for item in items:
        if isinstance(item, dict):
            a = _int(item.get("start") or item.get("from"))
            b = _int(item.get("end") or item.get("to")) or a
            parity = str(item.get("parity") or "")
            if a > 0:
                out.append((a, b, "单" if "单" in parity else ("双" if "双" in parity else "")))
        elif isinstance(item, (list, tuple)) and len(item) >= 2:
            a, b = _int(item[0]), _int(item[1])
            parity = str(item[2]) if len(item) > 2 else ""
            if a > 0 and b >= a:
                out.append((a, b, "单" if "单" in parity else ("双" if "双" in parity else "")))
        elif isinstance(item, (int, float)):
            n = _int(item)
            if n > 0:
                out.append((n, n, ""))
        else:
            text = str(item or "").strip()
            parsed = parse_weeks(text)
            if not parsed and text.isdigit():
                parsed = [(int(text), int(text), "")]
            if not parsed:
                for m in re.finditer(r'(\d{1,2})\s*[-~至到]\s*(\d{1,2})', text):
                    a, b = int(m.group(1)), int(m.group(2))
                    parity = "单" if "单" in text else ("双" if "双" in text else "")
                    if a > 0 and b >= a:
                        parsed.append((a, b, parity))
            out.extend(parsed)
    # 去重并保持顺序
    seen = set(); unique = []
    for w in out:
        if w not in seen:
            seen.add(w); unique.append(w)
    return unique


def normalize_ai_payload(payload, now=None):
    if not isinstance(payload, dict):
        raise RuntimeError("AI 返回的不是 JSON 对象。")
    if payload.get("ok") is False:
        reason = str(payload.get("reason") or "网页中没有识别到课表。")
        if re.search(r'login|sign in|登录|验证码|扫码', reason, re.I):
            reason = "网页需要登录或还在登录页，请先在登录窗口完成登录再运行。"
        raise RuntimeError("AI 识别失败：" + reason)
    now = now or dt.datetime.now()
    skipped = 0
    courses = []
    for item in payload.get("courses") or []:
        if not isinstance(item, dict):
            skipped += 1; continue
        name = str(item.get("name") or "").strip()
        weekday = normalize_weekday(item.get("weekday"))
        weeks = normalize_weeks(item.get("weeks") or item.get("weeks_text"))
        periods = normalize_periods(item.get("periods"))
        start_time = normalize_time(item.get("start_time"))
        end_time = normalize_time(item.get("end_time"))
        if not name or not (1 <= weekday <= 7) or not weeks:
            skipped += 1; continue
        if not periods and not (start_time and end_time):
            skipped += 1; continue
        courses.append({
            "name": name,
            "teacher": str(item.get("teacher") or "").strip(),
            "location": str(item.get("location") or "").strip(),
            "weekday": weekday,
            "periods": list(periods) if periods else None,
            "start_time": start_time,
            "end_time": end_time,
            "weeks": weeks,
            "raw": item,
        })
    exams = []
    for item in payload.get("exams") or []:
        if not isinstance(item, dict):
            continue
        day = parse_date_value(item.get("date") or item.get("start_date") or item.get("start"))
        start_time = normalize_time(item.get("start_time")) or "09:00"
        end_time = normalize_time(item.get("end_time"))
        if not day:
            continue
        try:
            start = dt.datetime.combine(day, dt.time.fromisoformat(start_time))
        except Exception:
            continue
        end = None
        if end_time:
            try:
                end = dt.datetime.combine(day, dt.time.fromisoformat(end_time))
            except Exception:
                end = None
        if not end or end <= start:
            end = start + dt.timedelta(hours=2)
        course = str(item.get("course") or "").strip()
        name = str(item.get("name") or "").strip() or (course + "考试" if course else "考试")
        exams.append({
            "course": course, "name": name, "start": start, "end": end,
            "location": str(item.get("location") or "").strip(),
            "seat": str(item.get("seat") or "").strip(),
            "teacher": str(item.get("teacher") or "").strip(),
        })
    period_times = {}
    raw_period_times = payload.get("period_times") or []
    if isinstance(raw_period_times, dict):
        raw_period_times = [dict(period=k, **(v if isinstance(v, dict) else {"start": v[0] if isinstance(v, list) and v else None, "end": v[1] if isinstance(v, list) and len(v) > 1 else None}))
                            for k, v in raw_period_times.items()]
    for item in raw_period_times:
        if not isinstance(item, dict):
            continue
        period = _int(item.get("period"))
        start = normalize_time(item.get("start") or item.get("start_time"))
        end = normalize_time(item.get("end") or item.get("end_time"))
        if period > 0 and start and end:
            period_times[period] = (start, end)
    week_start = parse_date_value(payload.get("week_start"))
    current_week = _int(payload.get("current_week"))
    if not week_start and current_week > 0:
        today = now.date()
        monday = today - dt.timedelta(days=today.weekday())
        week_start = monday - dt.timedelta(weeks=current_week - 1)
    if week_start and week_start.weekday() != 0:
        week_start -= dt.timedelta(days=week_start.weekday())
    return {"week_start": week_start, "courses": courses, "exams": exams,
            "period_times": period_times,
            "skipped": skipped, "notes": str(payload.get("notes") or "").strip()}


def parse_structured_api(api_entries, now=None):
    """Try the common 教务 API shape: kcmc/xqj/zc/sjd/jsmc/jsxm/nyr.

    The app replays date-range APIs with a wider range, so this often yields
    the whole semester as one record per class occurrence. Parsing it directly
    is exact and avoids asking the model to merge week numbers.
    """
    import collections
    now = now or dt.datetime.now()
    for entry in api_entries or []:
        text = entry.get("text") if isinstance(entry, dict) else entry
        try:
            obj = json.loads(text) if isinstance(text, str) else text
        except Exception:
            continue
        rows = obj.get("data") if isinstance(obj, dict) else obj
        if not isinstance(rows, list) or len(rows) < 3:
            continue
        grouped = {}
        week_starts = []
        for row in rows:
            if not isinstance(row, dict):
                continue
            if not all(k in row for k in ("kcmc", "xqj", "zc", "sjd")):
                continue
            name = str(row.get("kcmc") or "").strip()
            weekday = normalize_weekday(row.get("xqj"))
            periods = normalize_periods(row.get("sjd"))
            weeks = normalize_weeks(row.get("zc"))
            if not name or not (1 <= weekday <= 7) or not periods or not weeks:
                continue
            teacher = str(row.get("jsxm") or "").strip()
            location = str(row.get("jsmc") or row.get("cdmc") or "").strip()
            key = (name, teacher, location, weekday, tuple(periods))
            bucket = grouped.setdefault(key, set())
            for a, b, _parity in weeks:
                for week in range(a, b + 1):
                    bucket.add(week)
            day = parse_date_value(row.get("nyr") or row.get("rq"))
            if day:
                first_week = weeks[0][0]
                week_starts.append(day - dt.timedelta(days=(first_week - 1) * 7 + (weekday - 1)))
        if not grouped:
            continue
        courses = []
        for (name, teacher, location, weekday, periods), weeks in grouped.items():
            courses.append({
                "name": name, "teacher": teacher, "location": location,
                "weekday": weekday, "periods": list(periods),
                "start_time": None, "end_time": None,
                "weeks": [(w, w, "") for w in sorted(weeks)],
                "raw": {"source": "api"},
            })
        week_start = None
        if week_starts:
            week_start = collections.Counter(week_starts).most_common(1)[0][0]
            if week_start.weekday() != 0:
                week_start -= dt.timedelta(days=week_start.weekday())
        return {"week_start": week_start, "courses": courses, "exams": [],
                "period_times": {}, "skipped": 0,
                "notes": "由页面课程接口直接解析"}
    return None


def extract_timetable_with_ai(page, want_exams=True, want_courses=True, now=None):
    key = read_deepseek_key()
    if not key:
        raise RuntimeError("还没有配置 DeepSeek API key，请在设置里填写，或关闭“AI 识别网页”。")
    tables = page.get("tables") or ""
    if isinstance(tables, list):
        tables = "\n\n".join(str(x) for x in tables if x)
    items = page.get("items") or []
    if isinstance(items, list):
        items = "\n".join(str(x) for x in items if x)
    api = page.get("api") or []
    if isinstance(api, list):
        chunks = []
        for entry in api:
            if isinstance(entry, dict):
                chunks.append(str(entry.get("text") or ""))
            else:
                chunks.append(str(entry))
        api = "\n\n".join(chunks)
    text = str(page.get("text") or "")
    items = items[:MAX_TABLE_CHARS]
    tables = tables[:MAX_TABLE_CHARS]
    text = text[:MAX_TEXT_CHARS]
    api = api[:MAX_API_CHARS]
    goal = "课程表和考试安排" if want_courses and want_exams else ("考试安排" if want_exams else "课程表")
    extra = ""
    if not want_courses:
        extra += "\n只提取考试安排，courses 必须返回空数组。"
    if not want_exams:
        extra += "\nexams 必须返回空数组。"
    prompt = (
        "请从这个网页中提取%s。%s\n"
        "页面 URL：%s\n最终 URL：%s\n标题：%s\n\n"
        "【接口返回的课程 JSON，最可靠，优先依据】\n%s\n\n"
        "【课程单元格，其次】\n%s\n\n"
        "【网页表格】\n%s\n\n【网页可见文字】\n%s\n"
    ) % (
        goal, extra,
        str(page.get("url") or ""),
        str(page.get("final_url") or page.get("url") or ""),
        str(page.get("title") or ""),
        api or "（没有捕获到课程接口）",
        items or "（没有单独的课程卡片）",
        tables or "（没有 table 元素）",
        text,
    )
    raw = call_deepseek(key, prompt)
    try:
        payload = parse_json_loose(raw)
    except Exception as exc:
        raise RuntimeError("AI 返回内容不是有效 JSON：" + str(exc))
    result = normalize_ai_payload(payload, now)
    if not want_exams:
        result["exams"] = []
    if not want_courses:
        result["courses"] = []
    return result


def run_ai_page_import(args, now, progress, result):
    do_schedule = not args.no_schedule
    do_exam = not args.no_exam
    if not do_schedule and not do_exam:
        raise RuntimeError("课表和考试至少选择一项")

    course_page = load_page_json(args.page_json) if args.page_json else None
    exam_page = load_page_json(args.exam_page_json) if args.exam_page_json else None
    if do_schedule and course_page is None:
        raise RuntimeError("没有收到课表页面内容。")
    if do_exam and exam_page is None and course_page is None:
        raise RuntimeError("没有收到考试页面内容。")

    same_page = False
    if args.page_json and args.exam_page_json:
        try:
            same_page = Path(args.page_json).resolve() == Path(args.exam_page_json).resolve()
        except Exception:
            same_page = False
    separate_exam_page = bool(exam_page is not None and not same_page)

    progress("fetch")
    source_note = "AI 网页识别"
    course_ai = None
    course_ai_from_api = False
    if do_schedule:
        course_ai = parse_structured_api(course_page.get("api") or [], now)
        if course_ai:
            course_ai_from_api = True
            source_note = "AI 网页识别 · 课程接口"
        else:
            course_ai = extract_timetable_with_ai(
                course_page,
                want_exams=do_exam and not separate_exam_page,
                want_courses=True,
                now=now)

    exams = []
    if do_exam:
        if separate_exam_page:
            exam_ai = extract_timetable_with_ai(exam_page, want_exams=True, want_courses=False, now=now)
            exams = exam_ai["exams"]
            source_note += " · 考试页"
        elif course_ai is not None:
            # 没有单独考试页时沿用课表页的考试信息；结构化课程接口本身没有考试，
            # 不再为此额外调用一次 AI。
            exams = course_ai.get("exams") or []

    year_label, marker, default_start, default_xnm, default_xqm = semester(now)
    xnm = args.xnm or default_xnm
    xqm = args.xqm or default_xqm
    week_start = (course_ai or {}).get("week_start") or default_start
    if args.week_start:
        try:
            week_start = dt.date.fromisoformat(args.week_start)
        except Exception:
            pass

    if do_schedule:
        courses = course_ai["courses"]
        if not courses:
            raise RuntimeError("AI 没有从网页中识别出可用课程；请确认页面是课表页并已登录，或关闭“AI 识别网页”。")
        path = ACADEMIC / f"{year_label}-课表{marker}.json"
        ACADEMIC.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({
            "semester": year_label, "marker": marker,
            "week_start": iso(dt.datetime.combine(week_start, dt.time())),
            "courses": courses, "source": "ai", "notes": course_ai["notes"],
            "period_times": {str(k): list(v) for k, v in (course_ai.get("period_times") or {}).items()},
        }, ensure_ascii=False, indent=2), encoding="utf-8")
        result["schedule_file"] = str(path)
        progress("calendar")
        added, skipped, _, _, _ = add_courses(courses, now, week_start, args.scope,
                                              period_map=course_ai.get("period_times"))
        result["course_added"] = added
        result["course_skipped"] = skipped
        log(f"课表：写入 {added} 项，未变化 {skipped} 项，本周第 {((now.date()-week_start).days//7)+1} 周")

    if do_exam:
        progress("calendar")
        ea, eu, elist = add_exams(exams, now, now + dt.timedelta(days=120), source="AI 网页识别")
        result["exam_added"] = ea
        result["exam_updated"] = eu
        result["exams"] = elist
        log(f"考试：写入 {ea} 项，更新 {eu} 项")

    result["ok"] = True
    result["message"] = "处理完成（%s）" % source_note


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--result", required=True)
    ap.add_argument("--week-start", default="")
    ap.add_argument("--xnm", default="")
    ap.add_argument("--xqm", default="")
    ap.add_argument("--no-schedule", action="store_true")
    ap.add_argument("--no-exam", action="store_true")
    ap.add_argument("--progress", default="")
    ap.add_argument("--scope", default="threeWeeks")
    ap.add_argument("--page-json", default="",
                    help="应用内隐藏浏览器抓取的课表网页内容 JSON")
    ap.add_argument("--exam-page-json", default="",
                    help="应用内隐藏浏览器抓取的考试网页内容 JSON")
    args = ap.parse_args()
    def progress(phase):
        if not args.progress:
            return
        try:
            Path(args.progress).write_text(json.dumps({"phase":phase}, ensure_ascii=False), encoding="utf-8")
        except Exception:
            pass
    progress("fetch")
    now = now_local()
    result = {"ok": False, "course_added": 0, "course_skipped": 0,
              "exam_added": 0, "exam_updated": 0, "exams": [], "message": "", "schedule_file": ""}
    try:
        if args.page_json or args.exam_page_json:
            run_ai_page_import(args, now, progress, result)
            Path(args.result).write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
            print(json.dumps(result, ensure_ascii=False, indent=2))
            return
        year_label, marker, default_start, default_xnm, default_xqm = semester(now)
        xnm = args.xnm or default_xnm
        xqm = args.xqm or default_xqm
        week_start = dt.date.fromisoformat(args.week_start) if args.week_start else default_start
        do_schedule = not args.no_schedule
        do_exam = not args.no_exam
        if not do_schedule and not do_exam:
            raise RuntimeError("课表和考试至少选择一项")
        current_week = ((now.date() - week_start).days // 7) + 1
        if current_week < 1: raise RuntimeError("当前日期不在校历内")
        days_to_next_monday = (7 - now.weekday()) % 7
        if days_to_next_monday == 0: days_to_next_monday = 7
        target_start = now.date() + dt.timedelta(days=days_to_next_monday)
        target_end = target_start + dt.timedelta(days=20)
        path = None
        if do_schedule:
            path = find_schedule_file(now, marker, year_label)
            courses, raw_obj = ([], None)
            if path:
                courses, raw_obj = load_courses_from_file(path)
                log(f"课表文件：{path}")
            if not courses:
                log("没有可用课表文件，开始查询教务课表")
                page, text = scrape_schedule(xnm, xqm)
                courses = page.get("courses") or parse_tables(page)
                if not courses:
                    raise RuntimeError("未能从课表页面解析出课程")
                path = ACADEMIC / f"{year_label}-课表{marker}.json"
                ACADEMIC.mkdir(parents=True, exist_ok=True)
                path.write_text(json.dumps({"semester":year_label,"marker":marker,"week_start":iso(dt.datetime.combine(week_start, dt.time())),"courses":courses,"raw_page":page}, ensure_ascii=False, indent=2), encoding="utf-8")
                log(f"已保存课表：{path}")
            result["schedule_file"] = str(path) if path else ""
            progress("calendar")
            added, skipped, _, _, _ = add_courses(courses, now, week_start, args.scope,
                                              period_map=ai.get("period_times"))
            extra_added = 0; extra_skipped = 0
            if args.scope == "all":
                # Also import future courses from other locally saved
                # semesters and any future terms the academic system exposes.
                seen_files = {path.resolve()} if path else set()
                try:
                    for candidate in ACADEMIC.glob("*课表*.json"):
                        if candidate.resolve() in seen_files:
                            continue
                        other_courses, other_obj = load_courses_from_file(candidate)
                        if not other_courses or not isinstance(other_obj, dict):
                            continue
                        raw_start = other_obj.get("week_start")
                        try:
                            other_start = dt.date.fromisoformat(str(raw_start)[:10])
                        except Exception:
                            continue
                        if other_start + dt.timedelta(weeks=40) < now.date():
                            continue
                        a, k, _, _, _ = add_courses(other_courses, now, other_start, "all")
                        extra_added += a; extra_skipped += k
                except Exception as exc:
                    log(f"其他学期本地课表跳过：{exc}")
                try:
                    base_year = int(xnm)
                    base_term = int(xqm)
                    candidates = []
                    for xn in (base_year, base_year + 1):
                        for xq in (3, 12, 16):
                            if xn == base_year and xq == base_term:
                                continue
                            start = term_week_start(xn, xq)
                            if start and start >= now.date() - dt.timedelta(weeks=2):
                                candidates.append((xn, xq, start))
                    for xn, xq, start in candidates:
                        try:
                            page, _ = scrape_schedule(str(xn), str(xq))
                            extra_courses = page.get("courses") or []
                            if extra_courses:
                                a, k, _, _, _ = add_courses(extra_courses, now, start, "all")
                                extra_added += a; extra_skipped += k
                        except Exception:
                            continue
                except Exception as exc:
                    log(f"其他学期在线课表跳过：{exc}")
            result["course_added"] = added + extra_added
            result["course_skipped"] = skipped + extra_skipped
            log(f"课程：新增 {result['course_added']}，跳过 {result['course_skipped']}，范围 {args.scope}，本周第 {current_week} 周")
        if do_exam:
            log("查询考试")
            if not login(): raise RuntimeError("教务系统登录失败，请打开登录窗口重新登录。")
            exams = fetch_exams(now, xnm, int(xqm))
            progress("calendar")
            ea, eu, elist = add_exams(exams, now, target_end)
            result["exam_added"] = ea; result["exam_updated"] = eu; result["exams"] = elist
        result["ok"] = True; result["message"] = "处理完成"
    except Exception as exc:
        result["message"] = str(exc)
        log("ERROR " + str(exc))
    Path(args.result).write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
