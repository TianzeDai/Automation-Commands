#!/usr/bin/env python3
"""Course importer authenticates from the login-window cookie, not passwords."""
import datetime as dt
import importlib
import os
import sys
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
sys.path.insert(0, str(SCRIPTS / 'CourseImport'))

import course_importer  # noqa: E402

KEYS = ('AL_COURSE_COOKIES', 'AL_COURSE_URL')
EXAMPLE_URL = 'https://jw.example.edu.cn/kbcx/xskbcx_cxXskbcxIndex.html'


class CourseImportLoginTest(unittest.TestCase):
    def setUp(self):
        self.saved = {key: os.environ.get(key) for key in KEYS}

    def tearDown(self):
        for key, value in self.saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        importlib.reload(course_importer)

    def test_without_url_it_asks_for_the_timetable_page(self):
        for key in KEYS:
            os.environ.pop(key, None)
        importlib.reload(course_importer)
        with self.assertRaises(RuntimeError) as ctx:
            course_importer.login()
        self.assertIn('课表页面网址', str(ctx.exception))

    def test_without_cookie_or_url_it_asks_for_login_window(self):
        os.environ['AL_COURSE_URL'] = EXAMPLE_URL
        os.environ.pop('AL_COURSE_COOKIES', None)
        importlib.reload(course_importer)
        with self.assertRaises(RuntimeError) as ctx:
            course_importer.login()
        self.assertIn('登录窗口', str(ctx.exception))

    def test_semester_defaults_follow_the_current_date(self):
        self.assertEqual(course_importer.semester(dt.datetime(2026, 9, 1))[3:], ('2026', '3'))
        self.assertEqual(course_importer.semester(dt.datetime(2027, 3, 1))[3:], ('2026', '12'))
        self.assertEqual(course_importer.semester(dt.datetime(2027, 1, 5))[3:], ('2026', '3'))

    def test_cookie_session_skips_password_login_and_is_sent(self):
        os.environ['AL_COURSE_URL'] = EXAMPLE_URL
        os.environ['AL_COURSE_COOKIES'] = 'JSESSIONID=test-session'
        importlib.reload(course_importer)
        self.assertTrue(course_importer.login())
        self.assertEqual(course_importer.request_headers()['Cookie'], 'JSESSIONID=test-session')


if __name__ == '__main__':
    unittest.main()
