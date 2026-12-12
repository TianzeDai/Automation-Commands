#!/usr/bin/env python3
"""Usage ledger: append one line per call and ignore unusable responses."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule', 'CourseImport'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import ai_usage  # noqa: E402


class AIUsageTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.old_dir, self.old_ledger = ai_usage.DATA_DIR, ai_usage.LEDGER
        ai_usage.DATA_DIR = self.tmp
        ai_usage.LEDGER = self.tmp / 'ai_usage.jsonl'

    def tearDown(self):
        ai_usage.DATA_DIR, ai_usage.LEDGER = self.old_dir, self.old_ledger

    def test_records_usage_and_skips_empty(self):
        ai_usage.record_usage('schedule', {'prompt_tokens': 120, 'completion_tokens': 30,
                                           'total_tokens': 150,
                                           'prompt_cache_hit_tokens': 20,
                                           'prompt_cache_miss_tokens': 100})
        ai_usage.record_usage('lookup', {'prompt_tokens': '5', 'completion_tokens': 1})
        ai_usage.record_usage('discussion', None)
        ai_usage.record_usage('discussion', {})
        lines = (self.tmp / 'ai_usage.jsonl').read_text(encoding='utf-8').splitlines()
        self.assertEqual(len(lines), 2)
        first = json.loads(lines[0])
        self.assertEqual(first['source'], 'schedule')
        self.assertEqual(first['total_tokens'], 150)
        self.assertEqual(first['cache_hit_tokens'], 20)
        self.assertEqual(first['cache_miss_tokens'], 100)
        self.assertEqual(first['model'], 'deepseek-chat')
        second = json.loads(lines[1])
        self.assertEqual(second['total_tokens'], 6)
        self.assertEqual(second['cache_miss_tokens'], 5)


if __name__ == '__main__':
    unittest.main()
