#!/usr/bin/env python3
"""Export recent chat panes from WeChat/QQ/WeCom using the existing OCR/UIA toolkit.

It only reads screens, clicks chat-list rows, and saves OCR text. It never sends
messages or changes any chat. When an app is logged out it brings the login
panel forward, tries an explicit login button, waits for the user to scan the
QR code (up to --login-timeout seconds), and reports the failure per app.
"""
import argparse, datetime, hashlib, json, re, shutil, signal, subprocess, time
from pathlib import Path
import uia

ROOT = Path(__file__).resolve().parent
STATE_DIR = Path.home() / "Documents/auto-command/data"
APPS = {
    "wechat": {"owner": "微信", "bundle": "wechat", "name": "微信"},
    "qq": {"owner": "QQ", "bundle": "qq", "name": "QQ"},
    "wecom": {"owner": "企业微信", "bundle": "wecom", "name": "企业微信"},
}
TIME_RE = re.compile(r'(今天|昨天|前天)?\s*(\d{1,2}):(\d{2})$')
DATE_RE = re.compile(r'(\d{1,2})/(\d{1,2})$')
SKIP_KEYWORDS = []
# 「AI分析」：把全部聊天记录交给 AI 判断；关闭内置的 QQ「年级」自动跳过规则。
# 用户明确写在「不读取的群聊关键词」里的会话仍然跳过。
AI_ANALYSIS = False
PROGRESS_PATH = None
LOGIN_TIMEOUT = 120
# 无人值守登录时，先在后景点登录键；这么多次/秒都点不成功才请 UI 把窗口提到前台。
MANUAL_LOGIN_GRACE = 15
# wait_for_login 是否请求过“手动登录”（之后需要收尾隐藏）。
LOGIN_MANUAL_USED = False
# 无人值守：截图/OCR 不激活窗口；点击和滚动通过后台事件注入完成，
# 不改变 WindowServer 前台 App。下面的 begin_focus/end_focus 仅作为
# 辅助工具缺失时的兼容回退。
UNATTENDED = False
FOCUS_SWITCHES = 0
RESTORE_STATE_PATH = None
RESTORE_OWNER = ""
BG_SESSION = None  # (pid, windowID, frame) for the active background input session
PARKED_WINDOWS = {}  # app_key -> winmove park state (windows are offscreen but visible)


def _install_stop_handlers():
    """Restore the user's window/focus even when the UI stops the run."""
    def _stop(signum, frame):
        try:
            stop_bg_session()
        except Exception:
            pass
        try:
            for _app_key in list(PARKED_WINDOWS):
                _restore_windows(_app_key)
        except Exception:
            pass
        try:
            # 无人值守不移动任何窗口，也不激活任何 App：保持用户当前所在位置。
            if RESTORE_STATE_PATH and not UNATTENDED:
                restore_window_state(Path(RESTORE_STATE_PATH))
        except Exception:
            pass
        try:
            if (not UNATTENDED) and RESTORE_OWNER:
                subprocess.run(["open", "-a", RESTORE_OWNER], capture_output=True, timeout=10)
                # 聊天软件可能还处在一次激活动画里，稍后再还一次焦点。
                time.sleep(0.8)
                subprocess.run(["open", "-a", RESTORE_OWNER], capture_output=True, timeout=10)
        except Exception:
            pass
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

# A scan-code/expired-session screen. These strings only appear while the app
# is waiting for the user to log in, never in a normal chat window.
LOGIN_TEXT_RE = re.compile(
    r'扫码登录|扫一扫登录|二维码登录|手机扫码|使用手机|请使用微信|微信扫一扫|'
    r'账号密码登录|密码登录|验证码登录|短信验证码|切换账号|重新登录|登录已过期|'
    r'已在其他设备登录|已锁定|请解锁')
# Buttons that can finish a login without a password prompt (saved account,
# phone confirmation, etc.). We only click an exact label, never a menu item.
LOGIN_BUTTON_LABELS = {
    '登录', '登陆', '立即登录', '确认登录', '解锁', '进入微信', '进入企业微信',
    '进入QQ', '进入 QQ', '进入', '重新登录', '重新登陆',
}
# Text that only exists after the chat list has rendered. Used for narrow
# windows where the login panel and a resized chat window are hard to tell
# apart by size alone.
CHAT_UI_MARKERS = {
    'wechat': ('通讯录', '文件传输助手', '微信团队', '订阅号', '搜索', '聊天', '收藏', '朋友圈'),
    'qq': ('联系人', '群聊', '消息', '搜索', '空间', '频道', '文件传输助手'),
    'wecom': ('通讯录', '工作台', '消息', '文档', '日程', '搜索'),
}


def set_progress(state, app_key="", app_name="", chat="", page=0, remaining=None, message=""):
    if not PROGRESS_PATH:
        return
    data = {
        "state": state,
        "app": app_key,
        "app_name": app_name,
        "chat": chat,
        "page": page,
        "updated": time.time(),
    }
    if remaining is not None:
        data["remaining"] = remaining
    if message:
        data["message"] = message
    try:
        tmp = PROGRESS_PATH.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        tmp.replace(PROGRESS_PATH)
    except Exception:
        pass

def _user_is_active(threshold=1.0):
    return UNATTENDED and uia.idle_seconds() < threshold


def wait_until_user_idle(threshold=2.0, limit=600):
    """In unattended mode, wait for a quiet moment before borrowing focus."""
    if not UNATTENDED:
        return True
    deadline = time.time() + limit
    while uia.idle_seconds() < threshold:
        if time.time() > deadline:
            return False
        set_progress("waiting", message="等待电脑空闲后继续后台提取")
        time.sleep(0.5)
    return True


def begin_focus(app_key):
    """Borrow the foreground for a short UI interaction.

    Returns ``(allowed, previous_owner)``. Outside unattended mode this is a
    no-op: the existing foreground flow stays exactly as it was.

    In unattended mode no application may ever be activated, not even as a
    fallback.  Callers must use the background ``bg_*`` transport, or skip the
    item; this function always refuses so a missing helper can never raise a
    chat window above the user's work.
    """
    if UNATTENDED:
        return False, ""
    return True, ""


def end_focus(previous_owner):
    """Return the foreground to whatever the user was using.

    Unattended runs never borrow focus, so they must never activate anything
    here either.
    """
    if UNATTENDED or not previous_owner:
        return
    uia.activate_owner(previous_owner)
    time.sleep(0.25)


def background_window(app_key):
    """Find an existing window without activating the app.

    Unlike ``exact_window`` this also accepts windows that are on another
    Space or behind other apps; ``screencapture -l<id>`` can still read them.
    """
    owner = APPS[app_key]["owner"]
    ws = [w for w in uia.winlist().get("windows", [])
          if w.get("owner") == owner and w.get("w", 0) >= 400 and w.get("h", 0) >= 300]
    return max(ws, key=lambda w: w.get("w", 0) * w.get("h", 0)) if ws else None


def start_bg_session(pid, wid, frame):
    global BG_SESSION
    BG_SESSION = (pid, wid, frame)
    uia.bg_begin(pid, wid, frame)


def stop_bg_session():
    global BG_SESSION
    if BG_SESSION is None:
        return
    pid, wid, frame = BG_SESSION
    BG_SESSION = None
    uia.bg_end(pid, wid, frame)


# WeCom is used only as a message reader. These are service/tool entries in
# the 消息 list, not chats that should ever be opened and scrolled.
WECOM_NON_MESSAGE = re.compile(r'文档|邮件提醒|通知消息|应用提醒|行业资讯|智能机器人|工作台|微盘|会议|日程|待办')


def _compact(value):
    return re.sub(r'[^\u4e00-\u9fffA-Za-z0-9]', '', value).lower()


def should_skip_chat(app_key, name):
    compact = _compact(name)
    for keyword in SKIP_KEYWORDS:
        key = _compact(keyword)
        if not key:
            continue
        if key in compact:
            return True
        # OCR often truncates long group names. For longer keywords, accept
        # most 2-character fragments rather than requiring the full phrase.
        if len(key) >= 6:
            grams = [key[i:i+2] for i in range(0, len(key)-1, 2)]
            hits = sum(1 for g in grams if g in compact)
            if hits >= max(2, len(grams)-1):
                return True
    if app_key == "qq" and "年级" in name and not AI_ANALYSIS:
        return True
    if app_key == "wecom" and WECOM_NON_MESSAGE.search(name):
        return True
    return False




