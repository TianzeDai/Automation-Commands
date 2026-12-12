#!/usr/bin/env python3
"""Import the next three weeks of timetable blocks and upcoming exams.

The script reuses a locally cached timetable when one exists. Otherwise it
uses the Cookie session captured by the app's login window to query the
academic system, then saves a JSON timetable under the app data directory.
Calendar writes are limited to 课程与考试; existing events are never deleted.
"""
import argparse, datetime as dt, http.cookiejar, json, os, re, time, urllib.parse, urllib.request
from pathlib import Path

HOME = Path.home()
DATA = HOME / "Documents/auto-command/data"
# 本地课表缓存目录，可由环境变量覆盖；不再依赖某个固定工作区。
ACADEMIC = Path(os.environ.get("AL_ACADEMIC_DIR") or (DATA / "academic"))
CAL = "课程与考试"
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
            out.append({"calendar": f[0], "uid": f[1], "summary": f[2], "start": f[3], "end": f[4], "description": f[5]})
    return out


def create_event(summary, start, end, location, notes, alarms):
    a = list(alarms) + [""] * (3 - len(alarms))
    return calendar_helper("cal_add3.applescript", CAL, summary, iso(start), iso(end), location, notes, *a[:3])


def update_label(uid, summary, notes):
    return calendar_helper("cal_update_label.applescript", CAL, uid, summary, notes)


def normalized(s):
    return re.sub(r'\s+', '', s or "").lower()


PERIOD_START = {1: "08:00", 3: "10:00", 5: "14:30", 7: "16:30", 9: "19:00", 11: "20:40"}
PERIOD_END = {2: "09:40", 4: "11:40", 6: "16:10", 8: "18:10", 10: "20:35", 12: "22:15"}


def period_time(run):
    start = PERIOD_START.get(run[0])
    end = PERIOD_END.get(run[1])
    if start and end:
        return start, end
    # A single odd/even period or an unusual range: fall back to its block.
    pair_start = run[0] if run[0] % 2 == 1 else run[0] - 1
    pair_end = run[1] if run[1] % 2 == 0 else run[1] + 1
    return PERIOD_START.get(pair_start), PERIOD_END.get(pair_end)


def add_courses(courses, now, week_start, scope="threeWeeks"):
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
    existing_keys = set()
    for ev in existing:
        try:
            s = dt.datetime.fromisoformat(ev["start"])
            existing_keys.add((normalized(ev["summary"]), s.replace(second=0, microsecond=0)))
        except Exception:
            pass
    added = 0; skipped = 0
    # Merge contiguous periods of the same course on the same day/week.
    grouped = {}
    for c in courses:
        if not c.get("periods") or not c.get("weekday") or not c.get("weeks"):
            continue
        key = (c["name"], c["teacher"], c["location"], c["weekday"], tuple(map(tuple, c["weeks"])))
        grouped.setdefault(key, []).append(c)
    for (name, teacher, location, weekday, _), items in grouped.items():
        periods = sorted({tuple(i["periods"]) for i in items})
        # Build course runs from contiguous period pairs.
        runs = []
        for p in periods:
            if runs and p[0] == runs[-1][1] + 1:
                runs[-1] = (runs[-1][0], p[1])
            else:
                runs.append(p)
        weeks = items[0]["weeks"]
        for week_no in range(current_week, last_week + 1):
            if not week_matches(week_no, weeks):
                continue
            for run in runs:
                start_end = period_time(run)
                if not start_end or not start_end[0] or not start_end[1]:
                    continue
                date = week_start + dt.timedelta(days=(week_no - 1) * 7 + (weekday - 1))
                sh, sm = map(int, start_end[0].split(":")); eh, em = map(int, start_end[1].split(":"))
                start = dt.datetime.combine(date, dt.time(sh, sm))
                end = dt.datetime.combine(date, dt.time(eh, em))
                if start < now or start >= horizon:
                    continue
                summary = f"{name}（{run[0]}-{run[1]}节）"
                key = (normalized(summary), start.replace(second=0, microsecond=0))
                if key in existing_keys:
                    skipped += 1; continue
                notes = f"教师：{teacher or '未注明'}。周次：{'、'.join(f'{a}-{b}周{c}' for a,b,c in weeks)}。第{week_no}周上课。"
                create_event(summary, start, end, location or "", notes, [iso(start - dt.timedelta(minutes=20))])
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


def add_exams(exams, now, notify_end):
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
        notes = f"座位号：{ex['seat'] or '未注明'}。教师：{ex['teacher'] or '未注明'}。考试名称：{ex['name']}。来源：教务系统考试查询。"
        if ex["start"].date() <= notify_end:
            all_upcoming.append({"title":title,"start":iso(ex["start"]),"location":ex["location"]})
        if match:
            if (not match["summary"].startswith(("📝","🚨","🎯","💻","🧪","🗣️"))) or ("来源：教务系统考试查询" not in match.get("description", "")):
                update_label(match["uid"], title, notes)
                updated += 1
            continue
        create_event(title, ex["start"], ex["end"], ex["location"], notes,
                     [iso(ex["start"] - dt.timedelta(days=1)), iso(ex["start"] - dt.timedelta(hours=1))])
        existing.append({"summary":title,"start":iso(ex["start"]),"calendar":CAL})
        added += 1; added_list.append({"title":title,"start":iso(ex["start"]),"location":ex["location"]})
    return added, updated, all_upcoming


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
            added, skipped, _, _, _ = add_courses(courses, now, week_start, args.scope)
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
