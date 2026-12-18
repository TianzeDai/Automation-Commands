#!/usr/bin/env python3
"""Prompts shared by the schedule extraction and AI lookup tools.

The prompts now carry an explicit campus time-language glossary and a short
reasoning procedure.  "当堂/随堂" is defined as the start of the matching
class, and the model is given the real course timetable as context instead of
being allowed to fall back to a 20:00 default.
"""
import datetime as dt
import json
import re

WEEKDAY_CN = '一二三四五六日'


def parse_json_loose(raw):
    """Parse a model reply that may be wrapped in ```json or carry prose."""
    text = (raw or '').strip()
    text = re.sub(r'^```(?:json)?\s*', '', text)
    text = re.sub(r'\s*```$', '', text)
    try:
        return json.loads(text)
    except Exception:
        pass
    start = text.find('{')
    if start < 0:
        raise ValueError('回复中没有 JSON')
    depth = 0
    in_string = False
    escaped = False
    for i in range(start, len(text)):
        ch = text[i]
        if in_string:
            if escaped:
                escaped = False
            elif ch == '\\':
                escaped = True
            elif ch == '"':
                in_string = False
            continue
        if ch == '"':
            in_string = True
        elif ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
            if depth == 0:
                return json.loads(text[start:i + 1])
    raise ValueError('JSON 不完整')

SCHEMA = '''{"events":[{
 "title":"作业或活动内容（完整可辨认，不要带时间前缀）",
 "category":"课程与考试|作业|个人",
 "kind":"ddl|event",
 "start":"YYYY-MM-DDTHH:MM:SS 或空",
 "end":"YYYY-MM-DDTHH:MM:SS 或空",
 "deadline":"YYYY-MM-DDTHH:MM:SS 或空",
 "explicit_time":true/false,
 "time_word":"原文时间词，如 当堂/晚上/今晚/全天，或空",
 "time_basis":"一句话说明这个时间是怎么推出来的，必须引用原文",
 "anchor_course":"当堂类条目对应的课程名；其他留空",
 "hard_required":true/false/null,
 "voluntary":true/false,
 "location":"原文明确给出的地点，如 综合楼101、四教A201、线上/雨课堂；没有就留空",
 "source":"来源文件",
 "evidence":"原文关键句",
 "note":"备注"
}],"pending":[{
 "title":"...",
 "reason":"...",
 "start":"YYYY-MM-DDTHH:MM:SS 或空",
 "end":"YYYY-MM-DDTHH:MM:SS 或空",
 "source":"...",
 "evidence":"...",
 "location":"..."
}]}'''

GLOSSARY = '''【校园时间语汇规则，必须遵守】
1. 当堂 / 随堂 / 堂上 / 课上 / 课堂 / 上课时 / 当场 / 现场：指这门课“本次课堂开始”的时刻，不是当天默认 20:00，也不是消息发送时间。
   - “当堂提交 / 当堂交 / 随堂交”是单一时点：截止时刻 = 对应课程当天的上课开始时间，kind=ddl。
   - “随堂测验 / 当堂测试 / 当堂实验”是时间段：start=上课开始，end=下课时间，kind=event。
   - 必须先在“已知课程表”里找到同名课程当天的上课时间；找不到就放入 pending，reason 写明“当堂=课堂开始，但没有找到对应课程时间”，绝对不要猜 20:00。
2. 课前 / 上课前：课堂开始前；课后 / 下课后：课堂结束时刻；课间：课堂中间。
3. 当天 / 今天：消息发送日期；明天 / 明晚：+1 天；后天：+2 天；本周X / 下周X：按消息发送日期推算。
4. 早上/上午 06:00-11:59；中午 11:00-13:00；下午 13:00-17:59；傍晚 18:00-19:59；晚上/今晚 18:00-23:59；凌晨 00:00-05:59。
5. 只有明确的“截止/DDL/提交”且原文没有钟点、课程表也推不出时间时，才允许按当天 20:00；其他情况一律 pending。'''

