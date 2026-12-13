#!/usr/bin/env python3
"""再审核：聊天记录被清理后仍然能从条目留存的原文继续核对。"""
import datetime as dt
import sys
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import schedule_ai_lookup as lookup  # noqa: E402
import schedule_prompt  # noqa: E402


class AILookupLogsTest(unittest.TestCase):
    def test_read_source_without_logs_directory(self):
        self.assertEqual(lookup.read_source(None, 'qq/chat_06/transcript.txt'), '')

    def test_read_all_transcripts_without_logs_directory(self):
        self.assertEqual(lookup.read_all_transcripts(None), '')

    def test_review_item_falls_back_to_stored_evidence(self):
        captured = {}

        def fake_ai(key, item, text, course_text=''):
            captured['text'] = text
            return {}

        original = lookup.ask_ai
        lookup.ask_ai = fake_ai
        try:
            summary = {'reviewed': 0, 'resolved': 0, 'requirements': 0, 'directions': []}
            item = {
                'title': '第一次课堂笔记重新提交',
                'source': 'qq/chat_06/transcript.txt',
                'evidence': '你第一次课堂笔记没有交图片，我给你重置了作业，麻烦重新提交一下',
            }
            lookup.review_item(item, 'test-key', None, '', '', [], dt.datetime.now(), summary)
        finally:
            lookup.ask_ai = original
        self.assertIn('麻烦重新提交一下', captured.get('text', ''))
        self.assertEqual(summary['reviewed'], 1)

    def test_review_item_without_any_text_does_not_call_ai(self):
        called = []
        original = lookup.ask_ai
        lookup.ask_ai = lambda *a, **k: called.append(1) or {}
        try:
            summary = {'reviewed': 0, 'resolved': 0, 'requirements': 0, 'directions': []}
            item = {'title': '没有原文的条目', 'source': 'qq/chat_09/transcript.txt'}
            lookup.review_item(item, 'test-key', None, '', '', [], dt.datetime.now(), summary)
        finally:
            lookup.ask_ai = original
        self.assertEqual(called, [])
        self.assertTrue(item.get('ai_direction'))


class AILookupTimeTest(unittest.TestCase):
    def test_event_with_only_start_gets_an_editable_end(self):
        item = {'title': '班会'}
        result = {'kind': 'event', 'start': '2026-12-20T18:40:00', 'end': ''}
        self.assertTrue(lookup.apply_resolution(item, result))
        self.assertEqual(item['start'], '2026-12-20T18:40:00')
        self.assertEqual(item['end'], '2026-12-20T20:40:00')
        self.assertTrue(item['ai_resolved'])

    def test_deadline_is_normalized_and_shown_as_a_single_moment(self):
        item = {'title': '第8章化学作业'}
        result = {'kind': 'ddl', 'deadline': '2026-12-17 16:00:00'}
        lookup.normalize_result_times(item, result, None, dt.datetime(2026, 12, 13, 14, 0))
        self.assertTrue(lookup.apply_resolution(item, result))
        self.assertEqual(item['start'], '')
        self.assertEqual(item['end'], '2026-12-17T16:00:00')
        self.assertTrue(item['ai_resolved'])

    def test_chinese_time_from_the_model_is_coerced(self):
        item = {'title': '招募观众', 'source': 'qq/chat_01/transcript.txt',
                'evidence': '本周三晚18：40，大学生活动中心报告厅'}
        result = {'kind': 'event', 'start': '本周三晚18：40', 'end': ''}
        lookup.normalize_result_times(item, result, None, dt.datetime(2026, 12, 13, 14, 0))
        self.assertTrue(lookup.apply_resolution(item, result))
        self.assertEqual(item['start'], '2026-12-16T18:40:00')
        self.assertEqual(item['end'], '2026-12-16T20:40:00')

    def test_date_only_model_result_gets_the_evidence_clock(self):
        original = lookup.ask_ai
        lookup.ask_ai = lambda *a, **k: {
            'kind': 'event', 'start': '2026-12-16T00:00:00', 'end': '',
            'location': '大学生活动中心报告厅'}
        try:
            summary = {'reviewed': 0, 'resolved': 0, 'requirements': 0, 'directions': []}
            item = {'title': '招募观众', 'source': 'qq/chat_01/transcript.txt',
                    'evidence': '本周三晚18：40，大学生活动中心报告厅'}
            lookup.review_item(item, 'test-key', None, '', '', [],
                               dt.datetime(2026, 12, 13, 14, 0), summary)
        finally:
            lookup.ask_ai = original
        self.assertEqual(item['start'], '2026-12-16T18:40:00')
        self.assertEqual(item['end'], '2026-12-16T20:40:00')
        self.assertEqual(item['location'], '大学生活动中心报告厅')

    def test_date_only_deadline_gets_the_evidence_clock(self):
        original = lookup.ask_ai
        lookup.ask_ai = lambda *a, **k: {
            'kind': 'ddl', 'deadline': '2026-12-17T00:00:00'}
        try:
            summary = {'reviewed': 0, 'resolved': 0, 'requirements': 0, 'directions': []}
            item = {'title': '第8章化学作业', 'source': 'qq/chat_02/transcript.txt',
                    'evidence': '第8章化学作业12月17日16:00截止'}
            lookup.review_item(item, 'test-key', None, '', '', [],
                               dt.datetime(2026, 12, 13, 14, 0), summary)
        finally:
            lookup.ask_ai = original
        self.assertEqual(item['start'], '2026-12-17T16:00:00')
        self.assertEqual(item['end'], '2026-12-17T16:00:00')

    def test_model_miss_is_filled_from_the_original_evidence(self):
        original = lookup.ask_ai
        lookup.ask_ai = lambda *a, **k: {}
        try:
            summary = {'reviewed': 0, 'resolved': 0, 'requirements': 0, 'directions': []}
            item = {'title': '第8章化学作业', 'source': 'qq/chat_02/transcript.txt',
                    'evidence': '第8章化学作业12月17日16:00截止'}
            lookup.review_item(item, 'test-key', None, '', '', [], dt.datetime(2026, 12, 13, 14, 0), summary)
        finally:
            lookup.ask_ai = original
        self.assertEqual(item['end'], '2026-12-17T16:00:00')
        self.assertTrue(item['ai_resolved'])
        self.assertEqual(summary['resolved'], 1)

    def test_location_falls_back_to_the_original_evidence(self):
        item = {'title': '安全教育活动', 'evidence': '地点：四教A201，明天下午两点'}
        lookup.apply_review_extras(item, {'location': ''})
        self.assertEqual(item['location'], '四教A201')

    def test_lookup_prompt_carries_the_message_time(self):
        prompt = schedule_prompt.lookup_prompt(
            dt.datetime(2026, 12, 13, 14, 0),
            {'title': '测试', 'message_time': '2026-12-10T15:20:00'}, '', '')
        self.assertIn('原聊天消息时间：2026-12-10T15:20:00', prompt)


if __name__ == '__main__':
    unittest.main()
