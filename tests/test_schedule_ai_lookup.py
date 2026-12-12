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


if __name__ == '__main__':
    unittest.main()
