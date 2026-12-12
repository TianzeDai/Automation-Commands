#!/usr/bin/env python3
"""Settings file for per-category calendar mapping and reminders."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule', 'CourseImport'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import schedule_config  # noqa: E402


class ScheduleConfigTest(unittest.TestCase):
    def setUp(self):
        self.old_config = schedule_config.CONFIG
        self.tmp = Path(tempfile.mkdtemp())
        schedule_config.CONFIG = self.tmp / 'schedule_category_settings.json'
        schedule_config.reload()

    def tearDown(self):
        schedule_config.CONFIG = self.old_config
        schedule_config.reload()

    def write(self, rows):
        schedule_config.CONFIG.write_text(
            json.dumps({'version': 1, 'categories': rows}, ensure_ascii=False),
            encoding='utf-8')
        schedule_config.reload()

    def test_missing_file_keeps_historical_behaviour(self):
        self.assertFalse(schedule_config.is_configured())
        self.assertEqual(schedule_config.calendar_for('作业'), '作业')
        self.assertIsNone(schedule_config.reminders_for('作业'))
        self.assertEqual(schedule_config.CATEGORIES, ('课程与考试', '作业', '个人'))

    def test_maps_calendar_and_reminders(self):
        self.write([
            {'category': '课程与考试', 'calendar': '学习', 'reminders': [-1440, -60]},
            {'category': '作业', 'calendar': '学习', 'reminders': [-180]},
            {'category': '个人', 'calendar': '生活', 'reminders': []},
        ])
        self.assertTrue(schedule_config.is_configured())
        self.assertEqual(schedule_config.calendar_for('课程与考试'), '学习')
        self.assertEqual(schedule_config.calendar_for('个人'), '生活')
        self.assertEqual(schedule_config.reminders_for('作业'), [-180])
        self.assertEqual(schedule_config.reminders_for('个人'), [])
        self.assertEqual(schedule_config.target_calendar('课程与考试'), '学习')
        self.assertEqual(schedule_config.target_calendar('生活'), '生活')
        self.assertEqual(schedule_config.category_for_calendar('生活'), '个人')
        self.assertIn('学习', schedule_config.all_calendars())
        self.assertIn('作业', schedule_config.all_calendars())

    def test_sanitises_offsets_and_unknown_categories(self):
        self.write([
            {'category': '作业', 'calendar': '作业',
             'reminders': [-1, -2, -3, -4, 'x', 99999999]},
            {'category': '不存在', 'calendar': '别的', 'reminders': [-10]},
        ])
        self.assertEqual(schedule_config.reminders_for('作业'), [-4, -3, -2])
        self.assertEqual(schedule_config.calendar_for('不存在'), '不存在')
        self.assertNotIn('别的', schedule_config.all_calendars())

    def test_bad_json_falls_back(self):
        schedule_config.CONFIG.write_text('{not json', encoding='utf-8')
        schedule_config.reload()
        self.assertFalse(schedule_config.is_configured())
        self.assertIsNone(schedule_config.reminders_for('个人'))


if __name__ == '__main__':
    unittest.main()
