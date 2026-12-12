#!/usr/bin/env python3
"""Regression tests for the campus schedule rules and report removal."""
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
import schedule_ai_lookup  # noqa: E402
import schedule_confirm  # noqa: E402
import schedule_config  # noqa: E402
import schedule_edit  # noqa: E402
import schedule_prompt  # noqa: E402
import schedule_rules  # noqa: E402
import schedule_suppress  # noqa: E402


_ORIGINAL_CONFIG_PATH = None


def setUpModule():
    global _ORIGINAL_CONFIG_PATH
    # Do not let the developer's real category settings change these tests.
    _ORIGINAL_CONFIG_PATH = schedule_config.CONFIG
    schedule_config.CONFIG = Path(tempfile.mkdtemp()) / 'missing.json'
    schedule_config.reload()


def tearDownModule():
    schedule_config.CONFIG = _ORIGINAL_CONFIG_PATH
    schedule_config.reload()


def anchors():
    return schedule_rules.course_anchor_events([
        {'calendar': '课程与考试', 'uid': 'A', 'summary': '分析化学实验A（1-4节）',
         'start': '2026-12-07T08:00:00', 'end': '2026-12-07T11:40:00'},
        {'calendar': '课程与考试', 'uid': 'B', 'summary': '体育A（7-8节）',
         'start': '2026-12-07T16:30:00', 'end': '2026-12-07T18:10:00'},
        {'calendar': '作业', 'uid': 'C', 'summary': '无关作业',
         'start': '2026-12-07T20:00:00', 'end': '2026-12-07T20:00:00'},
        {'calendar': '课程与考试', 'uid': 'D', 'summary': '期末展示（全天）',
         'start': '2026-12-08T00:00:00', 'end': '2026-12-08T23:59:59'},
    ])


class DuringClassTest(unittest.TestCase):
    def test_submission_anchors_to_class_start(self):
        rule = schedule_rules.resolve_class_time(
            '分析化学实验预习报告（分光光度法测铁）当堂提交',
            '实验预习报告当堂提交', dt.date(2026, 12, 7), anchors())
        self.assertIsNotNone(rule)
        self.assertEqual(rule['kind'], 'ddl')
        self.assertEqual(rule['start'], dt.datetime(2026, 12, 7, 8, 0))
        self.assertEqual(rule['end'], rule['start'])
        self.assertIn('分析化学实验', rule['course'])

    def test_quiz_spans_the_class(self):
        rule = schedule_rules.resolve_class_time(
            '分析化学实验随堂测验', '随堂测验', dt.date(2026, 12, 7), anchors())
        self.assertIsNotNone(rule)
        self.assertEqual(rule['kind'], 'event')
        self.assertEqual(rule['start'], dt.datetime(2026, 12, 7, 8, 0))
        self.assertEqual(rule['end'], dt.datetime(2026, 12, 7, 11, 40))

    def test_lab_report_named_by_topic_matches_course(self):
        rule = schedule_rules.resolve_class_time(
            '分光光度法测铁实验预习报告当堂交', '当堂交',
            dt.date(2026, 12, 7), anchors())
        self.assertIsNotNone(rule)
        self.assertEqual(rule['start'], dt.datetime(2026, 12, 7, 8, 0))

    def test_lab_variants_are_the_same_assignment(self):
        self.assertTrue(schedule_agent._same_ddl_assignment(
            '⏰ 20:00截止｜分光光度法测铁实验预习报告当堂交',
            '⏰ 20:00截止｜分析化学实验预习报告（分光光度法测铁）'))

    def test_unknown_course_is_not_guessed(self):
        self.assertIsNone(schedule_rules.resolve_class_time(
            '课堂情景剧当堂提交', '当堂提交', dt.date(2026, 12, 7), anchors()))

    def test_literal_clock_beats_class_anchor(self):
        self.assertFalse(schedule_rules.should_anchor_to_class(
            '分析实验当堂提交', '12月7日 8:30 当堂提交'))

    def test_message_timestamp_does_not_block_anchor(self):
        self.assertTrue(schedule_rules.should_anchor_to_class(
            '化学预习报告当堂提交', '19:20\n化学预习报告当堂提交'))

    def test_all_day_board_is_not_a_course_anchor(self):
        summaries = [a['summary'] for a in anchors()]
        self.assertNotIn('期末展示（全天）', summaries)
        self.assertNotIn('无关作业', summaries)