def save_window_state(path):
    info = uia.winlist()
    state = {
        "frontmost": info.get("frontmost", ""),
        "windows": [
            {k: w.get(k) for k in ("owner", "name", "pid", "id", "x", "y", "w", "h", "onscreen")}
            for w in info.get("windows", []) if w.get("onscreen")
        ],
    }
    path.write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")
    return state


def restore_window_state(path, activate=True):
    try:
        state = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return
    owner = state.get("frontmost", "")
    # 无人值守不能激活任何 App：否则提取刚结束、进入整理时会突然把
    # 原本记录的前台 App（常常就是自动化指令自己）拉到最前面。
    if activate and owner:
        subprocess.run(["open", "-a", owner], capture_output=True, timeout=20)
    helper = ROOT / "bin" / "setwindowpositions"
    if helper.exists():
        subprocess.run([str(helper), str(path)], capture_output=True, timeout=20)


def exact_window(owner):
    ws = [w for w in uia.winlist().get("windows", [])
          if w.get("onscreen") and w.get("owner") == owner and w.get("w", 0) >= 400 and w.get("h", 0) >= 300]
    return max(ws, key=lambda w: w.get("w", 0) * w.get("h", 0)) if ws else None


def focus_app(key):
    app = APPS[key]
    if UNATTENDED:
        # Hard guard: no caller may foreground a chat app in unattended mode.
        return background_window(key)
    w = None
    for attempt in range(2):
        uia.focus(app["bundle"])
        time.sleep(1.8)
        w = exact_window(app["owner"])
        if w:
            return w
        try:
            subprocess.run(["open", "-b", uia.BIDS.get(app["bundle"], app["bundle"])], capture_output=True, timeout=15)
        except Exception:
            subprocess.run(["open", "-a", app["name"]], capture_output=True, timeout=15)
        time.sleep(2.0)
        w = exact_window(app["owner"])
        if w:
            return w
        time.sleep(0.8)
    return w


def ocr_text(data):
    return "\n".join(l.get("text", "") for l in data.get("lines", []))


def find_login_window(app_key, owner, onscreen_only=True):
    """Find the standalone login panel, which is smaller than the chat window.

    ``onscreen_only=False`` also accepts a panel that sits on another Space or
    behind other apps, which is what unattended mode needs: it may look at the
    panel but must never raise it.
    """
    ws = [w for w in uia.winlist().get("windows", [])
          if (w.get("onscreen") or not onscreen_only) and w.get("owner") == owner
          and 200 <= w.get("w", 0) < 800 and 240 <= w.get("h", 0) < 800]
    if not ws:
        return None
    # WeChat and WeCom use a ~280pt-wide panel; prefer it over other small
    # windows (call popups, mini programs) that may share the process.
    if app_key in ("wechat", "wecom"):
        small = [w for w in ws if w.get("w", 0) <= 380]
        if small:
            return max(small, key=lambda w: w.get("w", 0) * w.get("h", 0))
    return max(ws, key=lambda w: w.get("w", 0) * w.get("h", 0))


def is_login_panel(app_key, data, win):
    """Detect the standalone login panel without false positives.

    Login words can legitimately appear inside a chat message (e.g. a service
    account posting "登录已过期").  Chat chrome is therefore decisive: a window
    that shows the chat list is a chat window even when such text is present.
    A real login panel has no chat chrome; the narrow WeChat/WeCom QR panel can
    even be blank in OCR and is recognised by its size.
    """
    w = win.get("w", 0)
    compact = re.sub(r'\s+', '', ocr_text(data))
    # Chat chrome is decisive.  A chat message can contain "重新登录" or
    # "登录已过期"; without this guard the main window was treated as a login
    # panel and the small WeChat login window was brought forward.
    if any(marker in compact for marker in CHAT_UI_MARKERS.get(app_key, ())):
        return False
    login_hits = LOGIN_TEXT_RE.findall(compact)
    if login_hits:
        return True
    # The ~280pt WeChat/WeCom QR panel can be completely blank in OCR; its
    # size and lack of chat chrome are distinctive enough.
    if app_key in ("wechat", "wecom") and w <= 380:
        return True
    if any(k in compact for k in ("登录", "登陆", "扫码", "二维码")):
        return True
    return False


def window_logged_in(app_key, data, win):
    """Decide whether an on-screen window is a usable chat window.

    A large window is trusted even when OCR is sparse; a narrow one must show
    the chat-list chrome, otherwise it is the login panel.
    """
    if is_login_panel(app_key, data, win):
        return False
    if win.get("w", 0) >= 500 and win.get("h", 0) >= 400:
        return True
    return any(marker in ocr_text(data) for marker in CHAT_UI_MARKERS.get(app_key, ()))


def login_button_point(data, win):
    """Return the screen point of an explicit login/enter button, if any."""
    scale = (data.get("width") or 0) / max(1, win.get("w", 0))
    if not scale or scale <= 0:
        scale = 2.0
    for line in data.get("lines", []):
        label = re.sub(r'[^\u4e00-\u9fffA-Za-z]', '', line.get("text", ""))
        if label in LOGIN_BUTTON_LABELS:
            x = win["x"] + (line["x"] + line["w"] / 2) / scale
            y = win["y"] + (line["y"] + line["h"] / 2) / scale
            return x, y
    return None


def click_login_button(data, win):
    """Click an explicit login/enter button, at most once per probe."""
    point = login_button_point(data, win)
    if point is None:
        return False
    uia.click(point[0], point[1], 1)
    return True


def _safe_login_click(app_key, data, win):
    """Click a login button only while its window is the frontmost one.

    `uia.click` posts a real click at screen coordinates, so if another app has
    covered the login window the click would land on that app instead.
    """
    app = APPS[app_key]
    if uia.frontmost() != app["owner"]:
        return False
    if not click_login_button(data, win):
        return False
    return True


def _background_login_click(data, win, app_key=""):
    """Click a login button inside the target window without activating it.

    Unattended runs must keep every chat window in the background, so the
    click is delivered straight to the target process/window through the same
    bgclick transport that is used for reading chats.
    """
    if not _background_ready(win):
        return False
    point = login_button_point(data, win)
    if point is None:
        return False
    pid, wid, frame = win["pid"], win["id"], _frame(win)
    if app_key:
        _show_for_input(app_key)
    start_bg_session(pid, wid, frame)
    try:
        return uia.bg_click(pid, wid, point[0], point[1], frame)
    finally:
        stop_bg_session()
        if app_key:
            _hide_after_input(app_key)


def _try_login_click(app_key, data, win, manual):
    """Choose the click transport.

    Background while unattended (window stays behind everything); foreground
    while the login window has been raised for the user to operate.
    """
    if UNATTENDED and not manual:
        return _background_login_click(data, win, app_key)
    return _safe_login_click(app_key, data, win)


def probe_window(w, path):
    if not uia.capture(w["id"], str(path)):
        return None
    data = uia.ocr(str(path))
    try:
        path.unlink()
    except OSError:
        pass
    return data


