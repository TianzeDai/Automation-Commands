#!/usr/bin/env python3
"""整理已有聊天记录时，按所选的微信 / QQ / 企业微信筛选来源。"""
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
for _script_dir in ('Shared', 'Schedule', 'CourseImport'):
    sys.path.insert(0, str(SCRIPTS / _script_dir))

import schedule_agent  # noqa: E402


class ChatAppFilterTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)
        for app in ('wechat', 'qq', 'wecom'):
            chat = self.tmp / app / 'chat_01'
            (chat / 'images').mkdir(parents=True)
            (chat / 'transcript.txt').write_text(f'{app} message', encoding='utf-8')
            (chat / 'images' / 'shot.png').write_bytes(b'png')

    def test_only_selected_apps_are_loaded(self):
        text, sources = schedule_agent.load_transcript(self.tmp, ['wechat', 'wecom'])
        self.assertIn('wechat message', text)
        self.assertIn('wecom message', text)
        self.assertNotIn('qq message', text)
        self.assertEqual(len(sources), 2)
        self.assertTrue(all(s.startswith(('wechat/', 'wecom/')) for s in sources))

    def test_no_filter_keeps_all_sources(self):
        text, sources = schedule_agent.load_transcript(self.tmp)
        self.assertIn('qq message', text)
        self.assertEqual(len(sources), 3)

    def test_string_filter_is_normalized(self):
        self.assertEqual(schedule_agent._allowed_apps(' WECHAT, qq '), {'wechat', 'qq'})
        self.assertIsNone(schedule_agent._allowed_apps(''))
        _, sources = schedule_agent.load_transcript(self.tmp, 'WECHAT,qq')
        self.assertEqual(len(sources), 2)

    def test_screenshots_follow_the_same_filter(self):
        paths = schedule_agent.chat_screenshot_paths(self.tmp, ['qq'])
        self.assertEqual(len(paths), 1)
        self.assertEqual(paths[0].relative_to(self.tmp).parts[0], 'qq')
        self.assertEqual(len(schedule_agent.chat_screenshot_paths(self.tmp)), 3)


if __name__ == '__main__':
    unittest.main()