class ContentKeyTest(unittest.TestCase):
    def test_two_reported_duplicates_collapse(self):
        a = schedule_rules.content_key('⏰ 20:00截止｜分析化学实验预习报告当堂交')
        b = schedule_rules.content_key('⏰ 20:00截止｜分析化学实验预习报告（分光光度法测铁）')
        self.assertEqual(a, b)


class AgentOverrideTest(unittest.TestCase):
    def test_model_2000_ddl_is_moved_to_class_start(self):
        now = dt.datetime(2026, 12, 6, 12, 0)
        event = {
            'title': '⏰ 20:00截止｜分析化学实验预习报告当堂交',
            'content': '分析化学实验预习报告当堂交',
            'category': '作业', 'kind': 'ddl',
            'start': dt.datetime(2026, 12, 7, 20, 0),
            'end': dt.datetime(2026, 12, 7, 20, 0),
            'explicit': True, 'fingerprint': 'fp', 'source': 'qq', 'evidence': '预习报告当堂交',
            'note': '',
        }
        events, pending, fixed = schedule_agent.apply_when_in_class(
            [event], [], anchors(), now)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0]['start'], dt.datetime(2026, 12, 7, 8, 0))
        self.assertEqual(events[0]['end'], dt.datetime(2026, 12, 7, 8, 0))
        self.assertTrue(events[0]['title'].startswith('⏰ 08:00截止｜'))
        self.assertEqual(len(fixed), 1)
        self.assertEqual(pending, [])

    def test_missing_course_goes_to_pending_not_2000(self):
        now = dt.datetime(2026, 12, 6, 12, 0)
        event = {
            'title': '⏰ 20:00截止｜课堂情景剧当堂交', 'content': '课堂情景剧当堂交',
            'category': '作业', 'kind': 'ddl',
            'start': dt.datetime(2026, 12, 7, 20, 0), 'end': dt.datetime(2026, 12, 7, 20, 0),
            'explicit': True, 'fingerprint': 'fp', 'source': 'qq', 'evidence': '当堂交', 'note': '',
        }
        events, pending, fixed = schedule_agent.apply_when_in_class([event], [], anchors(), now)
        self.assertEqual(events, [])
        self.assertEqual(fixed, [])
        self.assertEqual(len(pending), 1)
        self.assertIn('当堂', pending[0]['reason'])
        self.assertIn('默认钟点', pending[0]['reason'])

    def test_pending_when_in_class_becomes_event(self):
        now = dt.datetime(2026, 12, 6, 12, 0)
        pending = [{'title': '分析化学实验预习报告', 'reason': '时间不明确',
                    'source': 'qq', 'evidence': '预习报告当堂提交', 'start': '2026-12-07T00:00:00'}]
        events, remaining, fixed = schedule_agent.apply_when_in_class([], pending, anchors(), now)
        self.assertEqual(remaining, [])
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0]['start'], dt.datetime(2026, 12, 7, 8, 0))
        self.assertEqual(len(fixed), 1)

    def test_repair_existing_wrong_ddl(self):
        now = dt.datetime(2026, 12, 6, 12, 0)
        existing = [{
            'calendar': '作业', 'uid': 'OLD',
            'summary': '⏰ 20:00截止｜分析化学实验预习报告当堂交',
            'start': '2026-12-07T20:00:00', 'end': '2026-12-07T20:00:00',
            'description': 'DSH-NIGHTLY:fp\n原文：化学预习报告当堂提交',
        }, {
            'calendar': '课程与考试', 'uid': 'COURSE',
            'summary': '分析化学实验A（1-4节）',
            'start': '2026-12-07T08:00:00', 'end': '2026-12-07T11:40:00',
            'description': '',
        }]
        old_update = schedule_agent.update_event
        old_suppressed = schedule_agent.is_suppressed
        schedule_agent.update_event = lambda *args: 'NEW'
        schedule_agent.is_suppressed = lambda *args, **kwargs: False
        try:
            existing, repaired = schedule_agent.repair_during_class_events(existing, now)
        finally:
            schedule_agent.update_event = old_update
            schedule_agent.is_suppressed = old_suppressed
        self.assertEqual(len(repaired), 1)
        self.assertEqual(existing[0]['uid'], 'NEW')
        self.assertTrue(existing[0]['summary'].startswith('⏰ 08:00截止｜'))
        self.assertEqual(existing[0]['start'], '2026-12-07T08:00:00')



