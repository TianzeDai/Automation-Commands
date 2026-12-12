#!/usr/bin/env python3
"""The agent writes to the configured system calendar and uses its reminders."""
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


class CategoryWriteTest(unittest.TestCase):
    def test_uses_configured_calendar_and_reminders(self):
        tmp = Path(tempfile.mkdtemp())
        logs = tmp / 'logs'
        chat = logs / 'qq' / 'chat_01'
        chat.mkdir(parents=True)
        (chat / 'transcript.txt').write_text('实验报告12月9日20:00前提交\n', encoding='utf-8')
        (chat / 'meta.json').write_text(json.dumps({'last_activity': '2026-12-08T12:00:00'}),
                                        encoding='utf-8')

        old_config = schedule_config.CONFIG
        schedule_config.CONFIG = tmp / 'schedule_category_settings.json'
        schedule_config.CONFIG.write_text(json.dumps({
            'version': 1,
            'categories': [
                {'category': '课程与考试', 'calendar': '学习', 'reminders': [-1440, -60]},
                {'category': '作业', 'calendar': '工作', 'reminders': [-30]},
                {'category': '个人', 'calendar': '生活', 'reminders': []},
            ],
        }, ensure_ascii=False), encoding='utf-8')
        schedule_config.reload()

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
        created = []
        schedule_agent.APP_SUPPORT = tmp
        schedule_agent.REPORT_JSON = tmp / 'report.json'
        schedule_agent.REPORT_MD = tmp / 'report.md'
        schedule_agent.read_key = lambda: 'test-key'
        schedule_agent.is_suppressed = lambda *args, **kwargs: False
        schedule_agent.now_local = lambda: dt.datetime(2026, 12, 8, 12, 0)
        schedule_agent.calendar_events = lambda a, b: []
        schedule_agent.ask_deepseek = lambda key, text, course_text='': {
            'events': [{
                'title': '实验报告提交', 'category': '作业', 'kind': 'ddl',
                'start': '2026-12-09T20:00:00', 'end': '2026-12-09T20:00:00',
                'explicit_time': True, 'time_word': '20:00',
                'source': 'qq/chat_01/transcript.txt',
                'evidence': '实验报告12月9日20:00前提交',
                'hard_required': True, 'voluntary': False, 'note': '',
            }],
            'pending': [],
        }
        schedule_agent.create_event = lambda cal, title, start, end, notes, alarms, *args, **kwargs: (
            created.append({'calendar': cal, 'title': title, 'alarms': alarms}) or 'NEW')
        schedule_agent.update_event = lambda *args, **kwargs: 'NEW'
        schedule_agent.delete_event = lambda cal, uid: None

        argv = sys.argv
        sys.argv = ['schedule_agent.py', '--logs', str(logs)]
        try:
            schedule_agent.main()
        finally:
            sys.argv = argv
            for key, value in old.items():
                setattr(schedule_agent, key, value)
            schedule_config.CONFIG = old_config
            schedule_config.reload()

        self.assertTrue(created, 'no event was created')
        self.assertEqual(created[0]['calendar'], '工作')
        self.assertEqual(created[0]['alarms'], ['2026-12-09T19:30:00'])
        report = json.loads((tmp / 'report.json').read_text(encoding='utf-8'))
        self.assertEqual(report['created'][0]['calendar'], '作业')


if __name__ == '__main__':
    unittest.main()
