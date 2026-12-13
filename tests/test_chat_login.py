#!/usr/bin/env python3
"""Chat-app login detection used by export_chats.py (no real windows)."""
import datetime as dt
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import export_chats  # noqa: E402


def ocr(lines, width=560, height=760):
    return {
        'width': width,
        'height': height,
        'lines': [
            {'text': text, 'x': x, 'y': y, 'w': w, 'h': h}
            for text, x, y, w, h in lines
        ],
    }


def win(w, h, x=100, y=100):
    return {'x': x, 'y': y, 'w': w, 'h': h, 'id': 1}


class LoginDetectionTest(unittest.TestCase):
    def test_wechat_scan_panel_is_login(self):
        data = ocr([('扫码登录', 180, 120, 200, 30)])
        self.assertTrue(export_chats.is_login_panel('wechat', data, win(280, 380)))
        self.assertFalse(export_chats.window_logged_in('wechat', data, win(280, 380)))

    def test_wechat_small_blank_window_is_login(self):
        # The QR image itself has no text, but the 280pt panel is distinctive.
        data = ocr([])
        self.assertTrue(export_chats.is_login_panel('wechat', data, win(280, 380)))

    def test_large_chat_window_is_logged_in(self):
        data = ocr([('通讯录', 40, 200, 80, 24), ('文件传输助手', 180, 90, 160, 24)])
        self.assertTrue(export_chats.window_logged_in('wechat', data, win(1287, 820)))

    def test_narrow_resized_chat_window_uses_chat_ui(self):
        data = ocr([('联系人', 30, 200, 80, 24)], width=900, height=700)
        self.assertTrue(export_chats.window_logged_in('qq', data, win(450, 350)))

    def test_narrow_window_without_chat_ui_is_not_logged_in(self):
        data = ocr([('公告', 60, 200, 80, 24)])
        self.assertFalse(export_chats.window_logged_in('qq', data, win(450, 350)))

    def test_expired_session_in_large_window_is_login(self):
        data = ocr([('登录已过期，请重新登录', 300, 200, 500, 30)])
        self.assertFalse(export_chats.window_logged_in('wechat', data, win(1200, 800)))

    def test_login_panel_prefers_narrow_window(self):
        old = export_chats.uia.winlist
        export_chats.uia.winlist = lambda: {'windows': [
            {'owner': '微信', 'onscreen': True, 'w': 500, 'h': 500, 'x': 0, 'y': 0, 'id': 1},
            {'owner': '微信', 'onscreen': True, 'w': 280, 'h': 380, 'x': 0, 'y': 0, 'id': 2},
        ]}
        try:
            window = export_chats.find_login_window('wechat', '微信')
        finally:
            export_chats.uia.winlist = old
        self.assertEqual(window['id'], 2)

    def test_click_login_button_uses_ocr_scale(self):
        clicked = []
        old_click = export_chats.uia.click
        export_chats.uia.click = lambda x, y, count=1: clicked.append((round(x, 1), round(y, 1)))
        try:
            data = ocr([('登录', 100, 200, 60, 20)], width=560, height=760)
            ok = export_chats.click_login_button(data, win(280, 380, x=100, y=100))
        finally:
            export_chats.uia.click = old_click
        self.assertTrue(ok)
        self.assertEqual(clicked, [(165.0, 205.0)])

    def test_click_ignores_menu_labels(self):
        clicked = []
        old_click = export_chats.uia.click
        export_chats.uia.click = lambda x, y, count=1: clicked.append((x, y))
        try:
            data = ocr([('退出登录', 100, 200, 60, 20)])
            ok = export_chats.click_login_button(data, win(280, 380))
        finally:
            export_chats.uia.click = old_click
        self.assertFalse(ok)
        self.assertEqual(clicked, [])

    def test_export_app_marks_login_timeout_for_notification(self):
        old = (export_chats.focus_app, export_chats.wait_for_login)
        export_chats.focus_app = lambda key: None
        export_chats.wait_for_login = lambda key, timeout, outdir: (None, 'login-timeout')
        try:
            result = export_chats.export_app(
                'wechat', Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 9, 22, 0),
                dt.datetime(2026, 12, 8, 22, 0), 1, 1, True, 1, 30)
        finally:
            export_chats.focus_app, export_chats.wait_for_login = old
        self.assertTrue(result['login_required'])
        self.assertIn('微信未登录', result['error'])

    def test_export_app_reports_missing_window_separately(self):
        old = (export_chats.focus_app, export_chats.wait_for_login)
        export_chats.focus_app = lambda key: None
        export_chats.wait_for_login = lambda key, timeout, outdir: (None, 'window-missing')
        try:
            result = export_chats.export_app(
                'qq', Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 9, 22, 0),
                dt.datetime(2026, 12, 8, 22, 0), 1, 1, True, 1, 30)
        finally:
            export_chats.focus_app, export_chats.wait_for_login = old
        self.assertNotIn('login_required', result)
        self.assertIn('未找到QQ窗口', result['error'])

    def test_wait_for_login_times_out_without_window(self):
        calls = {'focus': 0, 'progress': []}
        old = {
            'focus': export_chats.uia.focus,
            'winlist': export_chats.uia.winlist,
            'sleep': export_chats.time.sleep,
            'progress': export_chats.set_progress,
        }
        export_chats.uia.focus = lambda app: calls.__setitem__('focus', calls['focus'] + 1)
        export_chats.uia.winlist = lambda: {'windows': [], 'frontmost': ''}
        export_chats.time.sleep = lambda seconds: None
        export_chats.set_progress = lambda *a, **k: calls['progress'].append(k.get('remaining'))
        try:
            result = export_chats.wait_for_login('wechat', 0.05, Path('/tmp'))
        finally:
            export_chats.uia.focus = old['focus']
            export_chats.uia.winlist = old['winlist']
            export_chats.time.sleep = old['sleep']
            export_chats.set_progress = old['progress']
        self.assertEqual(result, (None, 'window-missing'))
        self.assertEqual(calls['focus'], 1)
        self.assertTrue(calls['progress'])

    def test_wait_for_login_reports_timeout_after_login_panel(self):
        calls = {'progress': []}
        old = {
            'focus': export_chats.uia.focus,
            'winlist': export_chats.uia.winlist,
            'sleep': export_chats.time.sleep,
            'progress': export_chats.set_progress,
            'probe': export_chats.probe_window,
            'click': export_chats.uia.click,
        }
        export_chats.uia.focus = lambda app: None
        export_chats.uia.winlist = lambda: {'windows': [
            {'owner': '微信', 'onscreen': True, 'w': 280, 'h': 380, 'x': 0, 'y': 0, 'id': 2},
        ], 'frontmost': ''}
        export_chats.time.sleep = lambda seconds: None
        export_chats.set_progress = lambda *a, **k: calls['progress'].append(k.get('remaining'))
        export_chats.probe_window = lambda w, path: ocr([('扫码登录', 180, 120, 200, 30)])
        export_chats.uia.click = lambda x, y, count=1: None
        try:
            result = export_chats.wait_for_login('wechat', 0.05, Path('/tmp'))
        finally:
            export_chats.uia.focus = old['focus']
            export_chats.uia.winlist = old['winlist']
            export_chats.time.sleep = old['sleep']
            export_chats.set_progress = old['progress']
            export_chats.probe_window = old['probe']
            export_chats.uia.click = old['click']
        self.assertEqual(result, (None, 'login-timeout'))
        self.assertTrue(calls['progress'])

    def test_safe_login_click_requires_frontmost_window(self):
        clicked = []
        old = {'frontmost': export_chats.uia.frontmost,
               'click': export_chats.uia.click}
        export_chats.uia.frontmost = lambda: '浏览器'
        export_chats.uia.click = lambda x, y, count=1: clicked.append((x, y))
        try:
            data = ocr([('重新登录', 100, 200, 80, 20)])
            ok = export_chats._safe_login_click('wechat', data, win(1200, 800))
        finally:
            export_chats.uia.frontmost = old['frontmost']
            export_chats.uia.click = old['click']
        self.assertFalse(ok)
        self.assertEqual(clicked, [])

    def test_safe_login_click_clicks_when_window_is_frontmost(self):
        clicked = []
        old = {'frontmost': export_chats.uia.frontmost,
               'click': export_chats.uia.click}
        export_chats.uia.frontmost = lambda: '微信'
        export_chats.uia.click = lambda x, y, count=1: clicked.append((x, y))
        try:
            data = ocr([('重新登录', 100, 200, 80, 20)])
            ok = export_chats._safe_login_click('wechat', data, win(1200, 800))
        finally:
            export_chats.uia.frontmost = old['frontmost']
            export_chats.uia.click = old['click']
        self.assertTrue(ok)
        self.assertEqual(len(clicked), 1)

    def test_wait_for_login_treats_expired_chat_window_as_login(self):
        """An expired session in the big window must report login, not a
        missing window, and must try the one-click login there."""
        calls = {'click': 0, 'progress': []}
        old = {
            'focus': export_chats.uia.focus,
            'winlist': export_chats.uia.winlist,
            'frontmost': export_chats.uia.frontmost,
            'click': export_chats.uia.click,
            'sleep': export_chats.time.sleep,
            'progress': export_chats.set_progress,
            'probe': export_chats.probe_window,
        }
        export_chats.uia.focus = lambda app: None
        export_chats.uia.winlist = lambda: {'windows': [
            {'owner': '微信', 'onscreen': True, 'w': 1200, 'h': 800, 'x': 0, 'y': 0, 'id': 5},
        ], 'frontmost': '微信'}
        export_chats.uia.frontmost = lambda: '微信'
        export_chats.time.sleep = lambda seconds: None
        export_chats.set_progress = lambda *a, **k: calls['progress'].append(k.get('remaining'))
        export_chats.probe_window = lambda w, path: ocr([
            ('登录已过期，请重新登录', 300, 200, 500, 30),
            ('重新登录', 540, 300, 120, 30),
        ], width=2400, height=1600)
        def click(x, y, count=1):
            calls['click'] += 1
        export_chats.uia.click = click
        try:
            result = export_chats.wait_for_login('wechat', 0.05, Path('/tmp'))
        finally:
            export_chats.uia.focus = old['focus']
            export_chats.uia.winlist = old['winlist']
            export_chats.uia.frontmost = old['frontmost']
            export_chats.uia.click = old['click']
            export_chats.time.sleep = old['sleep']
            export_chats.set_progress = old['progress']
            export_chats.probe_window = old['probe']
        self.assertEqual(result, (None, 'login-timeout'))
        self.assertTrue(calls['click'] >= 1)

    def test_unattended_login_requests_manual_when_no_button(self):
        """A QR panel has no clickable login button: the window is only then
        handed to the user (login-manual), never raised before that."""
        states = []
        old = {
            'unattended': export_chats.UNATTENDED,
            'grace': export_chats.MANUAL_LOGIN_GRACE,
            'winlist': export_chats.uia.winlist,
            'frontmost': export_chats.uia.frontmost,
            'click': export_chats.uia.click,
            'sleep': export_chats.time.sleep,
            'progress': export_chats.set_progress,
            'probe': export_chats.probe_window,
        }
        export_chats.UNATTENDED = True
        export_chats.MANUAL_LOGIN_GRACE = 0
        export_chats.uia.winlist = lambda: {'windows': [
            {'owner': '微信', 'onscreen': False, 'w': 280, 'h': 380, 'x': 100, 'y': 100, 'id': 7},
        ], 'frontmost': '自动化指令'}
        export_chats.uia.frontmost = lambda: '自动化指令'
        export_chats.time.sleep = lambda seconds: None
        export_chats.set_progress = lambda state, *a, **k: states.append(state)
        export_chats.probe_window = lambda w, path: ocr([('扫码登录', 180, 120, 200, 30)])
        export_chats.uia.click = lambda x, y, count=1: None
        try:
            result = export_chats.wait_for_login('wechat', 0.05, Path('/tmp'))
        finally:
            export_chats.UNATTENDED = old['unattended']
            export_chats.MANUAL_LOGIN_GRACE = old['grace']
            export_chats.uia.winlist = old['winlist']
            export_chats.uia.frontmost = old['frontmost']
            export_chats.uia.click = old['click']
            export_chats.time.sleep = old['sleep']
            export_chats.set_progress = old['progress']
            export_chats.probe_window = old['probe']
        self.assertEqual(result, (None, 'login-timeout'))
        self.assertIn('login-manual', states)
        self.assertNotIn('login', states[states.index('login-manual'):])

    def test_unattended_login_clicks_in_background_before_manual(self):
        """A clickable login button is pressed in the background first; the
        foreground click is not used and the window is not raised."""
        calls = {'background': 0, 'foreground': 0}
        states = []
        old = {
            'unattended': export_chats.UNATTENDED,
            'grace': export_chats.MANUAL_LOGIN_GRACE,
            'winlist': export_chats.uia.winlist,
            'bg_click': export_chats._background_login_click,
            'click': export_chats.uia.click,
            'sleep': export_chats.time.sleep,
            'progress': export_chats.set_progress,
            'probe': export_chats.probe_window,
        }
        export_chats.UNATTENDED = True
        export_chats.MANUAL_LOGIN_GRACE = 0
        export_chats.uia.winlist = lambda: {'windows': [
            {'owner': 'QQ', 'onscreen': False, 'w': 400, 'h': 600, 'x': 100, 'y': 100, 'id': 8},
        ], 'frontmost': '自动化指令'}
        export_chats.time.sleep = lambda seconds: None
        export_chats.set_progress = lambda state, *a, **k: states.append(state)
        export_chats.probe_window = lambda w, path: ocr([('重新登录', 140, 400, 100, 30)])
        def background(data, win, app_key=""):
            calls['background'] += 1
            return True
        export_chats._background_login_click = background
        export_chats.uia.click = lambda x, y, count=1: calls.__setitem__('foreground', calls['foreground'] + 1)
        try:
            result = export_chats.wait_for_login('qq', 0.05, Path('/tmp'))
        finally:
            export_chats.UNATTENDED = old['unattended']
            export_chats.MANUAL_LOGIN_GRACE = old['grace']
            export_chats.uia.winlist = old['winlist']
            export_chats._background_login_click = old['bg_click']
            export_chats.uia.click = old['click']
            export_chats.time.sleep = old['sleep']
            export_chats.set_progress = old['progress']
            export_chats.probe_window = old['probe']
        self.assertEqual(result, (None, 'login-timeout'))
        self.assertGreaterEqual(calls['background'], 1)
        self.assertEqual(calls['foreground'], 0)
        self.assertIn('login-manual', states)


if __name__ == '__main__':
    unittest.main()