class LocationTest(unittest.TestCase):
    def test_building_room_is_extracted_from_chat(self):
        self.assertEqual(
            schedule_rules.extract_location(
                '安全教育活动在综合楼101于12月8日12:30至13:00进行'),
            '综合楼101')
        self.assertEqual(
            schedule_rules.extract_location('明天下午两点半四教A201参与'),
            '四教A201')
        self.assertEqual(
            schedule_rules.extract_location('地点：\n学生综合服务楼交流空间102室'),
            '学生综合服务楼交流空间102室')

    def test_no_location_is_not_invented(self):
        self.assertEqual(schedule_rules.extract_location('活动通知1：不要在'), '')
        self.assertEqual(schedule_rules.extract_location('提交实验报告'), '')
        self.assertEqual(schedule_rules.event_alarm_kind('普通班会'), 'event')

    def test_generated_ddl_prefix_is_still_a_ddl(self):
        self.assertEqual(
            schedule_rules.event_alarm_kind('⏰ 20:00截止｜课程论文提交'), 'ddl')
        self.assertEqual(
            schedule_rules.event_alarm_kind('🚨 期末考试｜高等数学B（1）'), 'exam')

    def test_normalized_events_and_pending_keep_location(self):
        now = dt.datetime(2026, 12, 6, 12, 0)
        raw = {
            'events': [{
                'title': '安全教育活动', 'category': '个人', 'kind': 'event',
                'start': '2026-12-20T12:30:00', 'end': '2026-12-20T13:00:00',
                'explicit_time': True, 'hard_required': True, 'voluntary': False,
                'source': 'qq/chat_04/transcript.txt',
                'evidence': '安全教育活动在综合楼101于12月20日12:30至13:00进行', 'note': '',
            }],
            'pending': [{
                'title': '班级公益活动', 'reason': '时间不明确',
                'source': 'qq/chat_04/transcript.txt',
                'evidence': '明天下午两点半四教A201参与',
            }],
        }
        events, pending = schedule_agent.normalize_candidates(raw, now, '')
        self.assertEqual(events[0]['location'], '综合楼101')
        self.assertEqual(pending[0]['location'], '四教A201')


class RequirementsTest(unittest.TestCase):
    def test_requirements_accept_array_string_and_dedupe(self):
        self.assertEqual(
            schedule_rules.normalize_requirements(
                ['- 当堂测试', '2. 课后作业', '雨课堂签到', '雨课堂签到']),
            '当堂测试\n课后作业\n雨课堂签到')
        self.assertEqual(
            schedule_rules.normalize_requirements('• 完成实验\n• 提交报告'),
            '完成实验\n提交报告')

    def test_review_keeps_location_and_requirements_when_time_unresolved(self):
        item = {'title': '虚拟仿真实验考试模式', 'evidence': '虚拟仿真实验要做考试模式'}
        result = {
            'resolved': False,
            'location': '实验楼A305',
            'requirements': ['完成虚拟仿真实验的考试模式', '有成绩后才算完成'],
            'direction': '仍需确认截止时间',
        }
        self.assertFalse(schedule_ai_lookup.apply_resolution(item, result))
        self.assertEqual(item['location'], '实验楼A305')
        self.assertEqual(item['requirements'],
                         '完成虚拟仿真实验的考试模式\n有成绩后才算完成')

    def test_review_applies_time_and_requirements_together(self):
        item = {'title': '课程结业要求'}
        result = {
            'resolved': True, 'kind': 'event',
            'start': '2026-12-09T09:00:00', 'end': '2026-12-09T11:00:00',
            'location': '雨课堂',
            'requirements': ['当堂测试', '课后作业', '雨课堂签到'],
        }
        self.assertTrue(schedule_ai_lookup.apply_resolution(item, result))
        self.assertEqual(item['start'], '2026-12-09T09:00:00')
        self.assertEqual(item['end'], '2026-12-09T11:00:00')
        self.assertEqual(item['location'], '雨课堂')
        self.assertEqual(item['requirements'], '当堂测试\n课后作业\n雨课堂签到')

    def test_recheck_scans_skipped_voluntary_rows(self):
        report = {'pending': [{'title': '待确认'}],
                  'skipped': [{'title': '报名活动'}]}
        self.assertEqual([x['title'] for x in schedule_ai_lookup.review_targets(report, False)],
                         ['待确认'])
        self.assertEqual([x['title'] for x in schedule_ai_lookup.review_targets(report, True)],
                         ['待确认', '报名活动'])