REASONING = '''【推理步骤，逐条执行】
第1步：找出原文中每一条时间表达（日期 + 钟点 + 时间词），写进 time_basis。
第2步：判断形态。有开始和结束的活动=event；只有一个期限=ddl。考试、课程、讲座、会议、活动、面试是 event，不能写成 ddl。
第3步：遇到“当堂”类时间词，先在已知课程表里找课程名匹配的当天课程，取上课开始时间；写 anchor_course。
第4步：找不到锚点、日期不完整或无法确认是否硬性要求时，放入 pending，不猜。
第5步：只输出 JSON，不要 Markdown，不要解释。'''


def course_context(anchors, now=None, days=21, limit=70):
    """Render the real course timetable that the model may use as an anchor."""
    now = now or dt.datetime.now()
    horizon = now + dt.timedelta(days=days)
    rows = []
    for anchor in anchors or []:
        start = anchor.get('start')
        end = anchor.get('end')
        if not isinstance(start, dt.datetime) or not isinstance(end, dt.datetime):
            continue
        if start < now - dt.timedelta(days=1) or start > horizon:
            continue
        rows.append((start, end, anchor.get('summary', '')))
    rows.sort(key=lambda row: row[0])
    if not rows:
        return '【已知课程表】\n（当前日历里没有可用的课程时间；遇到“当堂”一律放入 pending，不要猜时间。）'
    lines = ['【已知课程表】（来自日历“课程与考试”，只能用于推断当堂/随堂的课堂时间）']
    for start, end, summary in rows[:limit]:
        lines.append('- %s 周%s %s-%s %s' % (
            start.strftime('%Y-%m-%d'), WEEKDAY_CN[start.weekday()],
            start.strftime('%H:%M'), end.strftime('%H:%M'), summary))
    if len(rows) > limit:
        lines.append('- …其余课程未列出')
    lines.append('找不到与条目匹配的课程时，不得猜测“当堂”的时间。')
    return '\n'.join(lines)


def extraction_prompt(now, course_text, text):
    header = (
        '你是严谨的校园日程推理助手，只依据下面 24 小时聊天 OCR 文本和图片识图文本提取明确日程。\n'
        '当前时间：%s\n\n%s\n\n%s\n\n%s\n\n'
        '分类规则：\n'
        '1. 课程、考试、学校/学院硬性规定的教学活动 -> “课程与考试”。\n'
        '2. 作业、实验报告、DDL -> “作业”。\n'
        '3. 其他个人安排 -> “个人”。\n'
        '4. 需要报名且不是学校硬性要求参加的活动（宣讲会、交流会、分享会、招聘宣讲、社团招新、自愿讲座/比赛）一律忽略。\n'
        '5. 拿不准是否硬性要求，或时间不明确，放入 pending，不要猜。\n'
        '6. 结业/完结类考试要创建到“课程与考试”日历，但绝对不能代做或提交。考试即使只有日期、没有具体钟点，也要放入 events；start 用当天00:00，end 用当天23:59，explicit_time=false。\n'
        '7. 只处理文本里明确出现的日期/时间；“当堂”类时间词按上面的语汇规则处理，不算编造。\n'
        '8. 聊天消息只写“七点”等没有日期的时间时，按该消息发送日期；如果消息发送时间在早上 07:00 之后且该钟点已过，按当天晚上对应时刻。心理班会、会议、活动等普通安排用 event，绝对不能用 ddl。\n'
        '9. location 只抄原文明确出现的地点（楼栋+房间、场馆、线上平台），不要根据课程名或常识猜测；原文没有地点就留空。\n'
        '10. 标注为“图片消息（AI 识图）”的内容也是聊天原文，图片上的日期、时间、地点、报名方式等必须一起分析；看不清的内容不要猜测。\n'
        '11. 放入 pending 的条目如果原文已经给出明确日期和钟点（含“本周三晚 18:40”“12月17日16:00截止”这类写法），也要把推算出的 start/end 填进 pending；单一时点 start=end，时间段填开始和结束。只有日期或只有钟点、或两者都没有时才留空，绝不为了填时间而猜。\n\n'
        '输出严格 JSON：\n%s\n\n没有明确日程就返回空数组。不要输出 Markdown，不要解释。'
    ) % (now.strftime('%Y-%m-%d %H:%M'), GLOSSARY, REASONING, course_text, SCHEMA)
    return header + '\n\n聊天文本：\n' + text