def wait_for_login(app_key, timeout, outdir):
    """Wait for login, trying a click-to-login before asking the user.

    Background runs must never raise a chat window: a clickable login button is
    pressed through the background transport first.  Only when no click can
    finish the login (scan-code panel, phone confirmation, …) is the
    ``login-manual`` state reported — the UI then raises the login window so the
    user can act.  As soon as login completes the UI hides the app again and
    extraction continues in the background.  If the user does nothing, the same
    timeout as before applies and the next app is processed.

    Returns ``(window, "ok")`` once a usable chat window appears, otherwise
    ``(None, "login-timeout")`` or ``(None, "window-missing")``.
    """
    app = APPS[app_key]
    owner = app["owner"]
    global LOGIN_MANUAL_USED
    LOGIN_MANUAL_USED = False
    deadline = time.time() + timeout
    clicked = 0
    manual = False
    panel_since = None
    if UNATTENDED:
        # Never touch the foreground. If neither a chat window nor a login
        # panel exists, there is nothing to inspect and launching the app
        # could raise its own window.
        if not background_window(app_key) and not find_login_window(app_key, owner, onscreen_only=False):
            return None, "window-missing"
    else:
        uia.focus(app["bundle"])
        time.sleep(1.2)
    set_progress("login", app_key, app["name"], "", remaining=timeout)
    # The app may still be launching. Only report a login timeout after a
    # window actually appeared; otherwise this is a missing-window failure.
    appear_deadline = time.time() + 15
    reopened = False
    saw_window = False
    saw_login_panel = False
    while time.time() < deadline:
        now = time.time()
        if UNATTENDED:
            # 登录面板也不留在屏幕上：需要用户手动扫码时才由 UI 抬到前台。
            if not manual:
                _keep_hidden(app_key)
            main = background_window(app_key)
            panel = find_login_window(app_key, owner, onscreen_only=False)
        else:
            main = exact_window(owner)
            panel = find_login_window(app_key, owner)
        saw_window = saw_window or bool(main or panel)
        if not UNATTENDED and not saw_window and not reopened and now > appear_deadline - 10:
            try:
                subprocess.run(["open", "-b", uia.BIDS.get(app["bundle"], app["bundle"])],
                               capture_output=True, timeout=15)
            except Exception:
                pass
            reopened = True
        if main:
            data = probe_window(main, outdir / app_key / "login_probe.png")
            # An empty OCR result can just mean the window is still rendering;
            # keep polling instead of declaring success or failure.
            if data and data.get("lines") and window_logged_in(app_key, data, main):
                return main, "ok"
            # 会话过期时提示按钮画在聊天主窗口里：也按登录处理并点一次。
            if data and is_login_panel(app_key, data, main):
                saw_login_panel = True
                if clicked < 2 and _try_login_click(app_key, data, main, manual):
                    clicked += 1
                    time.sleep(2.0 if UNATTENDED and not manual else 1.8)
        if panel and clicked < 2:
            data = probe_window(panel, outdir / app_key / "login_panel.png")
            if data and is_login_panel(app_key, data, panel):
                saw_login_panel = True
                if _try_login_click(app_key, data, panel, manual):
                    clicked += 1
                    time.sleep(2.0 if UNATTENDED and not manual else 1.8)
        if saw_login_panel:
            if panel_since is None:
                panel_since = now
            # 无人值守：后景点不到登录键（扫码面板），或点了两次都没登上，
            # 才请 UI 把登录窗口提到前台交给用户。
            if (not manual and UNATTENDED
                    and (clicked >= 2 or now - panel_since >= MANUAL_LOGIN_GRACE)):
                manual = True
                LOGIN_MANUAL_USED = True
                clicked = 0
                # Give the panel back its on-screen position before the UI
                # raises it; background attempts have had their chance.
                _restore_windows(app_key, show_after=True)
                set_progress("login-manual", app_key, app["name"], "",
                             remaining=max(0, int(deadline - now)))
        if not saw_window and now > appear_deadline:
            return None, "window-missing"
        remaining = max(0, int(deadline - time.time()))
        set_progress("login-manual" if manual else "login", app_key, app["name"], "",
                     remaining=remaining)
        time.sleep(1.8)
    return None, ("login-timeout" if saw_login_panel else "window-missing")


def row_is_recent(text, now):
    text = text.strip()
    m = TIME_RE.search(text)
    if m:
        day, h, mi = m.groups()
        h, mi = int(h), int(mi)
        if h > 23 or mi > 59:
            return None
        offset = {"今天": 0, "昨天": 1, "前天": 2}.get(day or "今天", 0)
        dt = (now - datetime.timedelta(days=offset)).replace(hour=h, minute=mi, second=0, microsecond=0)
        if not day and dt > now + datetime.timedelta(minutes=5):
            dt -= datetime.timedelta(days=1)
        return dt
    m = DATE_RE.search(text)
    if m:
        mo, da = map(int, m.groups())
        try:
            dt = now.replace(month=mo, day=da, hour=0, minute=0, second=0, microsecond=0)
            if dt > now: dt = dt.replace(year=now.year - 1)
            return dt
        except Exception:
            return None
    return None


def chat_rows(data, win, now, cutoff):
    W = data.get("width", 0)
    lines = data.get("lines", [])
    left_max = W * 0.36
    rows = []
    seen_y = []
    for l in lines:
        if l["x"] > left_max or l["x"] < W * 0.02:
            continue
        dt = row_is_recent(l["text"], now)
        if dt is None or dt < cutoff:
            continue
        y = l["y"] + l["h"] / 2
        if any(abs(y - old) < 24 for old in seen_y):
            continue
        seen_y.append(y)
        # title line above the list-row timestamp; fall back to timestamp line
        candidates = []
        for other in lines:
            if other is l: continue
            if other["x"] > left_max or other["x"] >= l["x"]: continue
            # 左侧导航栏（消息 / 邮件 / 会议 …）也在 left_max 之内，不能拿它
            # 当会话名；三款聊天软件的会话标题都从窗口宽度的 12% 之后开始。
            if other["x"] < W * 0.12: continue
            if other["h"] < 18: continue
            if not (l["y"] - 80 <= other["y"] <= l["y"] + 8): continue
            if row_is_recent(other["text"], now) is not None: continue
            if re.search(r'搜索|通讯录|收藏|文件传输|公众号|服务号', other["text"]): continue
            candidates.append(other)
        # 微信 / 企业微信的会话行里，时间上方依次是「群名」和「最后一条消息」
        # 两行；取最上面那行才是群名（企业微信旧逻辑取到的是消息预览）。
        # QQ 的群名同样在最上面。候选都被限制在时间上方 80px 内，不会越过上一行。
        title_line = min(candidates, key=lambda o: o["y"]) if candidates else l
        name = title_line["text"]
        click_x = title_line["x"] + title_line["w"] / 2
        rows.append({"y": y, "x": click_x, "time": dt, "name": name})
    rows.sort(key=lambda r: r["y"])
    return rows


_TITLE_CHROME = {
    '搜索', '群公告', '编辑个性签名', '通讯录', '消息', '联系人', '空间', '频道',
    '文件传输助手', '收藏', '朋友圈', '公众号', '公告', '+', '十', 'Q',
}


def chat_title(data, app_key=""):
    """Name of the opened conversation, taken from the window's header band.

    The chat list truncates long group names (“示例课程 周…” / “示例学院2026级年.”)
    so a skip keyword often only matches the full title shown after opening the
    conversation.  Header lines live in the top strip; the list rows and the
    timestamp column below it must not be mistaken for the title.
    """
    W, H = data.get("width", 0), data.get("height", 0)
    if not W or not H:
        return None
    # 企业微信聊天气泡上有半透明水印（「姓名@组织 + 日期」），字号比标题还大。
    # 水印在标题栏下方，所以收窄它的顶栏范围，避免把水印当成会话名。
    header_limit = H * (0.075 if app_key == "wecom" else 0.12)
    header = []
    for line in data.get("lines", []):
        text = (line.get("text") or "").strip()
        if not text or line.get("h", 0) < 10:
            continue
        if line.get("y", 0) > header_limit:
            continue
        x = line.get("x", 0)
        if x < W * 0.20 or x > W * 0.88:
            continue
        if text in _TITLE_CHROME or re.fullmatch(r'\d{1,2}[:：]\d{2}', text):
            continue
        header.append(line)
    if not header:
        return None
    # The title is the tallest header run; icons and unread badges sort after.
    header.sort(key=lambda line: (-line.get("h", 0), line.get("y", 0), line.get("x", 0)))
    title = header[0]["text"].strip()
    # QQ shows the member count after the name: “示例社团 (100)”.
    title = re.sub(r'\s*[（(]\s*\d+\s*[）)]\s*$', '', title).strip()
    return title or None


def visible_title(data, win=None):
    return chat_title(data)


