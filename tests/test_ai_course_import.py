#!/usr/bin/env python3
"""AI timetable extraction: normalization, loose JSON, and clock-based events."""
import datetime as dt
import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
sys.path.insert(0, str(SCRIPTS / 'CourseImport'))
sys.path.insert(0, str(SCRIPTS / 'Shared'))

import course_importer  # noqa: E402


class NormalizeTest(unittest.TestCase):
    def test_period_course_and_clock_course(self):
        payload = {
            'ok': True,
            'week_start': '2026-08-31',
            'courses': [
                {'name': '高等数学', 'teacher': '张老师', 'location': '一教101',
                 'weekday': 1, 'periods': [1, 2], 'weeks': [[1, 16, '']]},
                {'name': '大学英语', 'weekday': 3, 'start_time': '8:00',
                 'end_time': '09:40', 'weeks': ['1-8周']},
                {'name': '坏数据', 'weekday': 9, 'weeks': []},
            ],
            'exams': [
                {'course': '高等数学', 'date': '2026-12-20',
                 'start_time': '09:00', 'end_time': '11:00', 'location': '一教101'},
            ],
        }
        result = course_importer.normalize_ai_payload(payload)
        self.assertEqual(result['week_start'], dt.date(2026, 8, 31))
        self.assertEqual(len(result['courses']), 2)
        self.assertEqual(result['skipped'], 1)
        self.assertEqual(result['courses'][0]['periods'], [1, 2])
        self.assertEqual(result['courses'][1]['start_time'], '08:00')
        self.assertEqual(result['courses'][1]['weeks'], [(1, 8, '')])
        self.assertEqual(result['exams'][0]['start'], dt.datetime(2026, 12, 20, 9, 0))

    def test_week_parsing_variants(self):
        self.assertEqual(course_importer.normalize_weeks('1-16周(单)'), [(1, 16, '单')])
        self.assertEqual(course_importer.normalize_weeks({'start': 2, 'end': 8, 'parity': '双'}),
                         [(2, 8, '双')])
        self.assertEqual(course_importer.normalize_weeks([1, [2, 4, '']]), [(1, 1, ''), (2, 4, '')])

    def test_loose_json_with_fence(self):
        payload = course_importer.parse_json_loose('```json\n{"ok": true, "courses": []}\n```')
        self.assertTrue(payload['ok'])

    def test_structured_api_parser(self):
        payload = {
            'data': [
                {'kcmc': '高等数学', 'jsxm': '张老师', 'jsmc': '一教101',
                 'xqj': '1', 'zc': '1', 'sjd': '1-2', 'nyr': '2026-09-07'},
                {'kcmc': '高等数学', 'jsxm': '张老师', 'jsmc': '一教101',
                 'xqj': '1', 'zc': '2', 'sjd': '1-2', 'nyr': '2026-09-14'},
                {'kcmc': '大学英语', 'jsxm': '李老师', 'jsmc': '二教202',
                 'xqj': '3', 'zc': '1', 'sjd': '3-4', 'nyr': '2026-09-09'},
            ]
        }
        result = course_importer.parse_structured_api([{'text': json.dumps(payload)}])
        self.assertIsNotNone(result)
        self.assertEqual(result['week_start'], dt.date(2026, 9, 7))
        self.assertEqual(len(result['courses']), 2)
        math = next(c for c in result['courses'] if c['name'] == '高等数学')
        self.assertEqual(math['weeks'], [(1, 1, ''), (2, 2, '')])
        self.assertEqual(math['periods'], [1, 2])

    def test_exam_only_prompt(self):
        captured = {}
        original_key = course_importer.read_deepseek_key
        original_call = course_importer.call_deepseek
        course_importer.read_deepseek_key = lambda: 'test-key'
        def fake_call(key, prompt):
            captured['prompt'] = prompt
            return json.dumps({'ok': True, 'courses': [], 'exams': []})
        course_importer.call_deepseek = fake_call
        try:
            result = course_importer.extract_timetable_with_ai(
                {'url': 'https://example.edu/exams', 'text': '考试安排'}, want_exams=True, want_courses=False)
        finally:
            course_importer.read_deepseek_key = original_key
            course_importer.call_deepseek = original_call
        self.assertIn('只提取考试', captured['prompt'])
        self.assertEqual(result['courses'], [])

    def test_run_ai_page_import_with_exam_page(self):
        with tempfile.TemporaryDirectory() as tmp:
            args = type('Args', (), {
                'page_json': '/tmp/course.json', 'exam_page_json': '/tmp/exam.json',
                'no_schedule': False, 'no_exam': False,
                'xnm': '', 'xqm': '', 'week_start': '', 'scope': 'threeWeeks',
            })()
            result = {'ok': False, 'course_added': 0, 'course_skipped': 0,
                      'exam_added': 0, 'exam_updated': 0, 'exams': [],
                      'message': '', 'schedule_file': ''}
            added_exams = []
            original = (course_importer.load_page_json, course_importer.parse_structured_api,
                        course_importer.extract_timetable_with_ai, course_importer.add_courses,
                        course_importer.add_exams, course_importer.ACADEMIC)
            course_importer.load_page_json = lambda path: {'text': 'course' if path.endswith('course.json') else 'exam'}
            course_importer.parse_structured_api = lambda api, now=None: None
            def fake_extract(page, want_exams=True, want_courses=True, now=None):
                if want_courses:
                    return {'week_start': dt.date(2026, 8, 31),
                            'courses': [{'name': '课程A', 'weekday': 1, 'periods': [1, 2],
                                         'weeks': [(1, 1, '')]}],
                            'exams': [], 'period_times': {}, 'skipped': 0, 'notes': ''}
                return {'week_start': None, 'courses': [],
                        'exams': [{'course': '课程A', 'name': '期末考试',
                                   'start': dt.datetime(2026, 12, 20, 9, 0),
                                   'end': dt.datetime(2026, 12, 20, 11, 0),
                                   'location': '', 'seat': '', 'teacher': ''}],
                        'period_times': {}, 'skipped': 0, 'notes': ''}
            course_importer.extract_timetable_with_ai = fake_extract
            course_importer.add_courses = lambda courses, now, week_start, scope, period_map=None: (1, 0, now.date(), now.date(), 1)
            course_importer.add_exams = lambda exams, now, end, source=None: (added_exams.append(exams) or (len(exams), 0, []))
            course_importer.ACADEMIC = Path(tmp)
            try:
                course_importer.run_ai_page_import(args, dt.datetime(2026, 9, 1, 12, 0),
                                                   lambda phase: None, result)
            finally:
                (course_importer.load_page_json, course_importer.parse_structured_api,
                 course_importer.extract_timetable_with_ai, course_importer.add_courses,
                 course_importer.add_exams, course_importer.ACADEMIC) = original
            self.assertTrue(result['ok'])
            self.assertEqual(result['exam_added'], 1)
            self.assertEqual(added_exams[0][0]['name'], '期末考试')

    def test_purge_owned_course_events(self):
        events = [
            {'summary': '课程A（1-2节）', 'start': '2026-12-14T08:00:00',
             'description': '教师：张三。周次：1-2周。第1周上课。', 'uid': 'a', 'calendar': '课程与考试'},
            {'summary': '用户活动', 'start': '2026-12-14T09:00:00',
             'description': '', 'uid': 'b', 'calendar': '个人'},
        ]
        deleted = []
        original = course_importer.delete_event
        course_importer.delete_event = lambda uid: deleted.append(uid)
        try:
            kept, removed = course_importer.purge_owned_course_events(
                events, dt.datetime(2026, 12, 1), dt.datetime(2027, 1, 1))
        finally:
            course_importer.delete_event = original
        self.assertEqual([e['uid'] for e in kept], ['b'])
        self.assertEqual(deleted, ['a'])

    def test_numeric_week_string(self):
        self.assertEqual(course_importer.normalize_weeks('15'), [(15, 15, '')])

    def test_period_time_map(self):
        mapping = {1: ('08:10', '08:55'), 2: ('09:00', '09:45')}
        self.assertEqual(course_importer.period_time((1, 2), mapping), ('08:10', '09:45'))
        self.assertEqual(course_importer.period_time((3, 4), mapping), ('10:00', '11:40'))

    def test_clock_preferred_over_periods(self):
        slot = course_importer.course_slot({'periods': [1, 2], 'start_time': '08:10', 'end_time': '09:45'})
        self.assertEqual(slot, ('clock', ('08:10', '09:45')))

    def test_login_page_is_reported(self):
        with self.assertRaises(RuntimeError) as ctx:
            course_importer.normalize_ai_payload({'ok': False, 'reason': 'login required'})
        self.assertIn('登录', str(ctx.exception))


