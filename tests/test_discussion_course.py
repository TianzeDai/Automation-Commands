#!/usr/bin/env python3
"""Discussion helper derives the forum URL from the selected course URL."""
import importlib.util
import sys
import unittest
from pathlib import Path

AGENT = Path(__file__).resolve().parents[1] / 'Scripts' / 'Engine' / 'discussion_agent.py'
spec = importlib.util.spec_from_file_location('discussion_agent', AGENT)
discussion_agent = importlib.util.module_from_spec(spec)
sys.modules['discussion_agent'] = discussion_agent
spec.loader.exec_module(discussion_agent)


class CourseContextTest(unittest.TestCase):
    def test_new_learn_page_keeps_term_id(self):
        context = discussion_agent.course_context(
            'https://www.icourse163.org/mooc/learn/EXAMPLE-1000000001/content?tid=1487821449',
            '测试课程')
        self.assertEqual(context['name'], '测试课程')
        self.assertEqual(
            context['forum'],
            'https://www.icourse163.org/mooc/learn/EXAMPLE-1000000001/forum?tid=1487821449')
        self.assertEqual(
            context['prefix'],
            'https://www.icourse163.org/mooc/learn/EXAMPLE-1000000001/')

    def test_legacy_learn_page_without_term_id(self):
        context = discussion_agent.course_context(
            'https://www.icourse163.org/learn/EXAMPLE-1000000002', '')
        self.assertEqual(context['name'], '中国大学MOOC课程')
        self.assertEqual(
            context['forum'],
            'https://www.icourse163.org/learn/EXAMPLE-1000000002/forum')

    def test_rejects_non_learn_page(self):
        with self.assertRaises(RuntimeError):
            discussion_agent.course_context('https://www.icourse163.org/course/EXAMPLE-1')


if __name__ == '__main__':
    unittest.main()