def _frame(win):
    return (win["x"], win["y"], win["w"], win["h"])


def _user_is_using(app_key):
    """用户此刻是不是正在用这个聊天 App（前台且刚刚有操作）。"""
    return (uia.frontmost() == APPS[app_key]["owner"] and uia.idle_seconds() < 2.0)


def _keep_hidden(app_key):
    """Unattended: put a chat app back out of sight before the next capture.

    Hiding a window that was already open is required too: 无人值守 means the
    selected chat apps are not left on screen for the whole run, not only the
    ones that happened to be closed.  An App the user is actively using is left
    alone.  A parked app is already invisible but must stay visible to the
    WindowServer for screenshots, so it is never hidden here.
    """
    if not UNATTENDED or app_key in PARKED_WINDOWS:
        return False
    try:
        if uia.app_state(app_key) == "hidden":
            return False
        if _user_is_using(app_key):
            return False
        if uia.hide_app(app_key):
            return True
        # App 可能正在做自己的窗口动画，稍等再收一次。
        time.sleep(0.25)
        if uia.app_state(app_key) == "hidden":
            return False
        return uia.hide_app(app_key)
    except Exception:
        return False


def _park_state_path(app_key):
    return STATE_DIR / f".parked_{app_key}.json"


def _park_windows(app_key):
    """Move the app's windows just off the top of the screen, then unhide.

    The window remains a normal composited window (screenshots and background
    clicks work) but every pixel is hidden behind the menu bar.  Moving while
    hidden and only then unhiding avoids a flash at the old position.
    """
    if not UNATTENDED or app_key in PARKED_WINDOWS:
        return
    if app_key == "wecom" and _wecom_ax_mode():
        # 企业微信拒绝离开屏幕：把窗口移到屏幕外会被它自己拉回左上角，
        # 随后 unhide 反而让窗口一直留在用户眼前。它支持隐藏时被 AX
        # 控制（选中会话、拨滚动条）和 ScreenCaptureKit 截图，所以这里
        # 只隐藏、不 park、也不 show。需要手动登录时仍由 wait_for_login
        # 的 _restore_windows(show_after=True) 临时放出来。
        state_path = _park_state_path(app_key)
        if state_path.exists():
            try:
                uia.restore_app(app_key, state_path.read_text(encoding="utf-8"))
            except Exception:
                pass
            try:
                state_path.unlink()
            except OSError:
                pass
        try:
            if uia.app_state(app_key) != "hidden":
                uia.hide_app(app_key)
        except Exception:
            pass
        return
    # Hide first: the move must never be visible, and the app must stay
    # completely hidden except for the brief offscreen clicks/scrolling.
    try:
        if uia.app_state(app_key) == "visible":
            uia.hide_app(app_key)
            time.sleep(0.1)
    except Exception:
        pass
    state_path = _park_state_path(app_key)
    # A previous run may have been force-killed while this app was parked;
    # put the window back before parking it again so positions never drift.
    if state_path.exists():
        try:
            uia.restore_app(app_key, state_path.read_text(encoding="utf-8"))
        except Exception:
            pass
        try:
            state_path.unlink()
        except OSError:
            pass
    state = uia.park_app(app_key)
    if not state:
        return
    PARKED_WINDOWS[app_key] = state
    try:
        state_path.parent.mkdir(parents=True, exist_ok=True)
        state_path.write_text(state, encoding="utf-8")
    except OSError:
        pass
    # Move first, then unhide: the window appears at the parked position
    # (1px behind the primary menu bar), never at its old location.
    try:
        if uia.app_state(app_key) != "visible":
            uia.show_app(app_key)
        time.sleep(0.35)
    except Exception:
        pass


def _show_for_input(app_key):
    """Unhide a parked app just long enough to receive a click/scroll."""
    if not UNATTENDED or app_key not in PARKED_WINDOWS:
        return
    try:
        if uia.app_state(app_key) != "visible":
            uia.show_app(app_key)
            time.sleep(0.6)
    except Exception:
        pass


def _hide_after_input(app_key):
    """No-op while a parked app is active.

    The window stays visible to WindowServer at the parked (offscreen)
    position for the whole app extraction.  Hiding/unhiding between chats
    made subsequent injected clicks unreliable; the window is invisible to
    the user anyway.
    """
    return


def _same_window(left, right):
    return (left.get("title") == right.get("title")
            and abs(left.get("w", 0) - right.get("w", 0)) < 2
            and abs(left.get("h", 0) - right.get("h", 0)) < 2)


def _park_new_windows(app_key):
    """Park windows the app created after the initial parking.

    QQ can pop a separate window while a chat loads; without this it would
    appear on screen even though the main window is parked.
    """
    if not UNATTENDED or app_key not in PARKED_WINDOWS:
        return
    state = uia.park_app(app_key)
    if not state:
        return
    try:
        old = json.loads(PARKED_WINDOWS[app_key])
        new = json.loads(state)
    except Exception:
        return
    merged = list(old)
    for entry in new:
        if any(_same_window(entry, existing) for existing in merged):
            continue
        merged.append(entry)
    PARKED_WINDOWS[app_key] = json.dumps(merged, ensure_ascii=False)
    try:
        _park_state_path(app_key).write_text(PARKED_WINDOWS[app_key], encoding="utf-8")
    except OSError:
        pass


def _restore_windows(app_key, show_after=False):
    """Move parked windows back to their original positions while hidden."""
    state = PARKED_WINDOWS.pop(app_key, None)
    state_path = _park_state_path(app_key)
    try:
        if uia.app_state(app_key) == "visible":
            uia.hide_app(app_key)
            time.sleep(0.1)
    except Exception:
        pass
    if not state:
        try:
            if state_path.exists():
                uia.restore_app(app_key, state_path.read_text(encoding="utf-8"))
                state_path.unlink()
        except Exception:
            pass
    else:
        try:
            uia.restore_app(app_key, state)
            time.sleep(0.2)
        except Exception:
            pass
        try:
            state_path.unlink()
        except OSError:
            pass
    if show_after:
        try:
            uia.show_app(app_key)
            time.sleep(0.2)
        except Exception:
            pass


def _background_ready(win):
    return UNATTENDED and uia.bg_available() and bool(win.get("pid"))


def _wecom_ax_mode(app_key="wecom"):
    """企业微信在无人值守下走辅助功能通道（隐藏状态也能选中会话、滚动）。

    企业微信的窗口会被 App 自己夹回屏幕内（AX 设到屏幕外也无效），所以
    不能像微信 / QQ 那样「停放」；它只适合全程保持隐藏，截图用
    ScreenCaptureKit，点击 / 滚动用 AX。
    """
    return UNATTENDED and app_key == "wecom" and uia.wecomax_available()

def _scroll_stalled(frames, cutoff):
    """True when a hidden scroll produced no movement but more is needed."""
    if not frames:
        return False
    first = frames[0]
    if not first.get("min_time"):
        return False
    try:
        cutoff_iso = cutoff.isoformat() if hasattr(cutoff, "isoformat") else str(cutoff)
    except Exception:
        cutoff_iso = str(cutoff)
    if first["min_time"] < cutoff_iso:
        return False  # already reached the cutoff, no scrolling needed
    return len(frames) == 1 or all(f.get("hash") == first.get("hash") for f in frames[1:])


def _with_visible(app_key, action):
    """Run one click/scroll with the window un-hidden but not activated.

    Hidden windows receive no injected mouse events, so during a hidden
    extraction each interaction briefly un-hides the app (never activates it,
    so it stays behind the frontmost app), performs exactly that click/scroll,
    then hides it again.  Screenshots and OCR between interactions are taken
    while the app is hidden.
    """
    if not UNATTENDED:
        return action()
    if app_key in PARKED_WINDOWS:
        _show_for_input(app_key)
        try:
            return action()
        finally:
            _hide_after_input(app_key)
    was_hidden = uia.app_state(app_key) == "hidden"
    if was_hidden:
        uia.show_app(app_key)
        time.sleep(0.25)
    try:
        return action()
    finally:
        if was_hidden:
            try:
                uia.hide_app(app_key)
            except Exception:
                pass


