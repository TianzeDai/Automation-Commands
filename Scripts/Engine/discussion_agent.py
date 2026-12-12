#!/usr/bin/env python3
"""教师参与主题的 AI 讨论助手。

范围：只处理中国大学MOOC讨论区里带“教师参与”的主题；每个主题最多一条回复。
Key 从 macOS 钥匙串读取，不写入文件或日志。
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from datetime import datetime
from pathlib import Path

try:
    from ai_usage import record_usage
except ImportError:
    # 源码目录里 ai_usage.py 位于 Scripts/Shared/；打包后与脚本同目录。
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "Shared"))
    try:
        from ai_usage import record_usage
    except ImportError:  # 缺少用量模块时不影响讨论回复本身
        def record_usage(*args, **kwargs):
            return None

KEYCHAIN_SERVICE = "com.automationcommands.deepseek"
# 讨论区里显示的用户名，只用于判断“我是否已经回复过”。默认留空，
# 由应用设置传入；不在代码里写死任何人的真实姓名。
MY_NAME = os.environ.get("AL_MY_NAME", "").strip()
APP_SUPPORT = Path.home() / "Documents/auto-command/data"
REPORT = Path.home() / "Documents/auto-command/reports/自动化指令-讨论报告.md"
RECORDS = APP_SUPPORT / "discussion_records.json"
MANUAL = APP_SUPPORT / "discussion_manual_replies.json"

def course_context(url, name=""):
    """从用户选中的课程 URL 推导讨论区地址；不在代码里保存任何课程清单。"""
    url = (url or "").strip()
    if not url:
        raise RuntimeError("没有收到课程 URL。")
    parsed = urllib.parse.urlparse(url)
    match = re.match(r"^(/(?:mooc/)?learn/[^/]+)", parsed.path)
    if not match:
        raise RuntimeError("课程 URL 不是中国大学MOOC学习页：" + url)
    prefix = "https://www.icourse163.org" + match.group(1) + "/"
    tid = urllib.parse.parse_qs(parsed.query).get("tid", [""])[0]
    forum = prefix + "forum" + ("?tid=" + tid if tid else "")
    return {"name": (name or "").strip() or "中国大学MOOC课程", "forum": forum,
            "prefix": prefix, "learn": url}

JS_FILE = Path(tempfile.gettempdir()) / "al_discussion.js"

# 应用内浏览器通道：为 True 时不再驱动 Safari，而是把 open/JS 请求写进 stdout，
# 由「自动化指令」自己用隐藏 WKWebView 执行。协议独占真正的 stdout，
# 其余日志全部改走 stderr，避免污染 JSON 行。
APP_BROWSER = None
# 选题范围：teacher = 只处理带“教师参与”的主题；all = 讨论区全部主题。
SCOPE = "teacher"
_REAL_STDOUT = sys.stdout


class AppBrowserClient:
    """和主应用之间的行协议：{"id":n,"op":"open|js",...} -> {"id":n,"ok":...,"result":...}"""

    def __init__(self):
        self.seq = 0

    def call(self, op, **fields):
        self.seq += 1
        request = {"id": self.seq, "op": op, **fields}
        _REAL_STDOUT.write(json.dumps(request, ensure_ascii=False) + "\n")
        _REAL_STDOUT.flush()
        line = sys.stdin.readline()
        if not line:
            raise RuntimeError("应用内浏览器已断开连接")
        reply = json.loads(line)
        if not reply.get("ok"):
            raise RuntimeError(reply.get("error") or "应用内浏览器执行失败")
        return reply.get("result", "")

    def open(self, url, wait=3.0):
        self.call("open", url=url)
        if wait:
            time.sleep(wait)

    def js(self, code, timeout=30):
        return self.call("js", code=code)


def run_osascript(script, timeout=30):
    p = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=timeout)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())
    return p.stdout.strip()


def safari_js(js, timeout=30):
    if APP_BROWSER is not None:
        return APP_BROWSER.js(js, timeout=timeout)
    JS_FILE.write_text(js, encoding="utf-8")
    # Safari 可能被用户关掉了所有窗口；window 1 不存在时先建一个，
    # 否则会报 -1719（无效的索引）导致整场讨论失败。
    script = f'''tell application "Safari"
  if (count of windows) is 0 then make new document
  set d to missing value
  repeat with t in tabs of window 1
    try
      if (URL of t) contains "forum" then set d to t
    end try
  end repeat
  if d is missing value then set d to current tab of window 1
  set current tab of window 1 to d
  return do JavaScript (read POSIX file "{JS_FILE}" as «class utf8») in d
end tell'''
    return run_osascript(script, timeout=timeout)


def open_url(url, wait=3.0):
    if APP_BROWSER is not None:
        return APP_BROWSER.open(url, wait=wait)
    script = f'''tell application "Safari"
  if (count of windows) is 0 then make new document
  set d to missing value
  repeat with t in tabs of window 1
    try
      if (URL of t) contains "forum" then set d to t
    end try
  end repeat
  if d is missing value then
    set d to make new tab at end of tabs of window 1 with properties {{URL:"{url}"}}
  else
    set URL of d to "{url}"
  end if
  set current tab of window 1 to d
  activate
end tell'''
    run_osascript(script, timeout=20)
    time.sleep(wait)


def wait_ready(js_check, tries=60, delay=1.0):
    for _ in range(tries):
        try:
            if safari_js(f"Boolean({js_check})") in ("true", "True", "1"):
                return True
        except Exception:
            pass
        time.sleep(delay)
    return False


def read_key():
    p = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
                       capture_output=True, text=True)
    key = p.stdout.strip()
    if p.returncode != 0 or not key:
        raise RuntimeError("没有在钥匙串里找到 DeepSeek API key，请先在应用齿轮里配置。")
    return key


def deepseek(key, course, title, question):
    prompt = f"""你是中国大学MOOC《{course}》课程的学生，正在参加老师的课堂讨论。