class ReminderInheritanceTest(unittest.TestCase):
    def test_exact_similar_event_inherits_location_and_alarm(self):
        item = {'title': '安全教育活动', 'calendar': '课程与考试',
                'kind': 'event', 'location': ''}
        events = [{
            # The buggy old confirmation wrote this bare duplicate first.
            'summary': '安全教育活动', 'calendar': '课程与考试', 'kind': 'event',
            'location': '', 'alarm_offsets': [],
            'start': '2026-12-20T12:30:00',
        }, {
            'summary': '安全教育活动（全员参加）', 'calendar': '个人', 'kind': 'event',
            'location': '综合楼101', 'alarm_offsets': [-20],
            'start': '2026-12-20T12:30:00',
        }]
        extras = schedule_rules.resolve_event_extras(item, events)
        self.assertEqual(extras['location'], '综合楼101')
        self.assertEqual(extras['location_source'], 'similar')
        self.assertEqual(extras['alarm_offsets'], [-20])
        self.assertEqual(extras['alarm_source'], 'similar')

    def test_exam_events_share_day_and_hour_alarms(self):
        item = {'title': '期末考试｜高等数学B（1）', 'calendar': '课程与考试',
                'kind': 'exam', 'location': ''}
        events = [
            {'summary': '🚨 期末考试｜高等数学B（1）', 'calendar': '课程与考试',
             'kind': 'exam', 'location': '三教A301', 'alarm_offsets': [-1440, -60],
             'start': '2027-01-14T15:00:00'},
            {'summary': '🚨 期末考试｜高等数学B（1）', 'calendar': '课程与考试',
             'kind': 'exam', 'location': '三教A301', 'alarm_offsets': [-1440, -60],
             'start': '2027-01-15T15:00:00'},
        ]
        extras = schedule_rules.resolve_event_extras(item, events)
        self.assertEqual(extras['alarm_offsets'], [-1440, -60])

    def test_unknown_event_uses_twenty_minute_default(self):
        item = {'title': '班级公益活动', 'calendar': '个人',
                'kind': 'event', 'location': '四教A201'}
        extras = schedule_rules.resolve_event_extras(item, [])
        self.assertEqual(extras['alarm_offsets'], [-20])
        self.assertEqual(extras['alarm_source'], 'default')
        self.assertEqual(extras['location'], '四教A201')

    def test_alarm_times_skip_past_and_keep_one_reminder(self):
        now = dt.datetime(2026, 12, 20, 12, 15)
        times = schedule_rules.alarm_times(dt.datetime(2026, 12, 20, 12, 30),
                                           [-20], now, late_minutes=1)
        self.assertEqual(times, [dt.datetime(2026, 12, 20, 12, 16)])


