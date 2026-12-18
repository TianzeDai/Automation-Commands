#!/usr/bin/env python3
import json, os, shlex, subprocess, tempfile, time, hashlib

ROOT = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(ROOT, 'bin')
BIDS = {'wechat':'com.tencent.xinWeChat','qq':'com.tencent.qq','wecom':'com.tencent.WeWorkMac'}

def sh(cmd, timeout=60):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr

def winlist():
    rc, so, se = sh(f'"{BIN}/winlist"')
    if rc != 0 or not so.strip(): return {'windows': [], 'frontmost': '', 'cursor': {}}
    return json.loads(so)

def windows(owner):
    return [w for w in winlist().get('windows', []) if w.get('onscreen') and owner.lower() in (w.get('owner') or '').lower()]

def mainwin(owner, min_w=400):
    ws = [w for w in windows(owner) if w.get('w',0) >= min_w and w.get('h',0) >= 300]
    if not ws: return None
    return max(ws, key=lambda w: w.get('w',0)*w.get('h',0))

def focus(app):
    bid = BIDS.get(app, app)
    rc, so, se = sh(f'"{BIN}/activate" "{bid}"')
    if rc != 0:
        sh(f'open -b "{bid}"')
    time.sleep(1.2)
    return so.strip()

def frontmost():
    """Name of the current frontmost application, without changing focus."""
    return winlist().get('frontmost', '')

def open_background(app):
    """Launch an app without activating it or bringing its windows forward."""
    bid = BIDS.get(app, app)
    sh(f'open -g -b "{bid}"', timeout=20)

def activate_owner(owner):
    """Bring a previously frontmost app back. Uses its display name, which is
    what winlist reports (e.g. 微信 / Safari / 自动化指令)."""
    if not owner:
        return
    sh(f'open -a "{owner}"', timeout=20)

def app_state(app):
    """Chat app visibility: 'not-running' / 'hidden' / 'visible'.

    Unattended extraction must respect each app's original state: an app the user
    did not have open is started in the background and tucked away again, while an
    app that was already visible is never hidden.
    """
    bid = BIDS.get(app, app)
    helper = os.path.join(BIN, 'apphide')
    if not os.path.exists(helper):
        return 'visible'
    rc, so, se = sh(f'"{helper}" "{bid}" state', timeout=20)
    for token in (so or '').split():
        if token.startswith('state='):
            return token.split('=', 1)[1]
    return 'visible'


def show_app(app):
    """Make an app visible again without asking it to take the foreground."""
    bid = BIDS.get(app, app)
    sh(f'"{BIN}/apphide" "{bid}" show', timeout=20)


def hide_app(app):
    """Tuck an app into the background. Some apps (WeChat) ignore this; the
    return value tells the caller whether it actually took effect."""
    bid = BIDS.get(app, app)
    rc, so, se = sh(f'"{BIN}/apphide" "{bid}" hide', timeout=20)
    return rc == 0


def park_app(app):
    """Move every window of the app to the screen's top edge (1px visible).

    The window stays a normal composited window, so ``screencapture -l`` and
    background clicks keep working, but the user sees nothing.  Returns the
    JSON state that ``restore_app`` needs, or ``""`` on failure.
    """
    bid = BIDS.get(app, app)
    rc, so, se = sh(f'"{BIN}/winmove" "{bid}" park', timeout=20)
    if rc != 0 or not so.strip():
        return ""
    return so.strip()


def restore_app(app, state):
    if not state:
        return False
    bid = BIDS.get(app, app)
    path = None
    try:
        fd, path = tempfile.mkstemp(prefix='automation-winmove-', suffix='.json')
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            f.write(state)
        rc, so, se = sh(f'"{BIN}/winmove" "{bid}" restore "{path}"', timeout=20)
        return rc == 0
    except Exception:
        return False
    finally:
        if path:
            try:
                os.unlink(path)
            except OSError:
                pass


def bg_available():
    return os.path.exists(os.path.join(BIN, 'bgclick'))


