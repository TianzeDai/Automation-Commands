#!/usr/bin/env python3
"""无人值守：后台窗口发现、焦点借用与用户优先暂停。"""
import datetime as dt
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import export_chats  # noqa: E402


class UnattendedTest(unittest.TestCase):
    def setUp(self):
        self._saved = {
            'unattended': export_chats.UNATTENDED,
            'winlist': export_chats.uia.winlist,
            'idle': export_chats.uia.idle_seconds,
            'capture': export_chats.uia.capture,
            'frontmost': export_chats.uia.frontmost,
            'activate_owner': export_chats.uia.activate_owner,
            'click': export_chats.uia.click,
            'ocr': export_chats.uia.ocr,
            'uia_focus': export_chats.uia.focus,
            'open_background': export_chats.uia.open_background,
            'focus_app': export_chats.focus_app,
            'click_login_button': export_chats.click_login_button,
            'find_login_window': export_chats.find_login_window,
            'wait_for_login': export_chats.wait_for_login,
            'background_window': export_chats.background_window,
            'begin_focus': export_chats.begin_focus,
            'wait_until_user_idle': export_chats.wait_until_user_idle,
            'sleep': export_chats.time.sleep,
            'bg_available': export_chats.uia.bg_available,
            'bg_begin': export_chats.uia.bg_begin,
            'bg_click': export_chats.uia.bg_click,
            'bg_end': export_chats.uia.bg_end,
            'save_chat_active': export_chats._save_chat_active,
            'app_state': export_chats.uia.app_state,
            'show_app': export_chats.uia.show_app,
            'hide_app': export_chats.uia.hide_app,
            'skip_keywords': list(export_chats.SKIP_KEYWORDS),
            'park_app': export_chats.uia.park_app,
            'restore_app': export_chats.uia.restore_app,
            'parked_windows': dict(export_chats.PARKED_WINDOWS),
            'state_dir': export_chats.STATE_DIR,
            'wecomax_available': export_chats.uia.wecomax_available,
            'wecomax_select': export_chats.uia.wecomax_select,
            'wecomax_scroll': export_chats.uia.wecomax_scroll,
        }
        export_chats.uia.app_state = lambda app: 'visible'
        # Never touch the real chat apps from the test suite.
        export_chats.uia.hide_app = lambda app: True
        export_chats.uia.show_app = lambda app: True
        export_chats.uia.park_app = lambda app: ''
        export_chats.uia.restore_app = lambda app, state: True
        export_chats.PARKED_WINDOWS.clear()
        export_chats.STATE_DIR = Path(tempfile.mkdtemp())
        export_chats.UNATTENDED = True

    def tearDown(self):
        export_chats.UNATTENDED = self._saved['unattended']
        export_chats.uia.winlist = self._saved['winlist']
        export_chats.uia.idle_seconds = self._saved['idle']
        export_chats.uia.capture = self._saved['capture']
        export_chats.uia.frontmost = self._saved['frontmost']
        export_chats.uia.activate_owner = self._saved['activate_owner']
        export_chats.uia.click = self._saved['click']
        export_chats.uia.ocr = self._saved['ocr']
        export_chats.uia.focus = self._saved['uia_focus']
        export_chats.uia.open_background = self._saved['open_background']
        export_chats.focus_app = self._saved['focus_app']
        export_chats.click_login_button = self._saved['click_login_button']
        export_chats.find_login_window = self._saved['find_login_window']
        export_chats.wait_for_login = self._saved['wait_for_login']
        export_chats.background_window = self._saved['background_window']
        export_chats.begin_focus = self._saved['begin_focus']
        export_chats.wait_until_user_idle = self._saved['wait_until_user_idle']
        export_chats.time.sleep = self._saved['sleep']
        export_chats.uia.bg_available = self._saved['bg_available']
        export_chats.uia.bg_begin = self._saved['bg_begin']
        export_chats.uia.bg_click = self._saved['bg_click']
        export_chats.uia.bg_end = self._saved['bg_end']
        export_chats._save_chat_active = self._saved['save_chat_active']
        export_chats.uia.app_state = self._saved['app_state']
        export_chats.uia.show_app = self._saved['show_app']
        export_chats.uia.hide_app = self._saved['hide_app']
        export_chats.SKIP_KEYWORDS = self._saved['skip_keywords']
        export_chats.uia.park_app = self._saved['park_app']
        export_chats.uia.restore_app = self._saved['restore_app']
        export_chats.PARKED_WINDOWS.clear()
        export_chats.PARKED_WINDOWS.update(self._saved['parked_windows'])
        export_chats.STATE_DIR = self._saved['state_dir']
        export_chats.uia.wecomax_available = self._saved['wecomax_available']
        export_chats.uia.wecomax_select = self._saved['wecomax_select']
        export_chats.uia.wecomax_scroll = self._saved['wecomax_scroll']

    def test_background_window_accepts_offscreen_window(self):
        export_chats.uia.winlist = lambda: {'windows': [
            {'owner': '微信', 'onscreen': False, 'w': 1287, 'h': 820, 'x': 1600, 'y': 50, 'id': 9},
            {'owner': '微信', 'onscreen': True, 'w': 30, 'h': 30, 'x': 0, 'y': 0, 'id': 10},
            {'owner': 'QQ', 'onscreen': True, 'w': 900, 'h': 700, 'x': 0, 'y': 0, 'id': 11},
        ]}
        self.assertEqual(export_chats.background_window('wechat')['id'], 9)

    def test_begin_focus_never_activates_in_unattended_mode(self):
        export_chats.wait_until_user_idle = lambda threshold=2.0, limit=600: True
        export_chats.uia.focus = lambda app: (_ for _ in ()).throw(AssertionError('must not focus'))
        allowed, previous = export_chats.begin_focus('wechat')
        self.assertFalse(allowed)
        self.assertEqual(previous, '')

    def test_save_chat_skips_without_background_transport(self):
        export_chats.begin_focus = lambda app_key: (False, '')
        export_chats.uia.bg_available = lambda: False
        result = export_chats.save_chat(
            'wechat', 1, {'name': '测试群', 'time': dt.datetime(2026, 12, 11, 12, 0), 'y': 10, 'x': 10},
            1, {'w': 800, 'h': 600, 'x': 0, 'y': 0}, Path(tempfile.mkdtemp()),
            dt.datetime(2026, 12, 10, 12, 0), 1)
        self.assertIn('无人值守需要后台点击组件', result['error'])

    def test_large_chat_window_with_login_words_is_not_a_login_panel(self):
        data = {'width': 2574, 'height': 1640, 'lines': [
            {'text': '微信团队', 'x': 100, 'y': 100, 'w': 100, 'h': 30},
            {'text': '登录操作', 'x': 100, 'y': 140, 'w': 100, 'h': 30},
            {'text': '通讯录', 'x': 20, 'y': 200, 'w': 80, 'h': 30}]}
        win = {'w': 1287, 'h': 820}
        self.assertFalse(export_chats.is_login_panel('wechat', data, win))

    def test_narrow_login_panel_without_chat_chrome_is_detected(self):
        data = {'width': 560, 'height': 760, 'lines': [
            {'text': '扫码登录', 'x': 100, 'y': 300, 'w': 120, 'h': 30}]}
        win = {'w': 280, 'h': 380}
        self.assertTrue(export_chats.is_login_panel('wechat', data, win))

    def test_narrow_chat_window_with_chrome_is_not_a_login_panel(self):
        data = {'width': 1000, 'height': 1000, 'lines': [
            {'text': '通讯录', 'x': 20, 'y': 200, 'w': 80, 'h': 30},
            {'text': '重新登录', 'x': 300, 'y': 500, 'w': 100, 'h': 30}]}
        win = {'w': 500, 'h': 500}
        self.assertFalse(export_chats.is_login_panel('wechat', data, win))

    def test_wait_for_login_never_focuses_in_unattended_mode(self):
        export_chats.uia.winlist = lambda: {'windows': [], 'frontmost': 'Safari'}
        export_chats.uia.focus = lambda app: (_ for _ in ()).throw(AssertionError('must not focus'))
        export_chats.uia.click = lambda *a, **k: (_ for _ in ()).throw(AssertionError('must not click globally'))
        export_chats.uia.open_background = lambda app: (_ for _ in ()).throw(AssertionError('must not launch'))
        export_chats.time.sleep = lambda seconds: None
        win, reason = export_chats.wait_for_login('wechat', 0.01, Path(tempfile.mkdtemp()))
        self.assertIsNone(win)
        self.assertEqual(reason, 'window-missing')

    def test_login_button_click_uses_background_transport_in_unattended_mode(self):
        """无人值守允许点登录键，但必须走后台注入，不能有前台点击、不能抬窗。"""
        calls = []
        export_chats.uia.click = lambda *a, **k: (_ for _ in ()).throw(AssertionError('must not click globally'))
        export_chats.uia.bg_available = lambda: True
        export_chats.uia.bg_begin = lambda pid, wid, frame: calls.append(('begin', pid))
        export_chats.uia.bg_click = lambda pid, wid, x, y, frame: calls.append(('click', pid)) or True
        export_chats.uia.bg_end = lambda pid, wid, frame: calls.append(('end', pid))
        win = {'owner': 'QQ', 'pid': 42, 'id': 7, 'x': 100, 'y': 100, 'w': 400, 'h': 600}
        data = {'width': 800, 'height': 1200, 'lines': [
            {'text': '登录', 'x': 120, 'y': 620, 'w': 80, 'h': 40}]}
        self.assertTrue(export_chats._background_login_click(data, win))
        self.assertEqual([c[0] for c in calls], ['begin', 'click', 'end'])

    def test_wait_for_login_reads_panel_without_clicking_in_unattended_mode(self):
        panel = {'owner': '微信', 'pid': 42, 'id': 7, 'x': 100, 'y': 100, 'w': 280, 'h': 380, 'onscreen': False}
        export_chats.background_window = lambda key: None
        export_chats.find_login_window = lambda key, owner, onscreen_only=True: panel
        export_chats.uia.capture = lambda *a, **k: True
        export_chats.uia.ocr = lambda path: {'width': 560, 'height': 760, 'lines': [
            {'text': '扫码登录', 'x': 120, 'y': 200, 'w': 160, 'h': 40}]}
        export_chats.uia.click = lambda *a, **k: (_ for _ in ()).throw(AssertionError('must not click login'))
        export_chats.time.sleep = lambda seconds: None
        win, reason = export_chats.wait_for_login('wechat', 0.01, Path(tempfile.mkdtemp()))
        self.assertIsNone(win)
        self.assertIn(reason, ('login-timeout', 'window-missing'))

    def test_save_chat_prefers_background_transport(self):
        calls = []
        export_chats.uia.bg_available = lambda: True
        export_chats.uia.bg_begin = lambda pid, wid, frame: calls.append(('begin', pid))
        export_chats.uia.bg_click = lambda *a, **k: calls.append(('click',))
        export_chats.uia.bg_end = lambda pid, wid, frame: calls.append(('end', pid))
        export_chats.begin_focus = lambda app_key: (_ for _ in ()).throw(AssertionError('must not borrow focus'))
        export_chats._save_chat_active = lambda *a, **k: {'background': k.get('background', False)}
        win = {'pid': 49802, 'x': 183, 'y': 33, 'w': 1287, 'h': 820, 'scale': 2.0}
        result = export_chats.save_chat(
            'wechat', 1, {'name': '测试群', 'time': dt.datetime(2026, 12, 11, 12, 0), 'y': 10, 'x': 10},
            39340, win, Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 10, 12, 0), 1)
        self.assertTrue(result['background'])
        self.assertEqual([c[0] for c in calls], ['begin', 'end'])

    def test_end_focus_never_activates_in_unattended_mode(self):
        calls = []
        export_chats.uia.activate_owner = lambda owner: calls.append(owner)
        export_chats.time.sleep = lambda seconds: None
        export_chats.end_focus('Safari')
        self.assertEqual(calls, [])

    def test_end_focus_returns_to_previous_owner_outside_unattended(self):
        calls = []
        export_chats.UNATTENDED = False
        export_chats.uia.activate_owner = lambda owner: calls.append(owner)
        export_chats.time.sleep = lambda seconds: None
        export_chats.end_focus('Safari')
        self.assertEqual(calls, ['Safari'])

    def test_export_app_launches_closed_chat_app_in_background(self):
        launched = []
        export_chats.background_window = lambda key: None
        export_chats.uia.open_background = lambda app: launched.append(app)
        export_chats.uia.frontmost = lambda: 'Safari'
        export_chats.uia.focus = lambda app: (_ for _ in ()).throw(AssertionError('must not focus'))
        export_chats.wait_for_login = lambda key, timeout, outdir: (None, 'window-missing')
        export_chats.time.sleep = lambda seconds: None
        result = export_chats.export_app(
            'wechat', Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 11, 12, 0),
            dt.datetime(2026, 12, 10, 12, 0), 1, 1, True, 1, 1)
        self.assertEqual(launched, ['wechat'])
        self.assertIn('未找到微信窗口', result['error'])

    def test_export_app_does_not_activate_in_unattended_mode(self):
        export_chats.background_window = lambda key: {
            'owner': '微信', 'onscreen': False, 'w': 600, 'h': 400, 'x': 0, 'y': 0, 'id': 7}
        export_chats.uia.capture = lambda *a, **k: False
        export_chats.uia.frontmost = lambda: 'Safari'
        export_chats.uia.activate_owner = lambda owner: None
        export_chats.focus_app = lambda key: (_ for _ in ()).throw(AssertionError('must not focus'))
        export_chats.wait_for_login = lambda key, timeout, outdir: (None, 'window-missing')
        export_chats.time.sleep = lambda seconds: None
        result = export_chats.export_app(
            'wechat', Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 11, 12, 0),
            dt.datetime(2026, 12, 10, 12, 0), 1, 1, True, 1, 1)
        self.assertIn('未找到微信窗口', result['error'])


    def test_export_app_tucks_away_an_app_it_had_to_launch(self):
        calls = []
        state = {'value': 'not-running'}
        opened = {'done': False}

        def hide(app):
            calls.append(('hide', app))
            state['value'] = 'hidden'
            return True

        def show(app):
            calls.append(('show', app))
            state['value'] = 'visible'
            return True

        export_chats.uia.app_state = lambda app: state['value']
        export_chats.uia.hide_app = hide
        export_chats.uia.show_app = show

        def background_window(key):
            return ({'owner': '微信', 'onscreen': False, 'w': 600, 'h': 400,
                     'x': 0, 'y': 0, 'id': 7, 'pid': 42} if opened['done'] else None)

        def open_background(app):
            calls.append(('open', app))
            opened['done'] = True
            state['value'] = 'visible'

        export_chats.background_window = background_window
        export_chats.uia.open_background = open_background
        export_chats.uia.capture = lambda *a, **k: False
        export_chats.uia.frontmost = lambda: 'Safari'
        export_chats.wait_for_login = lambda key, timeout, outdir: (None, 'window-missing')
        export_chats.time.sleep = lambda seconds: None
        export_chats.export_app(
            'wechat', Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 11, 12, 0),
            dt.datetime(2026, 12, 10, 12, 0), 1, 1, False, 1, 1)
        self.assertEqual(calls, [('open', 'wechat'), ('hide', 'wechat')])
        self.assertEqual(state['value'], 'hidden')

    def test_export_app_parks_an_already_open_app_and_restores_it(self):
        """勾选无人值守后，用户已开着的聊天窗口会被停到屏幕外再移回来。"""
        calls, state = self._stateful_visibility('visible')
        export_chats.uia.park_app = lambda app: calls.append(('park', app)) or 'parked'
        export_chats.uia.restore_app = lambda app, saved: calls.append(('restore', app)) or True
        export_chats.background_window = lambda key: {
            'owner': '微信', 'onscreen': True, 'w': 600, 'h': 400, 'x': 0, 'y': 0, 'id': 7}
        export_chats.uia.capture = lambda *a, **k: False
        export_chats.uia.frontmost = lambda: 'Safari'
        export_chats.wait_for_login = lambda key, timeout, outdir: (None, 'window-missing')
        export_chats.time.sleep = lambda seconds: None
        export_chats.export_app(
            'wechat', Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 11, 12, 0),
            dt.datetime(2026, 12, 10, 12, 0), 1, 1, False, 1, 1)
        self.assertEqual(calls, [('hide', 'wechat'), ('park', 'wechat'), ('show', 'wechat'),
                                 ('hide', 'wechat'), ('restore', 'wechat'), ('show', 'wechat')])
        self.assertEqual(state['value'], 'visible')

    def test_export_app_never_shows_a_hidden_app(self):
        """隐藏的 App 全程保持隐藏，运行前后都不会被放出来。"""
        calls, state = self._stateful_visibility('hidden')
        export_chats.background_window = lambda key: {
            'owner': '微信', 'onscreen': True, 'w': 600, 'h': 400, 'x': 0, 'y': 0, 'id': 7}
        export_chats.uia.capture = lambda *a, **k: False
        export_chats.uia.frontmost = lambda: 'Safari'
        export_chats.wait_for_login = lambda key, timeout, outdir: (None, 'window-missing')
        export_chats.time.sleep = lambda seconds: None
        export_chats.export_app(
            'wechat', Path(tempfile.mkdtemp()), dt.datetime(2026, 12, 11, 12, 0),
            dt.datetime(2026, 12, 10, 12, 0), 1, 1, False, 1, 1)
        self.assertEqual(calls, [])
        self.assertEqual(state['value'], 'hidden')

    def test_chat_title_reads_full_qq_header_inside_chat_pane(self):
        """QQ 会话标题从聊天栏左缘开始（约 24% 宽），列表里只显示截断名。"""
        data = {'width': 1924, 'height': 1676, 'lines': [
            {'text': '示例群聊 编辑个性签名', 'x': 192, 'y': 30, 'w': 320, 'h': 30},
            {'text': '（5', 'x': 1868, 'y': 31, 'w': 40, 'h': 28},
            {'text': '示例社团 (100)', 'x': 460, 'y': 117, 'w': 210, 'h': 34},
            {'text': '11:58', 'x': 548, 'y': 223, 'w': 70, 'h': 24},
        ]}
        self.assertEqual(export_chats.chat_title(data), '示例社团')

    def test_opened_chat_checks_full_title_for_skip_keyword(self):
        """列表名被截断时，打开会话后再用完整标题命中跳过关键词。"""
        export_chats.SKIP_KEYWORDS = ['年级']
        calls = []
        export_chats.uia.bg_available = lambda: True
        export_chats.uia.bg_begin = lambda *a: None
        export_chats.uia.bg_click = lambda *a, **k: True
        export_chats.uia.bg_end = lambda *a: None
        export_chats._keep_hidden = lambda app_key: calls.append(('hide', app_key)) or True
        export_chats.uia.capture = lambda *a, **k: True
        export_chats.uia.ocr = lambda path: {
            'width': 1924, 'height': 1676, 'lines': [
                {'text': '示例学院2026级年级通知群 (86)', 'x': 460, 'y': 117, 'w': 430, 'h': 34},
                {'text': '这是示例群消息，明天下午三点在四教A201开会，请准时参加。',
                 'x': 760, 'y': 300, 'w': 520, 'h': 32},
            ]}
        outdir = Path(tempfile.mkdtemp())
        result = export_chats._save_chat_active(
            'qq', 1, {'name': '示例学院2026级年.', 'time': dt.datetime(2026, 12, 11, 12, 0),
                      'y': 10, 'x': 10},
            7, {'pid': 42, 'x': 0, 'y': 0, 'w': 900, 'h': 700, 'scale': 2.0},
            outdir, dt.datetime(2026, 12, 10, 12, 0), 1, background=True)
        self.assertEqual(result.get('name'), '示例学院2026级年级通知群')
        self.assertIn('skipped', result)
        self.assertFalse((outdir / 'qq' / 'chat_01').exists())

    def test_title_matching_tolerates_truncated_list_names(self):
        self.assertTrue(export_chats._title_matches_row(
            '示例学院2026级年级通知群', '示例学院2026级年.'))
        self.assertTrue(export_chats._title_matches_row(
            '示例课程 周五', '示例课程 周…昨天16:44'))
        self.assertFalse(export_chats._title_matches_row(
            '示例社团', '示例学院2026级年.'))

    def test_wecom_unattended_only_hides_instead_of_parking(self):
        """企业微信的窗口夹在屏幕内：无人值守只 hide，不能 park 后再 unhide。"""
        calls = []
        export_chats.uia.wecomax_available = lambda: True
        export_chats.uia.app_state = lambda app: 'visible'
        export_chats.uia.hide_app = lambda app: calls.append(('hide', app)) or True
        export_chats.uia.show_app = lambda app: calls.append(('show', app)) or True
        export_chats.uia.park_app = lambda app: calls.append(('park', app)) or 'state'
        export_chats.PARKED_WINDOWS.clear()
        export_chats._park_windows('wecom')
        self.assertEqual(calls, [('hide', 'wecom')])
        self.assertNotIn('wecom', export_chats.PARKED_WINDOWS)

    def test_wecom_hidden_extraction_selects_and_scrolls_with_ax(self):
        """企业微信全程隐藏：用 AX 选中会话、拨滚动条，不显示窗口也不注入鼠标。"""
        export_chats.uia.wecomax_available = lambda: True
        state = {'scrolled': False}
        select_calls = []
        scroll_calls = []

        def select(pid, x, y):
            select_calls.append((pid, x, y))
            return True

        def scroll(pid, x, y, direction):
            scroll_calls.append(direction)
            state['scrolled'] = True
            return True

        export_chats.uia.wecomax_select = select
        export_chats.uia.wecomax_scroll = scroll
        export_chats.uia.show_app = lambda app: (_ for _ in ()).throw(
            AssertionError('must stay hidden'))
        export_chats.uia.bg_click = lambda *a, **k: (_ for _ in ()).throw(
            AssertionError('must not inject clicks'))

        def capture(wid, path):
            Path(path).write_bytes(b'x')
            return True

        export_chats.uia.capture = capture

        def ocr(path):
            lines = [
                {'text': '测试群', 'x': 500, 'y': 30, 'w': 200, 'h': 30},
                {'text': '测试群', 'x': 100, 'y': 190, 'w': 140, 'h': 30},
                {'text': '今天 10:00', 'x': 400, 'y': 200, 'w': 100, 'h': 20},
                {'text': '明天下午三点在四教A201开会，请带好材料和笔记本，准时参加。',
                 'x': 700, 'y': 400, 'w': 700, 'h': 30},
            ]
            if state['scrolled']:
                lines.append({'text': '12/1 10:00', 'x': 1300, 'y': 450, 'w': 140, 'h': 30})
            return {'width': 2000, 'height': 1400, 'lines': lines}

        export_chats.uia.ocr = ocr
        import datetime as _dt
        now = _dt.datetime.now()
        outdir = Path(tempfile.mkdtemp())
        win = {'pid': 4242, 'x': 100, 'y': 100, 'w': 1000, 'h': 700, 'scale': 2.0}
        result = export_chats._save_chat_active(
            'wecom', 1,
            {'name': '测试群', 'time': now - _dt.timedelta(minutes=5), 'y': 200, 'x': 200},
            9911, win, outdir, now - _dt.timedelta(hours=24), 3, background=True)
        self.assertEqual(result.get('chat'), '测试群')
        self.assertEqual(result.get('images'), ['images/screenshot_01.png'])
        self.assertTrue((outdir / 'wecom' / 'chat_01' / 'images' / 'screenshot_01.png').exists())
        self.assertIn('聊天截图', (outdir / 'wecom' / 'chat_01' / 'transcript.txt').read_text(encoding='utf-8'))
        self.assertTrue(select_calls)
        self.assertEqual(select_calls[0][0], 4242)
        self.assertEqual(scroll_calls, ['up'])
        self.assertTrue((outdir / 'wecom' / 'chat_01' / 'transcript.txt').exists())

    def test_wecom_chat_title_ignores_the_large_watermark(self):
        """企业微信聊天气泡的半透明水印比标题还大，不能把它当成会话名。"""
        data = {'width': 2220, 'height': 1334, 'lines': [
            {'text': '通知消息', 'x': 851, 'y': 44, 'w': 155, 'h': 43},
            {'text': '示例用户@示例组织 9月24日 10:23', 'x': 1293, 'y': 132, 'w': 318, 'h': 72},
            {'text': '通知消息', 'x': 464, 'y': 154, 'w': 132, 'h': 38},
        ]}
        self.assertEqual(export_chats.chat_title(data, 'wecom'), '通知消息')

    def test_wecom_chat_rows_prefer_the_title_over_the_preview_and_sidebar(self):
        """会话名取时间上方的最上面一行；左侧导航文字不能被当成会话名。"""
        now = dt.datetime(2026, 12, 18, 22, 0)
        data = {'width': 2220, 'height': 1334, 'lines': [
            {'text': '会议', 'x': 93, 'y': 547, 'w': 58, 'h': 35},
            {'text': '应用提醒', 'x': 464, 'y': 551, 'w': 132, 'h': 35},
            {'text': '行业资讯：同事…', 'x': 464, 'y': 599, 'w': 200, 'h': 29},
            {'text': '10:20', 'x': 713, 'y': 599, 'w': 74, 'h': 26},
        ]}
        rows = export_chats.chat_rows(data, {'w': 1110, 'h': 667, 'x': 0, 'y': 0},
                                      now, now - dt.timedelta(hours=24))
        self.assertEqual([r['name'] for r in rows], ['应用提醒'])

    def _stateful_visibility(self, initial):
        calls = []
        state = {'value': initial}

        def hide(app):
            calls.append(('hide', app))
            state['value'] = 'hidden'
            return True

        def show(app):
            calls.append(('show', app))
            state['value'] = 'visible'
            return True

        export_chats.uia.app_state = lambda app: state['value']
        export_chats.uia.hide_app = hide
        export_chats.uia.show_app = show
        return calls, state


if __name__ == '__main__':
    unittest.main()
