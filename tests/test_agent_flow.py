#!/usr/bin/env python3
"""End-to-end (no Calendar, no network) run of schedule_agent's write path."""
import datetime as dt
import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule', 'CourseImport'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import schedule_agent  # noqa: E402
import schedule_config  # noqa: E402


class AgentFlowTest(unittest.TestCase):
    def test_when_in_class_report_and_repair(self):
        tmp = Path(tempfile.mkdtemp())
        logs = tmp / 'logs'
        chat = logs / 'qq' / 'chat_01'
        chat.mkdir(parents=True)
        (chat / 'transcript.txt').write_text('化学预习报告当堂提交\n', encoding='utf-8')
        (chat / 'meta.json').write_text(json.dumps({'last_activity': '2026-12-06T09:00:00'}),
                                        encoding='utf-8')

        course = {
            'calendar': '课程与考试', 'uid': 'COURSE',
            'summary': '分析化学实验A（1-4节）',
            'start': '2026-12-07T08:00:00', 'end': '2026-12-07T11:40:00',
            'description': '',
        }
        bad = {
            'calendar': '作业', 'uid': 'BAD',
            'summary': '⏰ 20:00截止｜分析化学实验预习报告当堂交',
            'start': '2026-12-07T20:00:00', 'end': '2026-12-07T20:00:00',
            'description': 'DSH-NIGHTLY:oldfp\n原文：化学预习报告当堂提交',
        }
        created, updated = [], []

        old = {
            'APP_SUPPORT': schedule_agent.APP_SUPPORT,
            'REPORT_JSON': schedule_agent.REPORT_JSON,
            'REPORT_MD': schedule_agent.REPORT_MD,
            'read_key': schedule_agent.read_key,
            'ask_deepseek': schedule_agent.ask_deepseek,
            'calendar_events': schedule_agent.calendar_events,
            'create_event': schedule_agent.create_event,
            'update_event': schedule_agent.update_event,
            'delete_event': schedule_agent.delete_event,
            'is_suppressed': schedule_agent.is_suppressed,
            'now_local': schedule_agent.now_local,
        }
        schedule_agent.APP_SUPPORT = tmp
        schedule_agent.REPORT_JSON = tmp / 'report.json'
        schedule_agent.REPORT_MD = tmp / 'report.md'
        schedule_agent.read_key = lambda: 'test-key'
        schedule_agent.is_suppressed = lambda *args, **kwargs: False
        schedule_agent.now_local = lambda: dt.datetime(2026, 12, 6, 12, 0)
        # Never let the developer's real category settings change this test.
        old_config_path = schedule_config.CONFIG
        schedule_config.CONFIG = tmp / 'schedule_category_settings.json'
        schedule_config.reload()

        def fake_ask(key, text, course_text=''):
            self.assertIn('分析化学实验', course_text)
            return {'events': [{
                'title': '分析化学实验预习报告当堂交', 'category': '作业', 'kind': 'ddl',
                'start': '2026-12-07T20:00:00', 'end': '2026-12-07T20:00:00',
                'explicit_time': True, 'time_word': '当堂', 'source': 'qq/chat_01/transcript.txt',
                'evidence': '化学预习报告当堂提交', 'hard_required': True, 'voluntary': False,
                'note': '',
            }], 'pending': []}

        schedule_agent.ask_deepseek = fake_ask
        schedule_agent.calendar_events = lambda a, b: [dict(course), dict(bad)]
        schedule_agent.create_event = lambda cal, title, start, end, notes, alarms, *args, **kwargs: (
            created.append((cal, title, start, end)) or 'NEW')
        schedule_agent.update_event = lambda cal, uid, title, start, end, notes, alarms, *args, **kwargs: (
            updated.append((cal, uid, title, start, end)) or 'NEW')
        schedule_agent.delete_event = lambda cal, uid: None
        argv = sys.argv
        sys.argv = ['schedule_agent.py', '--logs', str(logs)]
        try:
            schedule_agent.main()
        finally:
            sys.argv = argv
            for key, value in old.items():
                setattr(schedule_agent, key, value)
            schedule_config.CONFIG = old_config_path
            schedule_config.reload()

        report = json.loads((tmp / 'report.json').read_text(encoding='utf-8'))
        self.assertEqual(report['pending'], [])
        self.assertTrue(report['when_in_class_fixed'] or report['repaired_when_in_class'])
        titles = [x['title'] for x in report['created'] + report['updated']]
        self.assertTrue(titles)
        for title in titles:
            # The DDL title never carries the clock; the calendar event does.
            self.assertTrue(title.startswith('⏰ 截止｜'), title)
            self.assertNotIn('20:00', title)
            self.assertNotIn('08:00', title)
        self.assertTrue(all(start.hour == 8 for _, _, start, _ in created) if created else True)
        self.assertTrue(all(start.hour == 8 for _, _, _, start, _ in updated) if updated else True)
        self.assertTrue(Path(tmp / 'report.md').exists())


if __name__ == '__main__':
    unittest.main()