class ClockCourseTest(unittest.TestCase):
    def test_clock_course_creates_timed_event(self):
        created = []
        original_events = course_importer.calendar_events
        original_create = course_importer.create_event
        course_importer.calendar_events = lambda start, end: []
        course_importer.create_event = lambda summary, start, end, location, notes, alarms, url='': created.append(
            (summary, start, end, location, notes, url)) or 'uid'
        try:
            courses = [{'name': '大学英语', 'teacher': '李老师', 'location': '二教202',
                        'weekday': 3, 'periods': None, 'start_time': '08:00',
                        'end_time': '09:40', 'weeks': [(1, 1, '')]}]
            added, skipped, _, _, _ = course_importer.add_courses(
                courses, dt.datetime(2026, 9, 1, 12, 0), dt.date(2026, 8, 31), 'threeWeeks')
        finally:
            course_importer.calendar_events = original_events
            course_importer.create_event = original_create
        self.assertEqual((added, skipped), (1, 0))
        self.assertEqual(created[0][0], '大学英语（08:00-09:40）')
        self.assertEqual(created[0][1], dt.datetime(2026, 9, 2, 8, 0))
        self.assertEqual(created[0][4], '')
        self.assertEqual(created[0][5], course_importer.COURSE_URL)


class PageImportFlowTest(unittest.TestCase):
    def test_ai_page_import_writes_cache_and_calendar(self):
        payload = {
            'ok': True, 'week_start': dt.date(2026, 8, 31),
            'courses': [{'name': '课程A', 'weekday': 1, 'periods': [1, 2],
                         'weeks': [(1, 16, '')]}],
            'exams': [], 'skipped': 0, 'notes': '',
        }
        with tempfile.TemporaryDirectory() as tmp:
            args = type('Args', (), {
                'page_json': '/tmp/not-used.json', 'exam_page_json': '', 'no_schedule': False, 'no_exam': False,
                'xnm': '', 'xqm': '', 'week_start': '', 'scope': 'threeWeeks',
            })()
            result = {'ok': False, 'course_added': 0, 'course_skipped': 0,
                      'exam_added': 0, 'exam_updated': 0, 'exams': [],
                      'message': '', 'schedule_file': ''}
            original = (course_importer.load_page_json, course_importer.extract_timetable_with_ai,
                        course_importer.add_courses, course_importer.add_exams,
                        course_importer.ACADEMIC)
            course_importer.load_page_json = lambda path: {'text': 'timetable'}
            course_importer.extract_timetable_with_ai = lambda page, want_exams=True, want_courses=True, now=None: payload
            course_importer.add_courses = lambda courses, now, week_start, scope, period_map=None: (1, 0, now.date(), now.date(), 1)
            course_importer.add_exams = lambda exams, now, end, source=None: (0, 0, [])
            course_importer.ACADEMIC = Path(tmp)
            try:
                course_importer.run_ai_page_import(args, dt.datetime(2026, 9, 1, 12, 0),
                                                   lambda phase: None, result)
            finally:
                (course_importer.load_page_json, course_importer.extract_timetable_with_ai,
                 course_importer.add_courses, course_importer.add_exams,
                 course_importer.ACADEMIC) = original
            self.assertTrue(result['ok'])
            self.assertIn('AI', result['message'])
            self.assertTrue(Path(result['schedule_file']).exists())
            saved = json.loads(Path(result['schedule_file']).read_text())
            self.assertEqual(saved['source'], 'ai')


if __name__ == '__main__':
    unittest.main()