class ConfirmWriteTest(unittest.TestCase):
    def test_confirm_passes_location_and_similar_reminder_to_calendar(self):
        tmp = Path(tempfile.mkdtemp()) / 'report.json'
        pending = {
            'title': '安全教育活动',
            'reason': '时间待确认',
            'source': 'qq/chat_04/transcript.txt',
            'evidence': '安全教育活动在综合楼101于12月20日12:30至13:00进行',
        }
        tmp.write_text(json.dumps({'pending': [pending], 'skipped': [], 'created': []},
                                  ensure_ascii=False), encoding='utf-8')
        calls = []
        old = {
            'REPORT': schedule_confirm.REPORT,
            'read_calendar_events': schedule_confirm.read_calendar_events,
            'remove_suppressed': schedule_confirm.remove_suppressed,
            'run': schedule_confirm.subprocess.run,
        }
        schedule_confirm.REPORT = tmp
        schedule_confirm.read_calendar_events = lambda start, end: [{
            'calendar': '个人', 'summary': '安全教育活动（全员参加）',
            'start': '2026-12-20T12:30:00', 'end': '2026-12-20T13:00:00',
            'location': '综合楼101', 'alarm_offsets': [-20], 'kind': 'event',
        }]
        schedule_confirm.remove_suppressed = lambda *args: None

        class Result:
            returncode = 0
            stdout = 'UID'
            stderr = ''

        def fake_run(args, **kwargs):
            calls.append(list(args))
            return Result()

        schedule_confirm.subprocess.run = fake_run
        argv = sys.argv
        sys.argv = ['schedule_confirm.py', 'event', '课程与考试', '安全教育活动',
                    '2026-12-20T12:30:00', 'qq/chat_04/transcript.txt',
                    '安全教育活动', '2026-12-20T13:00:00', '',
                    '当堂测试\n课后作业\n雨课堂签到']
        try:
            schedule_confirm.main()
        finally:
            sys.argv = argv
            schedule_confirm.REPORT = old['REPORT']
            schedule_confirm.read_calendar_events = old['read_calendar_events']
            schedule_confirm.remove_suppressed = old['remove_suppressed']
            schedule_confirm.subprocess.run = old['run']

        add = next(call for call in calls if 'cal_add3.applescript' in call[1])
        self.assertEqual(add[6], '综合楼101')
        self.assertEqual(add[8], '2026-12-20T12:10:00')
        self.assertIn('时间：2026-12-20 12:30–13:00', add[7])
        self.assertIn('地点：综合楼101', add[7])
        self.assertIn('详细要求：', add[7])
        self.assertIn('• 课后作业', add[7])
        report = json.loads(tmp.read_text(encoding='utf-8'))
        self.assertEqual(report['pending'], [])
        created = report['created'][0]
        self.assertEqual(created['location'], '综合楼101')
        self.assertEqual(created['requirements'], '当堂测试\n课后作业\n雨课堂签到')
        self.assertEqual(created['alarm_note'], '已继承相似日程的提醒：提前20分钟')

    def test_single_moment_event_is_written_without_fake_duration(self):
        tmp = Path(tempfile.mkdtemp()) / 'report.json'
        pending = {
            'title': '宣讲会', 'reason': '时间待确认',
            'source': 'qq/chat_04/transcript.txt',
            'evidence': '12月20日14:30在综合楼101宣讲',
        }
        tmp.write_text(json.dumps({'pending': [pending], 'skipped': [], 'created': []},
                                  ensure_ascii=False), encoding='utf-8')
        calls = []
        old = {
            'REPORT': schedule_confirm.REPORT,
            'read_calendar_events': schedule_confirm.read_calendar_events,
            'remove_suppressed': schedule_confirm.remove_suppressed,
            'run': schedule_confirm.subprocess.run,
        }
        schedule_confirm.REPORT = tmp
        schedule_confirm.read_calendar_events = lambda start, end: []
        schedule_confirm.remove_suppressed = lambda *args: None

        class Result:
            returncode = 0
            stdout = 'UID'
            stderr = ''

        def fake_run(args, **kwargs):
            calls.append(list(args))
            return Result()

        schedule_confirm.subprocess.run = fake_run
        argv = sys.argv
        sys.argv = ['schedule_confirm.py', 'event', '个人', '宣讲会',
                    '2026-12-20T14:30:00', 'qq/chat_04/transcript.txt',
                    '宣讲会', '2026-12-20T14:30:00', '综合楼101']
        try:
            schedule_confirm.main()
        finally:
            sys.argv = argv
            schedule_confirm.REPORT = old['REPORT']
            schedule_confirm.read_calendar_events = old['read_calendar_events']
            schedule_confirm.remove_suppressed = old['remove_suppressed']
            schedule_confirm.subprocess.run = old['run']

        add = next(call for call in calls if 'cal_add3.applescript' in call[1])
        self.assertEqual(add[3], '宣讲会')
        self.assertEqual(add[4], '2026-12-20T14:30:00')
        self.assertEqual(add[5], '2026-12-20T14:30:00')
        self.assertEqual(add[6], '综合楼101')
        self.assertIn('详细要求（原文）：', add[7])
        self.assertIn('12月20日14:30在综合楼101宣讲', add[7])


class PromptTest(unittest.TestCase):
    def test_prompt_explains_during_class_and_course_table(self):
        text = schedule_prompt.extraction_prompt(
            dt.datetime(2026, 12, 6, 12),
            schedule_prompt.course_context(anchors(), dt.datetime(2026, 12, 6, 12)),
            '聊天')
        self.assertIn('当堂', text)
        self.assertIn('课堂开始', text)
        self.assertIn('分析化学实验', text)
        self.assertIn('不要猜 20:00', text)

    def test_review_prompt_extracts_time_location_and_requirements(self):
        text = schedule_prompt.lookup_prompt(
            dt.datetime(2026, 12, 8, 12), {'title': '课程结业要求'}, '课程表', '聊天原文')
        self.assertIn('再审核', text)
        self.assertIn('详细要求', text)
        self.assertIn('"requirements"', text)
        self.assertIn('同时复核地点', text)