def wecomax_available():
    """企业微信的辅助功能通道（选中会话 / 拨动滚动条）是否可用。

    企业微信会把自己窗口夹回屏幕内，没法像微信/QQ 那样「停放」到屏幕外；
    它只能在隐藏状态下靠 AX 驱动（截图仍然走 ScreenCaptureKit）。
    """
    return os.path.exists(os.path.join(BIN, 'wecomax'))


def wecomax(pid, *args, timeout=15):
    """Run the WeCom accessibility helper. Coordinates are screen points."""
    helper = os.path.join(BIN, 'wecomax')
    if not os.path.exists(helper):
        return False
    command = ' '.join(shlex.quote(str(part)) for part in (helper, pid, *args))
    rc, so, se = sh(command, timeout=timeout)
    return rc == 0


def wecomax_select(pid, x, y):
    return wecomax(pid, 'select', f'{x:.1f}', f'{y:.1f}')


def wecomax_scroll(pid, x, y, direction):
    """direction: up/down/top/bottom relative to a scroll area at (x, y)."""
    return wecomax(pid, 'scroll', f'{x:.1f}', f'{y:.1f}', direction)

def _bg(pid, wid, frame, args, timeout=10):
    """Run the background input helper. frame = (x, y, w, h) in top-left points."""
    helper = os.path.join(BIN, 'bgclick')
    if not os.path.exists(helper):
        return False
    x, y, w, h = frame
    cmd = [helper, str(pid), str(wid), *[f'{v:.1f}' for v in args[:2]], *[f'{v:.1f}' for v in (x, y, w, h)], *args[2:]]
    rc, so, se = sh(' '.join(f'"{c}"' if ' ' in c else c for c in cmd), timeout=timeout)
    return rc == 0

def bg_begin(pid, wid, frame):
    """Make the target window key without activating the app or raising it."""
    return _bg(pid, wid, frame, (0, 0, 'begin'))

def bg_click(pid, wid, screen_x, screen_y, frame):
    return _bg(pid, wid, frame, (screen_x, screen_y, 'click'))

def bg_scroll(pid, wid, screen_x, screen_y, frame, lines, times=1):
    """Background wheel in line units. Negative = older/up, positive = newer/down."""
    return _bg(pid, wid, frame, (screen_x, screen_y, 'scroll', str(int(lines)), str(int(times))))

def bg_end(pid, wid, frame):
    return _bg(pid, wid, frame, (0, 0, 'end'))

def capture(wid, path, timeout=20):
    """Capture one window, including a hidden window.

    ScreenCaptureKit renders the window's own content even while the app is
    hidden; ``screencapture -l`` goes blank for hidden windows on this macOS.
    """
    helper = os.path.join(BIN, 'wincapture')
    if os.path.exists(helper):
        rc, so, se = sh(f'"{helper}" {wid} "{path}"', timeout=timeout)
        if rc == 0 and os.path.exists(path):
            return True
    rc, so, se = sh(f'screencapture -x -o -l{wid} "{path}"', timeout=timeout)
    return rc == 0 and os.path.exists(path)

def ocr(path):
    rc, so, se = sh(f'"{BIN}/ocr" "{path}"', timeout=120)
    if rc != 0: return {'width':0,'height':0,'lines':[],'error':se}
    return json.loads(so)

def click(x, y, count=1):
    sh(f'"{BIN}/input" click {x:.1f} {y:.1f} {count}')
    time.sleep(0.4)

def scroll(x, y, dy, times=1):
    sh(f'"{BIN}/input" scroll {x:.1f} {y:.1f} {int(dy)} {int(times)}')
    time.sleep(0.6)

def idle_seconds():
    rc, so, se = sh("ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}'")
    try: return int(so.strip())
    except: return 0

def digest(path):
    with open(path,'rb') as f: return hashlib.md5(f.read()).hexdigest()

if __name__ == '__main__':
    import sys
    cmd = sys.argv[1] if len(sys.argv)>1 else 'list'
    if cmd == 'list':
        print(json.dumps(winlist(), ensure_ascii=False, indent=2))
    elif cmd == 'idle':
        print(idle_seconds())