def lookup_prompt(now, item, course_text, text):
    message_time = (item or {}).get("message_time") or "原文未提供，按当前时间推算"
    header = (
        '你是日程“再审核”助手。只依据提供的原始聊天 OCR 文本、已知课程表和日程条目推理，不猜测、不编造。\n'
        '当前时间：%s\n原聊天消息时间：%s\n\n%s\n\n%s\n\n%s\n\n'
        '任务要求：\n'
        '- 条目里已有的 start/end/location 可能来自上一轮，可能不完整或已过期；先重新核对，原文有更明确的信息就以原文为准。\n'
        '- 日期的相对词（今天/明天/后天/本周三/下周三/今晚）以“原聊天消息时间”为基准；只有没有消息时间时才用当前时间。不要因为待确认原因而丢掉原文已经写明的日期和钟点。\n'
        '- 先判断任务形态：有开始和结束的活动=event；只有一个期限=ddl。\n'
        '- event 必须同时给出 start 和 end；原文只写了开始时刻时，end 可以按 start+2 小时给出，并在 time_basis 说明“原文未写结束时间”；只有单一时点、没有结束时间且不是活动时，用 kind=ddl、deadline=该时刻。\n'
        '- ddl 的 deadline 和 end 都填截止时刻，start 留空。\n'
        '- 如果条目说的是“当堂 / 随堂 / 课上 / 现场”，时间就是对应课程当天的上课开始时间；提交类 kind=ddl，deadline=上课开始；测验/实验类 kind=event，start=上课开始、end=下课。\n'
        '- 已知课程表里找不到对应课程时，不要给 20:00 之类的默认值，resolved=false，并在 direction 里说明需要人工确认课堂时间。\n'
        '- 在原文中寻找明确日期和钟点；能找到就返回 resolved=true，并给出 start/end（时间段）或 deadline（单一时点）。找不到新时间就留空，不要清空条目里已有的时间。只写日期、不写钟点也算没找到完整时间（除非该日程本身就是全天）。\n'
        '- 同时复核地点：原文明确写了地点（楼栋+房间、场馆、线上平台）就放进 location，尽量连房间号一起抄全；没有就留空，不要猜，不要把群名、文件名、时间、人数、楼名碎片当地点，也不要删除条目里已有的地点。\n'
        '- 提取“详细要求”：逐条列出原文对这个日程的执行要求，例如要做哪几项、提交什么、在哪个平台、是否签到、考试/实验模式、格式、材料、参加对象等。只抄原文，不要编造；没有就返回空数组。\n'
        '- 只使用已经导出的聊天记录进行分析，绝对不要打开或操作任何聊天 App。\n'
        '- app 只能是 wechat、qq、wecom 或 none。\n\n'
        '只输出严格 JSON，不要 Markdown：\n'
        '{"resolved":true/false,"kind":"event|ddl","start":"YYYY-MM-DDTHH:MM:SS或空","end":"YYYY-MM-DDTHH:MM:SS或空","deadline":"YYYY-MM-DDTHH:MM:SS或空","anchor_course":"当堂对应课程或空","location":"原文明确给出的地点或空","requirements":["详细要求1","详细要求2"],"time_basis":"一句依据，必须引用原文时间词","app":"wechat|qq|wecom|none","web_url":"需要查看的网页URL或空","keywords":["搜索关键词"],"direction":"给用户看的一句话查找方向","note":"一句依据"}\n\n'
        '日程条目：\n%s'
    ) % (now.strftime('%Y-%m-%d %H:%M'), message_time, GLOSSARY, REASONING, course_text,
         json.dumps(item, ensure_ascii=False))
    return header + '\n\n原始聊天：\n' + text
