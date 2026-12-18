#!/usr/bin/env python3
"""Regression tests for the 「AI分析」 schedule mode."""
import datetime as dt
import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule', 'CourseImport'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import export_chats  # noqa: E402
import schedule_agent  # noqa: E402
import schedule_config  # noqa: E402


class TranscriptChunkTest(unittest.TestCase):
    def test_every_character_is_sent(self):
        text = ''.join('%02d 明天晚上七点在综合楼101开班会，记得带材料。\n' % i
                       for i in range(200))
        chunks = schedule_agent.split_transcript(text, limit=100)
        self.assertGreater(len(chunks), 1)
        self.assertEqual(''.join(chunks), text)

    def test_overlong_single_line_is_not_truncated(self):
        line = '很长的单行聊天记录' * 80
        chunks = schedule_agent.split_transcript(line, limit=50)
        self.assertEqual(''.join(chunks), line)
        self.assertTrue(all(len(chunk) <= 50 for chunk in chunks))

    def test_ask_deepseek_all_merges_every_chunk(self):
        received = []
        old_ask = schedule_agent.ask_deepseek

        def fake_ask(key, text, course_text=''):
            received.append(text)
            n = len(received)
            return {
                'events': [{'title': '日程%d' % n}],
                'pending': [{'title': '待确认%d' % n}],
            }

        schedule_agent.ask_deepseek = fake_ask
        try:
            text = ''.join('第%d条聊天记录，包含明天的日程。\n' % i for i in range(50))
            raw = schedule_agent.ask_deepseek_all('key', text, '课程表', limit=80)
        finally:
            schedule_agent.ask_deepseek = old_ask

        self.assertEqual(''.join(received), text)
        self.assertEqual(len(raw['events']), len(received))
        self.assertEqual(len(raw['pending']), len(received))


class ChatImageVisionTest(unittest.TestCase):
    def _logs_with_image(self):
        tmp = Path(tempfile.mkdtemp())
        logs = tmp / 'logs'
        images = logs / 'qq' / 'chat_01' / 'images'
        images.mkdir(parents=True)
        (images / 'screenshot_01.png').write_bytes(b'fake-png-bytes')
        (logs / 'qq' / 'chat_01' / 'transcript.txt').write_text('普通文字消息', encoding='utf-8')
        return logs

    def test_screenshots_are_sent_as_image_blocks_to_the_vision_model(self):
        logs = self._logs_with_image()
        captured = []
        old = schedule_agent._post_chat
        schedule_agent._post_chat = lambda key, payload: (
            captured.append(payload) or '图片上写着：12月20日 14:00 四教A201 考试')
        try:
            text = schedule_agent.recognize_chat_images('test-key', logs)
        finally:
            schedule_agent._post_chat = old
        self.assertIn('12月20日 14:00 四教A201', text)
        self.assertEqual(len(captured), 1)
        payload = captured[0]
        self.assertEqual(payload['model'], schedule_agent.VISION_MODEL)
        blocks = payload['messages'][0]['content']
        image_blocks = [b for b in blocks if b.get('type') == 'image_url']
        self.assertEqual(len(image_blocks), 1)
        self.assertTrue(image_blocks[0]['image_url']['url'].startswith('data:image/png;base64,'))
        self.assertTrue(any('screenshot_01.png' in b.get('text', '') for b in blocks))

    def test_no_images_means_no_vision_request(self):
        tmp = Path(tempfile.mkdtemp())
        logs = tmp / 'logs'
        (logs / 'qq' / 'chat_01').mkdir(parents=True)
        old = schedule_agent._post_chat
        schedule_agent._post_chat = lambda *a, **k: (_ for _ in ()).throw(
            AssertionError('no image should not call the vision model'))
        try:
            self.assertEqual(schedule_agent.recognize_chat_images('test-key', logs), '')
        finally:
            schedule_agent._post_chat = old

    def test_ai_analysis_merges_image_text_into_the_extraction_prompt(self):
        logs = self._logs_with_image()
        directory = logs / 'qq' / 'chat_01'
        chat = directory
        names = [
            'APP_SUPPORT', 'REPORT_JSON', 'REPORT_MD', 'read_key',
            'ask_deepseek_all', 'ask_deepseek', 'calendar_events',
            'is_suppressed', 'now_local', 'infer_relative_pending',
            'extra_explicit_deadlines', 'apply_when_in_class',
            'promote_pending_exams', 'recognize_chat_images',
        ]
        old = {name: getattr(schedule_agent, name) for name in names}
        old_config = schedule_config.CONFIG
        sent = []
        schedule_agent.APP_SUPPORT = tmp_support = Path(tempfile.mkdtemp())
        schedule_agent.REPORT_JSON = tmp_support / 'report.json'
        schedule_agent.REPORT_MD = tmp_support / 'report.md'
        schedule_agent.read_key = lambda: 'test-key'
        schedule_agent.recognize_chat_images = lambda key, logs: '图片上写着：12月20日 14:00 考试'
        schedule_agent.ask_deepseek_all = lambda key, text, course_text='': (
            sent.append(text) or {'events': [], 'pending': []})
        schedule_agent.ask_deepseek = lambda *a, **k: {'events': [], 'pending': []}
        schedule_agent.calendar_events = lambda a, b: []
        schedule_agent.is_suppressed = lambda *a, **k: False
        schedule_agent.now_local = lambda: dt.datetime(2026, 12, 6, 12, 0)
        schedule_agent.infer_relative_pending = lambda *a, **k: ([], [])
        schedule_agent.extra_explicit_deadlines = lambda *a, **k: []
        schedule_agent.apply_when_in_class = lambda e, p, a, n: (e, p, [])
        schedule_agent.promote_pending_exams = lambda *a, **k: ([], [])
        schedule_config.CONFIG = tmp_support / 'schedule_category_settings.json'
        schedule_config.reload()
        argv = sys.argv
        sys.argv = ['schedule_agent.py', '--logs', str(logs), '--no-write', '--ai-analysis']
        try:
            schedule_agent.main()
        finally:
            sys.argv = argv
            for name, value in old.items():
                setattr(schedule_agent, name, value)
            schedule_config.CONFIG = old_config
            schedule_config.reload()
        self.assertIn('图片消息（AI 识图）', sent[0])
        self.assertIn('12月20日 14:00', sent[0])