讨论主题：{title}
老师的问题：{question}
请写一条能体现自己理解的回复，150到220个汉字，直接回答问题，讲清原理、条件或判断依据；不要标题、序号、Markdown、客套话；不要编造实验数据；不要提“作为AI”；语气自然，像学生课堂讨论。只输出回复正文。"""
    body = json.dumps({
        "model": "deepseek-chat",
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": 700,
        "temperature": 0.7,
    }, ensure_ascii=False).encode("utf-8")
    last = ""
    for attempt in range(3):
        try:
            req = urllib.request.Request(
                "https://api.deepseek.com/chat/completions",
                data=body,
                headers={"Content-Type": "application/json", "Authorization": "Bearer " + key},
            )
            with urllib.request.urlopen(req, timeout=60) as r:
                data = json.load(r)
            record_usage("discussion", data.get("usage"),
                         data.get("model") or "deepseek-chat")
            text = data["choices"][0]["message"]["content"].strip()
            text = re.sub(r"^```(?:text)?\s*", "", text)
            text = re.sub(r"\s*```$", "", text)
            text = re.sub(r"^\s*(回复|回答)[:：]\s*", "", text)
            text = text.strip().strip('"').strip("“”")
            if len(text) >= 40:
                return text
            last = "模型返回内容过短"
        except Exception as exc:
            last = str(exc)
            time.sleep(2 + attempt * 2)
    raise RuntimeError(last)


def open_forum(course):
    """打开讨论区；站点偶尔会把旧 forum 地址跳回课程首页，这里重试几次。"""
    for _ in range(3):
        open_url(course["forum"], wait=4)
        href = safari_js("String(location.href)") or ""
        if "/forum" in href:
            return True
        try:
            open_url(course.get("learn") or course["forum"], wait=4)
        except Exception:
            pass
    return False


def collect_teacher_topics(course, scope="teacher"):
    # 先打开学习页，让会话和站点状态就绪，再进讨论区。
    try:
        open_url(course.get("learn") or course["forum"], wait=5)
    except Exception:
        pass
    if not open_forum(course):
        raise RuntimeError("没能进入讨论区（被跳回课程首页），请确认已加入该课程并在应用内登录。")
    # 讨论区是异步模块：等「正在加载讨论区」消失或出现帖子链接，
    # 只看链接总数会在页面还停在骨架屏时就误判失败。
    ready = "(function(){var t=document.body?document.body.innerText:'';" \
            "return document.querySelectorAll(\"a[href*='forum/detail']\").length>0" \
            "||(document.querySelectorAll('a').length>20&&t.indexOf('正在加载讨论区')<0);})()"
    if not wait_ready(ready):
        raise RuntimeError("讨论区没有加载完成")
    teacher_only = "true" if scope == "teacher" else "false"
    js = r'''(()=>{
      const best = new Map();
      for (const a of document.querySelectorAll('a')) {
        if (!a.href.includes('forum/detail')) continue;
        const t = (a.innerText || '').replace(/\s+/g, ' ').trim();
        if (!t) continue;
        const prev = best.get(a.href);
        if (!prev || t.length > prev.length) best.set(a.href, t);
      }
      const out = [];
      for (const [url, raw] of best) {
        const teacher = raw.indexOf('教师参与') === 0;
        if (TEACHER_ONLY && !teacher) continue;
        out.push({title: raw.replace(/^教师参与\s*/, ''), url});
        if (out.length >= 60) break;
      }
      return JSON.stringify(out);
    })()'''.replace("TEACHER_ONLY", teacher_only)
    topics = json.loads(safari_js(js))
    if not topics:
        text = safari_js("String(document.body ? document.body.innerText.slice(0, 600) : '')") or ""
        if any(key in text for key in ("扫码登录", "账号密码登录", "请先登录", "登录后即可")):
            raise RuntimeError("应用内浏览器还没有登录慕课：请先在应用里打开登录窗口登录，再运行讨论。")
    return topics


def extract_topic():
    name_js = json.dumps(MY_NAME, ensure_ascii=False)
    js = r'''(()=>{
      const h = document.querySelector('h1.text-2xl');
      const rich = document.querySelector('.forum-rich-content');
      const ps = [...document.querySelectorAll('p')]
        .filter(p => !p.className && (p.innerText || '').trim().length > 5);
      const myName = %s;
      return JSON.stringify({
        title: h ? h.innerText.trim() : '',
        question: rich ? rich.innerText.trim() : (ps.length ? ps[0].innerText.trim() : ''),
        hasMe: myName ? (document.body.innerText || '').includes(myName) : false,
        editor: !!document.querySelector('.ql-editor'),
        button: !!document.querySelector('.forum-reply-submit')
      });
    })()''' % name_js
    return json.loads(safari_js(js))


def fill_reply(reply):
    js = '''(()=>{
      const ed = document.querySelector('.ql-editor');
      if (!ed) return JSON.stringify({ok:false, reason:'no-editor'});
      ed.focus();
      document.execCommand('selectAll', false, null);
      document.execCommand('delete', false, null);
      document.execCommand('insertText', false, %s);
      const btn = document.querySelector('.forum-reply-submit');
      return JSON.stringify({ok:true, len:(ed.innerText||'').length, disabled: btn ? btn.disabled : null});
    })()''' % json.dumps(reply, ensure_ascii=False)
    return json.loads(safari_js(js))


def submit_reply():
    js = """(()=>{const b=document.querySelector('.forum-reply-submit');if(!b)return 'no-button';b.click();return 'clicked';})()"""
    return safari_js(js)


def body_contains(reply):
    needle = reply[:26]
    if MY_NAME:
        js = "(()=>JSON.stringify({hasMe:(document.body.innerText||'').includes(%s),hasReply:(document.body.innerText||'').includes(%s)}))()" % (
            json.dumps(MY_NAME, ensure_ascii=False), json.dumps(needle, ensure_ascii=False))
    else:
        js = "(()=>JSON.stringify({hasMe:false,hasReply:(document.body.innerText||'').includes(%s)}))()" % (
            json.dumps(needle, ensure_ascii=False))
    return json.loads(safari_js(js))


def load_json(path, default):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return default


def save_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def write_report(rows):
    now = datetime.now().strftime("%Y-%m-%d %H:%M")
    lines = [
        "# 自动化指令 · 课堂讨论报告",
        "",
        f"生成时间：{now}",
        "",
        "范围：" + ("仅中国大学MOOC讨论区中带“教师参与”的主题" if SCOPE == "teacher"
                    else "中国大学MOOC讨论区的全部主题")
        + "；每个主题最多一条回复，已回复的主题不重复发布。",
        "说明：回复由 DeepSeek 根据主题问题生成，经页面自动填入并发布，供课后复盘学习。",
        "",
    ]
    by_course = {}
    for row in rows:
        by_course.setdefault(row.get("course", "课程"), []).append(row)
    for course, items in by_course.items():
        lines += [f"## {course}", ""]
        for i, row in enumerate(items, 1):
            lines += [f"### {i}. {row['title']}", "", f"问题：{row.get('question','')}", ""]
            if row.get("status") == "posted":
                lines += [row.get("reply", ""), ""]
            elif row.get("status") == "existing":
                lines += ["> 此主题此前已有我的回复，本次未重复发布。", ""]
            else:
                lines += [f"> 未发布：{row.get('error','')}", ""]
            if row.get("reply") and row.get("status") != "posted":
                lines += ["原回复：", "", row["reply"], ""]
            if row.get("time"):
                lines += [f"时间：{row['time']}", ""]
            lines += [f"链接：{row.get('url','')}", ""]
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("\n".join(lines), encoding="utf-8")
    return REPORT


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--course-url", required=True, help="当前选中的中国大学MOOC课程 URL")
    ap.add_argument("--course-name", default="", help="课程名称，用于提示词和报告")
    ap.add_argument("--only", default="", help="只处理标题包含该文本的主题")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--app-browser", action="store_true",
                    help="用应用内浏览器执行，不打开也不激活 Safari")
    ap.add_argument("--scope", choices=["teacher", "all"], default="teacher",
                    help="teacher=只处理教师参与主题；all=讨论区全部主题")
    ap.add_argument("--my-name", default="",
                    help="讨论区里显示的你的名字，用于判断是否已经回复；留空则跳过该判断")
    args = ap.parse_args()
    global SCOPE, MY_NAME
    SCOPE = args.scope
    if args.my_name.strip():
        MY_NAME = args.my_name.strip()
    if args.app_browser:
        # 协议独占 stdout，后续所有 print 都进日志（stderr）。
        global APP_BROWSER
        APP_BROWSER = AppBrowserClient()
        sys.stdout = sys.stderr

    key = None if args.dry_run else read_key()
    records = load_json(RECORDS, {})
    manual = load_json(MANUAL, {})
    rows = []
    course = course_context(args.course_url, args.course_name)
    for course in [course]:
        print(f"\n== {course['name']} ==", flush=True)
        topics = collect_teacher_topics(course, args.scope)
        print(f"讨论主题：{len(topics)}", flush=True)
        if args.only:
            topics = [t for t in topics if args.only in t["title"]]
        for topic in topics:
            print("·", topic["title"], flush=True)
            open_url(topic["url"], wait=3.5)
            if not wait_ready("document.querySelector('h1.text-2xl') && document.querySelector('.ql-editor')", tries=40):
                row = {**topic, "course": course["name"], "status": "failed", "error": "主题页没有加载完成"}
                rows.append(row)
                print("  FAILED load", flush=True)
                continue
            info = extract_topic()
            row = {
                **topic,
                "course": course["name"],
                "question": info.get("question", ""),
                "status": "pending",
            }
            if topic["url"] in records:
                row["status"] = "existing"
                row["reply"] = records[topic["url"]].get("reply", "")
                rows.append(row)
                print("  SKIP recorded", flush=True)
                continue
            if info.get("hasMe"):
                row["status"] = "existing"
                if topic["url"] in manual:
                    row["reply"] = manual[topic["url"]]
                rows.append(row)
                print("  SKIP already replied", flush=True)
                continue
            if args.dry_run:
                row["status"] = "dry-run"
                rows.append(row)
                print("  DRY", info.get("question", "")[:50], flush=True)
                continue
            try:
                reply = deepseek(key, course["name"], info.get("title") or topic["title"], info.get("question") or topic["title"])
                print(f"  生成 {len(reply)} 字", flush=True)
                filled = fill_reply(reply)
                if not filled.get("ok") or filled.get("len", 0) < 20:
                    raise RuntimeError(f"编辑器未填入：{filled}")
                time.sleep(0.4)
                submit_reply()
                time.sleep(4.5)
                check = body_contains(reply)
                if check.get("hasReply"):
                    row["status"] = "posted"
                    row["reply"] = reply
                    row["time"] = datetime.now().strftime("%Y-%m-%d %H:%M")
                    records[topic["url"]] = {"title": topic["title"], "reply": reply, "time": datetime.now().isoformat(timespec="seconds")}
                    print("  POSTED", flush=True)
                elif check.get("hasMe"):
                    row["status"] = "existing"
                    row["reply"] = reply
                    print("  already present after submit", flush=True)
                else:
                    raise RuntimeError("提交后页面没有出现回复")
            except Exception as exc:
                row["status"] = "failed"
                row["error"] = str(exc)
                print("  FAILED", exc, flush=True)
            rows.append(row)
            save_json(RECORDS, records)
            time.sleep(1.0)

    report = write_report(rows)
    counts = {}
    for row in rows:
        counts[row["status"]] = counts.get(row["status"], 0) + 1
    print("\n完成", counts, "报告:", report, flush=True)


if __name__ == "__main__":
    main()