class SuppressionTest(unittest.TestCase):
    def test_removed_item_is_not_recreated(self):
        tmp = Path(tempfile.mkdtemp()) / 'suppressed.json'
        added = schedule_suppress.add_suppressed(
            '⏰ 20:00截止｜分析化学实验预习报告当堂交',
            '2026-12-07T20:00:00', '作业', path=tmp)
        self.assertTrue(added)
        self.assertTrue(schedule_suppress.is_suppressed(
            '分析化学实验预习报告', '2026-12-07T08:00:00', '作业', path=tmp))
        self.assertFalse(schedule_suppress.is_suppressed(
            '分析化学实验预习报告', '2026-12-14T08:00:00', '作业', path=tmp))
        self.assertTrue(schedule_suppress.is_suppressed(
            '分析化学实验预习报告当堂交', '2026-12-08T08:00:00', '作业', path=tmp))
        self.assertFalse(schedule_suppress.is_suppressed(
            '分析化学实验预习报告', '2026-12-09T08:00:00', '作业', path=tmp))
        self.assertFalse(schedule_suppress.is_suppressed(
            '别的作业', '2026-12-07T08:00:00', '作业', path=tmp))


class ReportPatchTest(unittest.TestCase):
    def test_remove_clears_every_visible_list(self):
        tmp = Path(tempfile.mkdtemp()) / 'report.json'
        entry = {'title': '⏰ 20:00截止｜分析化学实验预习报告当堂交',
                 'calendar': '作业', 'start': '2026-12-07T20:00:00', 'end': '2026-12-07T20:00:00'}
        data = {
            'run_start': '', 'window': '',
            'created': [dict(entry)], 'updated': [],
            'pending': [{'title': '无关待确认'}], 'skipped': [],
            'today': [], 'tomorrow': [dict(entry)], 'day_after': [dict(entry)],
        }
        tmp.write_text(json.dumps(data, ensure_ascii=False), encoding='utf-8')
        old = schedule_edit.REPORT
        schedule_edit.REPORT = tmp
        try:
            removed = schedule_edit.patch_report_after_remove(entry['title'], entry['start'])
        finally:
            schedule_edit.REPORT = old
        self.assertEqual(removed, 3)
        patched = json.loads(tmp.read_text(encoding='utf-8'))
        for key in ('created', 'today', 'tomorrow', 'day_after'):
            self.assertEqual(patched[key], [], key)
        self.assertEqual(len(patched['pending']), 1)


class FindEventTest(unittest.TestCase):
    def test_content_and_date_match_even_when_time_differs(self):
        old = schedule_edit.list_events
        schedule_edit.list_events = lambda day: [
            {'calendar': '作业', 'uid': '11111111-1111-1111-1111-111111111111',
             'summary': '⏰ 20:00截止｜分析化学实验预习报告当堂交',
             'start': '2026-12-07T19:00:00', 'end': '2026-12-07T19:00:00', 'description': ''},
            {'calendar': '作业', 'uid': '22222222-2222-2222-2222-222222222222',
             'summary': '别的作业', 'start': '2026-12-07T20:00:00',
             'end': '2026-12-07T20:00:00', 'description': ''},
        ]
        try:
            found = schedule_edit.find_event(
                '作业', '', '分析化学实验预习报告', '2026-12-07T20:00:00')
        finally:
            schedule_edit.list_events = old
        self.assertIsNotNone(found)
        self.assertEqual(found['uid'], '11111111-1111-1111-1111-111111111111')

    def test_stale_uid_falls_back_to_content(self):
        old = schedule_edit.list_events
        schedule_edit.list_events = lambda day: [
            {'calendar': '作业', 'uid': '33333333-3333-3333-3333-333333333333',
             'summary': '分析化学实验预习报告当堂交',
             'start': '2026-12-07T08:00:00', 'end': '2026-12-07T08:00:00', 'description': ''},
        ]
        try:
            found = schedule_edit.find_event(
                '作业', '99999999-9999-9999-9999-999999999999',
                '分析化学实验预习报告', '2026-12-07T20:00:00')
        finally:
            schedule_edit.list_events = old
        self.assertIsNotNone(found)
        self.assertEqual(found['uid'], '33333333-3333-3333-3333-333333333333')


if __name__ == '__main__':
    unittest.main()