class ExportAIAnalysisTest(unittest.TestCase):
    def setUp(self):
        self.old_ai_analysis = export_chats.AI_ANALYSIS
        self.old_keywords = list(export_chats.SKIP_KEYWORDS)

    def tearDown(self):
        export_chats.AI_ANALYSIS = self.old_ai_analysis
        export_chats.SKIP_KEYWORDS = self.old_keywords

    def test_builtin_qq_grade_skip_is_disabled(self):
        export_chats.SKIP_KEYWORDS = []
        export_chats.AI_ANALYSIS = False
        self.assertTrue(export_chats.should_skip_chat('qq', '生科2601年级交流群'))
        export_chats.AI_ANALYSIS = True
        self.assertFalse(export_chats.should_skip_chat('qq', '生科2601年级交流群'))

    def test_user_keywords_still_apply(self):
        export_chats.SKIP_KEYWORDS = ['年级交流群']
        export_chats.AI_ANALYSIS = True
        self.assertTrue(export_chats.should_skip_chat('qq', '生科2601年级交流群'))

    def test_wecom_service_entries_still_skipped(self):
        export_chats.SKIP_KEYWORDS = []
        export_chats.AI_ANALYSIS = True
        self.assertTrue(export_chats.should_skip_chat('wecom', '日程'))


class AIAnalysisFlowTest(unittest.TestCase):
    def test_all_chats_go_to_ai_and_local_rules_are_skipped(self):
        tmp = Path(tempfile.mkdtemp())
        logs = tmp / 'logs'
        chat = logs / 'qq' / 'chat_01'
        chat.mkdir(parents=True)
        transcript = '七点记得去开心理班会\n【高等数学】12月8日 20:00 截止\n'
        (chat / 'transcript.txt').write_text(transcript, encoding='utf-8')
        (chat / 'meta.json').write_text(
            json.dumps({'last_activity': '2026-12-06T09:00:00'}), encoding='utf-8')

        names = [
            'APP_SUPPORT', 'REPORT_JSON', 'REPORT_MD', 'read_key',
            'ask_deepseek_all', 'ask_deepseek', 'calendar_events',
            'is_suppressed', 'now_local', 'infer_relative_pending',
            'extra_explicit_deadlines', 'apply_when_in_class',
            'promote_pending_exams',
        ]
        old = {name: getattr(schedule_agent, name) for name in names}
        old_config_path = schedule_config.CONFIG
        sent = []

        def fail_local(*args, **kwargs):
            raise AssertionError('AI分析模式不应调用本机规则')

        schedule_agent.APP_SUPPORT = tmp
        schedule_agent.REPORT_JSON = tmp / 'report.json'
        schedule_agent.REPORT_MD = tmp / 'report.md'
        schedule_agent.read_key = lambda: 'test-key'
        schedule_agent.ask_deepseek_all = lambda key, text, course_text='': (
            sent.append(text) or {'events': [], 'pending': []})
        schedule_agent.ask_deepseek = lambda *args, **kwargs: {'events': [], 'pending': []}
        schedule_agent.calendar_events = lambda a, b: []
        schedule_agent.is_suppressed = lambda *args, **kwargs: False
        schedule_agent.now_local = lambda: dt.datetime(2026, 12, 6, 12, 0)
        schedule_agent.infer_relative_pending = fail_local
        schedule_agent.extra_explicit_deadlines = fail_local
        schedule_agent.apply_when_in_class = fail_local
        schedule_agent.promote_pending_exams = fail_local
        schedule_config.CONFIG = tmp / 'schedule_category_settings.json'
        schedule_config.reload()

        argv = sys.argv
        sys.argv = ['schedule_agent.py', '--logs', str(logs), '--no-write', '--ai-analysis']
        try:
            schedule_agent.main()
        finally:
            sys.argv = argv
            for name, value in old.items():
                setattr(schedule_agent, name, value)
            schedule_config.CONFIG = old_config_path
            schedule_config.reload()

        self.assertEqual(len(sent), 1)
        self.assertIn('七点记得去开心理班会', sent[0])
        self.assertIn('12月8日 20:00 截止', sent[0])
        report = json.loads((tmp / 'report.json').read_text(encoding='utf-8'))
        self.assertEqual(report['created'], [])
        self.assertEqual(report['pending'], [])


if __name__ == '__main__':
    unittest.main()