def _row_name_core(name):
    """List-row label without the time OCR appends after it."""
    s = (name or "").strip()
    return re.sub(
        r'(?:昨天|今天|前天|星期[一二三四五六日天]|周[一二三四五六日天]|\d{1,2}[-/]\d{1,2})?'
        r'\s*\d{1,2}[:：]\d{2}\s*$', '', s)


def _title_matches_row(title, name):
    """Is the opened chat header plausibly the row we just clicked?

    A click delivered to a hidden window can silently do nothing, leaving the
    previous conversation on screen.  Only a title that clearly belongs to the
    row lets the caller trust it — and only then may a skip keyword be used.
    """
    full = _compact(title)
    row = _compact(_row_name_core(name))
    if not full or not row:
        return True
    if row in full or full in row:
        return True
    if len(row) >= 2 and full.startswith(row[:max(2, len(row) - 1)]):
        return True
    grams = [row[i:i + 2] for i in range(0, max(1, len(row) - 1))]
    hits = sum(1 for gram in grams if gram in full)
    return hits >= max(1, (len(grams) + 1) // 2)


def _same_row_name(left, right):
    a = _compact(_row_name_core(left))
    b = _compact(_row_name_core(right))
    return bool(a and b) and (a == b or a in b or b in a)


def _locate_row_click(win, wid, row_name, shot_path):
    """Re-read the list and return the current screen point of one row.

    Opening a conversation can scroll the chat list (QQ keeps the selected
    chat visible), so the y captured for page 1 is stale by the time the next
    row is clicked.  Re-locating immediately before the click prevents opening
    the previous chat again.
    """
    try:
        if not uia.capture(wid, str(shot_path)):
            return None
        data = uia.ocr(str(shot_path))
        if data.get("width"):
            win["scale"] = data["width"] / win["w"]
        now = datetime.datetime.now()
        for candidate in chat_rows(data, win, now, now - datetime.timedelta(hours=48)):
            if _same_row_name(candidate["name"], row_name):
                return (win["x"] + candidate["x"] / win["scale"],
                        win["y"] + candidate["y"] / win["scale"])
    except Exception:
        return None
    return None


def save_chat(app_key, index, row, wid, win, outdir, cutoff, max_scrolls):
    _park_new_windows(app_key)
    if _background_ready(win):
        pid = win["pid"]
        frame = _frame(win)
        start_bg_session(pid, wid, frame)
        try:
            return _save_chat_active(app_key, index, row, wid, win, outdir, cutoff, max_scrolls, background=True)
        finally:
            stop_bg_session()
    allowed, previous = begin_focus(app_key)
    if not allowed:
        reason = "无人值守需要后台点击组件，已跳过" if UNATTENDED else "用户正在使用电脑，已跳过"
        return {"name": row.get("name", ""), "time": row["time"].isoformat(), "error": reason}
    try:
        return _save_chat_active(app_key, index, row, wid, win, outdir, cutoff, max_scrolls)
    finally:
        end_focus(previous)


def _archive_chat_images(chat_dir):
    """Keep the screenshots that show this conversation, including image messages.

    Each scroll frame is a full screenshot of the chat pane: photos, posters,
    forwarded screenshots and file previews are all still in the picture.
    Text extraction alone loses them, so the frames are now part of the chat
    record (``images/screenshot_01.png`` …).  Identical consecutive frames are
    stored once.  Returns the relative paths (also written to meta.json).
    """
    images_dir = chat_dir / "images"
    if images_dir.exists():
        shutil.rmtree(images_dir, ignore_errors=True)
    images_dir.mkdir(parents=True, exist_ok=True)
    sources = [chat_dir / "shot.png"]
    scroll_dir = chat_dir / "scroll"
    if scroll_dir.exists():
        sources += sorted(scroll_dir.glob("f*.png"))
    names = []
    seen = set()
    for source in sources:
        try:
            if not source.exists():
                continue
            digest = hashlib.sha256(source.read_bytes()).hexdigest()
        except OSError:
            continue
        if digest in seen:
            continue
        seen.add(digest)
        dest = images_dir / f"screenshot_{len(names) + 1:02d}.png"
        try:
            shutil.copy2(source, dest)
        except OSError:
            continue
        names.append(str(dest.relative_to(chat_dir)))
    if not names:
        shutil.rmtree(images_dir, ignore_errors=True)
    return names


def _save_chat_active(app_key, index, row, wid, win, outdir, cutoff, max_scrolls, background=False):
    set_progress("chat", app_key, APPS[app_key]["name"], row.get("name", ""))
    chat_dir = outdir / app_key / f"chat_{index:02d}"
    chat_dir.mkdir(parents=True, exist_ok=True)
    # 一个会话最多“短暂可见”一次：部分 App（尤其是微信）在隐藏状态下收不到
    # 注入的点击/滚轮，需要把窗口放出来（不激活、不抢前台）才能切换会话；
    # 处理完立刻收回，读取和滚动都先尝试完全隐藏着做。
    revealed = False
    use_wecom_ax = background and _wecom_ax_mode(app_key)

    def reveal():
        nonlocal revealed
        if not background or revealed or use_wecom_ax:
            return
        if app_key in PARKED_WINDOWS:
            _show_for_input(app_key)
            revealed = True
            return
        if uia.app_state(app_key) == "hidden":
            uia.show_app(app_key)
            time.sleep(0.6)
            revealed = True

    try:
        # click the chat-list row on its left side
        click_x = win["x"] + row.get("x", win["w"] * 0.13) / win.get("scale", 2.0)
        click_y = win["y"] + row["y"] / (win.get("scale", 2.0))
        if use_wecom_ax:
            # 企业微信始终隐藏：用 AX 选中这一行，不显示窗口、不注入鼠标。
            located = _locate_row_click(win, wid, row["name"], chat_dir / "list.png")
            if located:
                click_x, click_y = located
            uia.wecomax_select(win["pid"], click_x, click_y)
        else:
            # Hidden windows receive no injected clicks; unhide only for the
            # click itself, with the window parked off the primary screen.
            _show_for_input(app_key)
            located = _locate_row_click(win, wid, row["name"], chat_dir / "list.png")
            if located:
                click_x, click_y = located
            if background:
                uia.bg_click(win["pid"], wid, click_x, click_y, _frame(win))
            else:
                uia.click(click_x, click_y, 1)
        # Give the chat time to render, while repeatedly parking any separate
        # window the click may have opened (so it cannot stay on screen).
        for _ in range(15):
            time.sleep(0.2)
            _park_new_windows(app_key)
        # Keep the (parked, offscreen) window visible for the screenshot:
        # ScreenCaptureKit can read hidden windows, but a just-switched QQ
        # chat has not rendered its new content until the window is visible.
        shot = chat_dir / "shot.png"
        if not uia.capture(wid, str(shot)):
            return {"name": row["name"], "time": row["time"].isoformat(), "error": "capture failed"}
        data = uia.ocr(str(shot))
        title = chat_title(data, app_key) or row["name"]
        pane = [l for l in data.get("lines", []) if l["x"] > data.get("width", 0) * 0.30]
        # 隐藏窗口的点击可能根本没生效，画面还停在上一个会话；只按“内容为空”
        # 判断会漏掉这种情况，所以再用完整标题和列表行名核对一次。
        if len("\n".join(l["text"] for l in pane).strip()) < 20 or not _title_matches_row(title, row["name"]):
            # 内容没变化或标题不是这一行：放出来重点一次；窗口留到本会话
            # 处理结束，避免滚动时反复闪。
            if use_wecom_ax:
                located = _locate_row_click(win, wid, row["name"], chat_dir / "list.png")
                if located:
                    click_x, click_y = located
                uia.wecomax_select(win["pid"], click_x, click_y)
            elif background:
                reveal()
                located = _locate_row_click(win, wid, row["name"], chat_dir / "list.png")
                if located:
                    click_x, click_y = located
                uia.bg_click(win["pid"], wid, click_x, click_y, _frame(win))
            else:
                uia.click(click_x, click_y, 1)
            for _ in range(15):
                time.sleep(0.2)
                _park_new_windows(app_key)
            uia.capture(wid, str(shot))
            data = uia.ocr(str(shot))
            title = chat_title(data, app_key) or row["name"]
            pane = [l for l in data.get("lines", []) if l["x"] > data.get("width", 0) * 0.30]
        title_confident = _title_matches_row(title, row["name"])
        # 会话列表里的群名会被截断（“示例学院2026级年.”），只有打开后的完整
        # 标题才能可靠地匹配“不读取的群聊关键词”。命中就立刻退出，不滚动。
        if title_confident and len("\n".join(l["text"] for l in pane).strip()) >= 20 and should_skip_chat(app_key, title):
            shutil.rmtree(chat_dir, ignore_errors=True)
            set_progress("app", app_key, APPS[app_key]["name"], "")
            return {"name": title, "list_name": row.get("name", ""),
                    "time": row["time"].isoformat(),
                    "skipped": "跳过关键词群聊",
                    "skip_reason": "完整群名命中不读取关键词"}
        (chat_dir / "frame_00.txt").write_text("\n".join(l["text"] for l in pane), encoding="utf-8")
        # Scroll the message pane upward until the 24h cutoff, using the existing
        # scroll_chat helper (it captures progressively older frames).
        try:
            import scroll_chat
            x = win["x"] + win["w"] * 0.70
            y = win["y"] + win["h"] * 0.60
            xmin = data.get("width", 0) * 0.30
            if use_wecom_ax:
                # 隐藏窗口收不到滚轮，但 AX 滚动条的 AXValue 可以直接拨动；
                # 每次只滚约一页，和 screencapture 的翻页节奏一致。
                ax_scroll = lambda: uia.wecomax_scroll(win["pid"], x, y, "up")
                scroll_chat.run(wid, str(chat_dir / "scroll"), cutoff.isoformat(),
                                x=x, y=y, dy=450, max_scrolls=max_scrolls,
                                xmin=xmin, scroll_fn=ax_scroll)
            elif background:
                _show_for_input(app_key)
                hidden_scroll = lambda: uia.bg_scroll(win["pid"], wid, x, y, _frame(win), -4, 1)
                frames = scroll_chat.run(wid, str(chat_dir / "scroll"), cutoff.isoformat(),
                                         x=x, y=y, dy=450, max_scrolls=max_scrolls,
                                         xmin=xmin, scroll_fn=hidden_scroll)
                if _scroll_stalled(frames, cutoff):
                    # 隐藏时滚轮没生效：这个会话放出来后再滚，处理完统一收回。
                    reveal()
                    scroll_chat.run(wid, str(chat_dir / "scroll"), cutoff.isoformat(),
                                    x=x, y=y, dy=450, max_scrolls=max_scrolls,
                                    xmin=xmin, scroll_fn=hidden_scroll)
            else:
                keep_going = (lambda: uia.idle_seconds() >= 1.0) if UNATTENDED else None
                scroll_chat.run(wid, str(chat_dir / "scroll"), cutoff.isoformat(), x=x, y=y, dy=450,
                                max_scrolls=max_scrolls, xmin=xmin, keep_going=keep_going)
        except Exception as e:
            (chat_dir / "scroll_error.txt").write_text(str(e), encoding="utf-8")
        texts = []
        for p in sorted(chat_dir.glob("frame_*.txt")):
            texts.append(p.read_text(encoding="utf-8"))
        for p in sorted(chat_dir.glob("scroll/f*.txt")):
            texts.append(p.read_text(encoding="utf-8"))
        transcript = "\n\n".join(texts)
        # 聊天记录同时保留截图：图片表情、海报、转发截图、文件预览里的
        # 内容不会再随着 shot.png / scroll 被删掉。AI 分析会再把截图交给
        # 视觉模型识别图片上的文字。
        image_names = _archive_chat_images(chat_dir)
        if image_names:
            transcript += "\n\n===== 聊天截图 =====\n" + "\n".join(image_names)
        (chat_dir / "transcript.txt").write_text(transcript, encoding="utf-8")
        meta = {
            "app": APPS[app_key]["name"],
            "chat": title,
            "list_name": row["name"],
            "last_activity": row["time"].isoformat(),
            "cutoff": cutoff.isoformat(),
            "transcript_chars": len(transcript),
            "source": "screen-ocr",
            "images": image_names,
        }
        (chat_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
        # 截图已经归档到 images/；原始滚动帧和 OCR 中间文件不用保留。
        shutil.rmtree(chat_dir / "scroll", ignore_errors=True)
        for p in chat_dir.glob("shot.png"): p.unlink(missing_ok=True)
        for p in chat_dir.glob("frame_*.txt"): p.unlink(missing_ok=True)
        return meta
    finally:
        if app_key in PARKED_WINDOWS:
            _hide_after_input(app_key)
            _park_new_windows(app_key)
        elif revealed and not _user_is_using(app_key):
            try:
                uia.hide_app(app_key)
            except Exception:
                pass


def _export_app(app_key, outdir, now, cutoff, max_chats, max_scrolls, dry, max_pages=8, login_timeout=None):
    login_timeout = login_timeout if login_timeout is not None else LOGIN_TIMEOUT
    app_name = APPS[app_key]["name"]
    use_wecom_ax = _wecom_ax_mode(app_key)
    set_progress("app", app_key, app_name, "")
    (outdir / app_key).mkdir(parents=True, exist_ok=True)
    resume_owner = uia.frontmost() if UNATTENDED else ""
    login_focused = False
    manual_login = False

    def restore_resume_owner():
        # 无人值守从不激活任何 App，因此也没有需要归还的焦点。
        if UNATTENDED and login_focused and resume_owner:
            uia.activate_owner(resume_owner)

    if UNATTENDED:
        w = background_window(app_key)
        if not w:
            # The user explicitly selected this app, so a closed app must be
            # opened too. Use LaunchServices' background open (`open -g`):
            # it starts the app without activating it or ordering its windows.
            set_progress("app", app_key, app_name, "")
            print(f"[{app_key}] launching in background", flush=True)
            uia.open_background(APPS[app_key]["bundle"])
            # ~20s, in fixed steps so tests that stub sleep stay instant.
            # 登录面板（微信/企业微信约 280pt 宽）比聊天主窗口小，等不到
            # 400pt 的主窗口时也要立刻进入登录流程，别让用户干等 20 秒。
            # 20s, in 0.2s steps so a login panel is parked as soon as it
            # appears instead of staying visible for half a second.
            for _ in range(100):
                time.sleep(0.2)
                w = background_window(app_key)
                if w:
                    break
                if find_login_window(app_key, APPS[app_key]["owner"], onscreen_only=False):
                    break
    else:
        w = focus_app(app_key)
    # 无人值守：把窗口移到屏幕顶端只留 1px（藏在菜单栏后），窗口仍是正常
    # 可见窗口，截图/后台点击都可靠，但用户看不到内容。先移动再 unhide，
    # 所以隐藏的 App 不会在旧位置闪一下。
    if UNATTENDED and not dry:
        _park_windows(app_key)
        fresh = background_window(app_key)
        if fresh:
            w = fresh
    elif UNATTENDED:
        _keep_hidden(app_key)
    shot = outdir / app_key / "window.png"
    data = None
    if w:
        w = dict(w)
        w["scale"] = 2.0
        # Give a freshly opened window a few seconds to render before deciding
        # that it is a login panel.
        for _ in range(5):
            if uia.capture(w["id"], str(shot)):
                data = uia.ocr(str(shot))
                if data.get("width"):
                    w["scale"] = data["width"] / w["w"]
                if data.get("lines"):
                    break
            time.sleep(1.5)
    readable = bool(data and data.get("lines"))
    if UNATTENDED and w and not readable and shot.exists():
        # 个别 App 隐藏时截不到画面：短暂取回可见状态读一次，读完立即收回；
        # 仍然读不到才按权限/未登录处理。
        uia.show_app(app_key)
        time.sleep(0.3)
        for _ in range(3):
            if uia.capture(w["id"], str(shot)):
                data = uia.ocr(str(shot))
                if data.get("width"):
                    w["scale"] = data["width"] / w["w"]
                if data.get("lines"):
                    break
            time.sleep(1.0)
        _hide_after_input(app_key)
        _keep_hidden(app_key)
        readable = bool(data and data.get("lines"))
    if w and not readable and w.get("w", 0) >= 700 and w.get("h", 0) >= 500:
        # A large chat window whose text cannot be read usually means the
        # screen-recording permission is missing, not that the user logged out.
        restore_resume_owner()
        return {"app": app_name,
                "error": f"无法读取{app_name}窗口，请检查“屏幕录制”权限"}
    # Not logged in: there is no chat window at all, or the window on screen is
    # the scan-code / expired-session panel instead of a chat list.
    if not w or not readable or not window_logged_in(app_key, data, w):
        set_progress("login", app_key, app_name, "", remaining=login_timeout)
        login_focused = not UNATTENDED
        w, reason = wait_for_login(app_key, login_timeout, outdir)
        if not w:
            if reason == "window-missing":
                set_progress("error", app_key, app_name, "window not found")
                print(f"[{app_key}] window not found", flush=True)
                restore_resume_owner()
                return {"app": app_name, "error": f"未找到{app_name}窗口"}
            set_progress("login-failed", app_key, app_name, "", remaining=0,
                         message=f"{app_name}未登录")
            print(f"[{app_key}] login not completed after {login_timeout}s", flush=True)
            restore_resume_owner()
            return {
                "app": app_name,
                "login_required": True,
                "login_timeout": login_timeout,
                "error": f"{app_name}未登录，已等待 {login_timeout} 秒仍未完成登录",
            }
        w = dict(w)
        w["scale"] = 2.0
        if not uia.capture(w["id"], str(shot)):
            restore_resume_owner()
            return {"app": app_name, "error": "capture failed"}
        data = uia.ocr(str(shot))
        if data.get("width"):
            w["scale"] = data["width"] / w["w"]
        # Leave the "login" state right away so the app can show that waiting
        # finished even if this app happens to have no recent chats.
        set_progress("app", app_key, app_name, "")
        manual_login = LOGIN_MANUAL_USED
        if UNATTENDED:
            # 手动登录时窗口被抬回前台；登录完成继续读取前重新停放到屏幕外。
            _park_windows(app_key)
            fresh = background_window(app_key)
            if fresh:
                w.update({key: fresh[key] for key in ("x", "y", "w", "h", "pid", "id")
                          if key in fresh})
    if app_key == "wecom":
        # The WeCom window can open on the WorkBuddy/workbench page. Click the
        # left-side 消息 entry so the chat list is visible before OCR.
        msg = [l for l in data.get("lines", []) if "消息" in l["text"] and l["x"] < data.get("width", 0) * 0.25 and l["y"] < data.get("height", 0) * 0.4]
        if msg:
            m = msg[0]
            click_x = w["x"] + (m["x"] + m["w"] / 2) / w["scale"]
            click_y = w["y"] + (m["y"] + m["h"] / 2) / w["scale"]
            if use_wecom_ax:
                # 企业微信保持隐藏；直接 AX 选中左侧「消息」这一行。
                uia.wecomax_select(w["pid"], click_x, click_y)
                time.sleep(2.0)
            elif _background_ready(w):
                start_bg_session(w["pid"], w["id"], _frame(w))
                try:
                    _with_visible(app_key, lambda: uia.bg_click(w["pid"], w["id"], click_x, click_y, _frame(w)))
                    time.sleep(2.0)
                finally:
                    stop_bg_session()
            else:
                allowed, previous = begin_focus(app_key)
                if allowed:
                    try:
                        uia.click(click_x, click_y, 1)
                        time.sleep(2.0)
                    finally:
                        end_focus(previous)
            uia.capture(w["id"], str(shot))
            data = uia.ocr(str(shot))
            (outdir / app_key / "window_ocr.json").write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    # Every app remembers its list scroll position. Reset to the newest
    # conversation before starting, otherwise a previously opened app can
    # begin halfway down the list and export zero "recent" chats.
    initial_rows = chat_rows(data, w, now, cutoff) if data else []
    if use_wecom_ax:
        # 企业微信的会话列表会记住上次的位置；用 AX 滚动条先回到最上面
        # （最新）。窗口全程隐藏，截图走 ScreenCaptureKit。
        uia.wecomax_scroll(w["pid"], w["x"] + w["w"] * 0.22,
                           w["y"] + w["h"] * 0.50, "top")
        time.sleep(0.6)
        if uia.capture(w["id"], str(shot)):
            data = uia.ocr(str(shot))
            initial_rows = chat_rows(data, w, now, cutoff) if data else []
    elif _background_ready(w) and not initial_rows:
        # 隐藏着把列表滚回最新。先向下滚一点，确认隐藏窗口真的能收到滚轮：
        # 如果“没变化”只是因为本来就在顶部，就不该把窗口放出来。只有确认
        # 滚轮无效、列表又明显不止一屏时，才短暂取消隐藏重滚一次。
        # 列表已经能看到 24h 内的会话时不做这次滚动：滚动惯性会让刚 OCR
        # 到的行位置整体偏移，随后点击就会点到隔壁会话。
        def scroll_list(direction, times):
            _show_for_input(app_key)
            start_bg_session(w["pid"], w["id"], _frame(w))
            try:
                for _ in range(times):
                    uia.bg_scroll(w["pid"], w["id"], w["x"] + w["w"] * 0.22,
                                  w["y"] + w["h"] * 0.50, _frame(w), direction, 1)
                    time.sleep(0.15)
            finally:
                stop_bg_session()
                _hide_after_input(app_key)

        before_reset = uia.digest(str(shot)) if shot.exists() else None
        scroll_list(-8, 3)
        time.sleep(0.4)
        down_moved = uia.capture(w["id"], str(shot)) and before_reset != uia.digest(str(shot))
        scroll_list(8, 10)
        time.sleep(0.4)
        if UNATTENDED and not down_moved and uia.app_state(app_key) == "hidden":
            visible_rows = chat_rows(data, w, now, cutoff) if data else []
            if len(visible_rows) > 5:
                uia.show_app(app_key)
                time.sleep(0.5)
                try:
                    scroll_list(8, 10)
                    time.sleep(0.5)
                finally:
                    if not _user_is_using(app_key):
                        try:
                            uia.hide_app(app_key)
                        except Exception:
                            pass
    else:
        allowed, previous = begin_focus(app_key)
        if allowed:
            try:
                for _ in range(6):
                    uia.scroll(w["x"] + w["w"] * 0.22, w["y"] + w["h"] * 0.50, 800, 1)
                    time.sleep(0.15)
            finally:
                end_focus(previous)
    time.sleep(1.2)
    if UNATTENDED:
        _keep_hidden(app_key)
        _park_new_windows(app_key)
    uia.capture(w["id"], str(shot))
    data = uia.ocr(str(shot))
    (outdir / app_key / "window_ocr.json").write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    results = []
    skipped_chats = []
    seen = set()
    rows_seen = 0
    direction = -600  # wheel down: toward older conversations in the list
    for page in range(max_pages):
        rows = chat_rows(data, w, now, cutoff)
        new_rows = []
        for row in rows:
            key = (row["name"], row["time"].isoformat())
            if key in seen: continue
            seen.add(key); new_rows.append(row)
        new_rows = new_rows[:max(0, max_chats - rows_seen)]
        filtered_rows = []
        for row in new_rows:
            if should_skip_chat(app_key, row["name"]):
                print(f"  skip filtered chat: {row['name']}", flush=True)
            else:
                filtered_rows.append(row)
        new_rows = filtered_rows
        print(f"[{app_key}] page {page + 1}: {len(new_rows)} new recent chat rows", flush=True)
        if not new_rows:
            break
        for row in new_rows:
            rows_seen += 1
            print(f"  {rows_seen:02d} {row['name']} {row['time']:%m-%d %H:%M}", flush=True)
            if dry: continue
            try:
                result = save_chat(app_key, rows_seen, row, w["id"], w, outdir, cutoff, max_scrolls)
                results.append(result)
                if result.get("skipped"):
                    skipped_chats.append(result.get("name", ""))
                    print(f"    skipped by full title: {result.get('name','')}", flush=True)
                set_progress("app", app_key, APPS[app_key]["name"], "")
            except Exception as e:
                results.append({"name": row["name"], "time": row["time"].isoformat(), "error": str(e)})
                set_progress("error", app_key, APPS[app_key]["name"], str(e)[:80])
                print("    error", e, flush=True)
        oldest = min(r["time"] for r in rows)
        if oldest < cutoff or rows_seen >= max_chats:
            break
        # Scroll the chat list toward older conversations and OCR the next page.
        prev_digest = uia.digest(str(shot))
        if use_wecom_ax:
            # 向下翻一页（越往下越旧），仍然隐藏着。
            uia.wecomax_scroll(w["pid"], w["x"] + w["w"] * 0.22,
                               w["y"] + w["h"] * 0.50, "down")
        elif _background_ready(w):
            _show_for_input(app_key)
            start_bg_session(w["pid"], w["id"], _frame(w))
            try:
                uia.bg_scroll(w["pid"], w["id"], w["x"] + w["w"] * 0.22,
                              w["y"] + w["h"] * 0.50, _frame(w), -6, 1)
            finally:
                stop_bg_session()
                _hide_after_input(app_key)
        else:
            allowed, previous = begin_focus(app_key)
            if not allowed:
                break
            try:
                uia.scroll(w["x"] + w["w"] * 0.22, w["y"] + w["h"] * 0.50, direction, 1)
            finally:
                end_focus(previous)
        time.sleep(0.9)
        if UNATTENDED:
            _keep_hidden(app_key)
            _park_new_windows(app_key)
        if not uia.capture(w["id"], str(shot)): break
        if _background_ready(w) and not use_wecom_ax and uia.digest(str(shot)) == prev_digest:
            # 隐藏状态下的翻页没生效：短暂取消隐藏（不激活）重滚一次。
            start_bg_session(w["pid"], w["id"], _frame(w))
            try:
                _with_visible(app_key, lambda: uia.bg_scroll(
                    w["pid"], w["id"], w["x"] + w["w"] * 0.22,
                    w["y"] + w["h"] * 0.50, _frame(w), -6, 1))
            finally:
                stop_bg_session()
            time.sleep(0.9)
            if not uia.capture(w["id"], str(shot)): break
        data = uia.ocr(str(shot))
    for p in (outdir / app_key).glob("window*"):
        if p.is_file(): p.unlink(missing_ok=True)
    restore_resume_owner()
    if UNATTENDED and manual_login:
        # 手动登录用于读取时窗口被临时放回后台可见，读完重新字面隐藏。
        try:
            uia.hide_app(app_key)
        except Exception:
            pass
    return {"app": APPS[app_key]["name"], "rows": rows_seen, "chats": results,
            "skipped_chats": skipped_chats}


def export_app(app_key, outdir, now, cutoff, max_chats, max_scrolls, dry, max_pages=8, login_timeout=None):
    """Export one app while never leaving its window on screen.

    Unattended rule for every selected app:
      * 没开启   -> 后台启动，找到窗口后立即收进后台，提取完保持隐藏
      * 已隐藏   -> 全程保持隐藏；只有某个会话点不开 / 列表滚不动时，才为该
                   动作短暂取消隐藏（不激活），处理完立刻收回
      * 已打开   -> 提取期间也收进后台，提取结束再恢复用户原来的可见状态
      * 任何情况下都不抢用户当前 App 的焦点；用户正在用的聊天 App 不动它
    """
    if not UNATTENDED or dry:
        return _export_app(app_key, outdir, now, cutoff, max_chats, max_scrolls,
                           dry, max_pages, login_timeout)
    original = uia.app_state(app_key)
    try:
        return _export_app(app_key, outdir, now, cutoff, max_chats, max_scrolls,
                           dry, max_pages, login_timeout)
    finally:
        # 先把停放中的窗口移回原位，再按用户原来的可见状态收尾。
        _restore_windows(app_key)
        if original == "visible":
            if not _user_is_using(app_key):
                try:
                    uia.show_app(app_key)
                except Exception:
                    pass
        elif original in ("not-running", "hidden"):
            # 收尾再确认一次：运行中如果被聊天 App 自己放出来，这里重新收回；
            # 用户自己切过去用这个 App 时不动它。
            _keep_hidden(app_key)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--apps", default="wechat,qq,wecom")
    ap.add_argument("--out", default="")
    ap.add_argument("--max-chats", type=int, default=60)
    ap.add_argument("--max-scrolls", type=int, default=40)
    ap.add_argument("--max-pages", type=int, default=12)
    ap.add_argument("--skip-keywords", default="")
    ap.add_argument("--login-timeout", type=int, default=LOGIN_TIMEOUT)
    ap.add_argument("--progress", default="")
    ap.add_argument("--unattended", action="store_true")
    ap.add_argument("--dry", action="store_true")
    ap.add_argument("--ai-analysis", action="store_true",
                    help="把全部聊天记录交给 AI 提取日程，关闭内置的本地群聊判断")
    args = ap.parse_args()
    global SKIP_KEYWORDS, PROGRESS_PATH, UNATTENDED, AI_ANALYSIS
    SKIP_KEYWORDS = [x.strip() for x in args.skip_keywords.split(",") if x.strip()]
    UNATTENDED = args.unattended
    AI_ANALYSIS = args.ai_analysis
    now = datetime.datetime.now()
    cutoff = now - datetime.timedelta(hours=24)
    stamp = now.strftime("%Y-%m-%d_%H%M%S")
    outdir = Path(args.out) if args.out else (ROOT.parent / "chatlogs" / stamp)
    outdir.mkdir(parents=True, exist_ok=True)
    PROGRESS_PATH = Path(args.progress) if args.progress else (outdir / ".progress.json")
    set_progress("starting")
    report = {
        "run_start": now.isoformat(),
        "cutoff": cutoff.isoformat(),
        "login_timeout": args.login_timeout,
        "login_failures": [],
        "login_failure_keys": [],
        "unattended": args.unattended,
        "apps": {},
    }
    state_path = outdir / ".window_state.json"
    state = None
    global RESTORE_STATE_PATH, RESTORE_OWNER
    _install_stop_handlers()
    if not args.dry:
        state = save_window_state(state_path)
        RESTORE_STATE_PATH = state_path
        RESTORE_OWNER = state.get("frontmost", "")
        report["window_state_before"] = {
            "frontmost": state.get("frontmost", ""),
            "windows": len(state.get("windows", [])),
        }
    try:
        for key in [a.strip() for a in args.apps.split(",") if a.strip()]:
            if key not in APPS:
                continue
            # Always attempt every selected app in the user's card order. A
            # failure in one app (window missing, OCR error, etc.) must not
            # prevent the remaining apps from being extracted.
            set_progress("app", key, APPS[key]["name"], "")
            try:
                result = export_app(key, outdir, now, cutoff, args.max_chats, args.max_scrolls,
                                    args.dry, args.max_pages, args.login_timeout)
                report["apps"][key] = result
                if result.get("login_required"):
                    report["login_failures"].append(result.get("app") or APPS[key]["name"])
                    report["login_failure_keys"].append(key)
            except Exception as exc:
                print(f"[{key}] app extraction failed: {exc}", flush=True)
                set_progress("error", key, APPS[key]["name"], str(exc)[:120])
                report["apps"][key] = {"app": APPS[key]["name"], "error": str(exc)}
    finally:
        if not args.dry:
            # 无人值守模式不恢复/移动窗口：提取和整理都在后台完成，
            # 用户把窗口放在哪里就保持在哪里。
            if not UNATTENDED:
                restore_window_state(state_path)
            state_path.unlink(missing_ok=True)
        RESTORE_STATE_PATH = None
        RESTORE_OWNER = ""
    report["focus_switches"] = FOCUS_SWITCHES
    (outdir / "export_report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    set_progress("finished")
    print(json.dumps({"outdir": str(outdir), "report": report}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
