"""Calendar event notes: user-visible text and linkage metadata.

The notes field is for people.  Detailed requirements and the original chat
excerpt are the only things worth showing there.  Internal linkage IDs
(fingerprints, course/exam ownership) live in the event's URL field instead,
so the note stays readable while dedupe/update logic still has a stable key.

The helpers in this module are shared by the schedule extractor, the
confirmation/editor and the course importer.  They are also used by the
one-time legacy-note migration.
"""
from __future__ import annotations

import re
from urllib.parse import quote, unquote

META_SCHEME = "automationcommands-meta://"
SCHEDULE_URL_PREFIX = META_SCHEME + "schedule/"
COURSE_URL = META_SCHEME + "course"
EXAM_URL = META_SCHEME + "exam"

_FINGERPRINT_RE = re.compile(r"DSH-NIGHTLY:[A-Za-z0-9._-]+")
_MANUAL_FINGERPRINT_RE = re.compile(r"DSH-MANUAL:[A-Za-z0-9._-]+")
_METADATA_PREFIXES = (
    "来源：", "来源:", "提醒：", "提醒:", "地点：", "地点:", "时间：", "时间:",
    "DDL：", "DDL:", "已过提醒", "按类别提醒设置", "用户确认后写入",
    "截止：", "截止:", "旧格式迁移：", "当堂=课堂开始", "DSH-NIGHTLY:",
)


def schedule_url(fingerprint: str) -> str:
    """Store a schedule fingerprint in the event URL, never in the notes."""
    return SCHEDULE_URL_PREFIX + quote((fingerprint or "").strip(), safe="")


def fingerprint_from_url(url: str) -> str:
    value = (url or "").strip()
    if not value.startswith(SCHEDULE_URL_PREFIX):
        return ""
    return unquote(value[len(SCHEDULE_URL_PREFIX):]).strip()


def fingerprint_from_notes(notes: str) -> str:
    m = _FINGERPRINT_RE.search(notes or "")
    return m.group(0) if m else ""


def is_course_url(url: str) -> bool:
    return (url or "").strip() == COURSE_URL


def is_exam_url(url: str) -> bool:
    return (url or "").strip() == EXAM_URL


def looks_like_file_source(source: str) -> bool:
    """True for transcript paths such as qq/chat_02/transcript.txt."""
    s = (source or "").strip()
    if not s:
        return True
    if s.endswith((".txt", ".json", ".md", ".log")):
        return True
    return bool(re.search(r"(?:^|/)(?:chat_\d+|transcript(?:_full)?)\b", s))


def _strip_metadata(text: str) -> str:
    return _FINGERPRINT_RE.sub("", text or "").strip()


def _requirement_lines(value) -> list[str]:
    if value is None:
        return []
    if isinstance(value, str):
        items = value.splitlines()
    else:
        items = list(value)
    result = []
    seen = set()
    for item in items:
        text = re.sub(r"^[•\-]\s*", "", str(item).strip())
        if text and text not in seen:
            seen.add(text)
            result.append(text)
    return result


def clean_notes(requirements=None, evidence: str = "") -> str:
    """Only 详细要求 and 原文出处; everything else belongs elsewhere."""
    reqs = _requirement_lines(requirements)
    ev = _strip_metadata(evidence)
    parts: list[str] = []
    if reqs:
        parts.append("详细要求：")
        parts.extend("• " + line for line in reqs)
    if ev:
        parts.append("原文出处：")
        parts.append(ev)
    return "\n".join(parts).strip()


def _is_metadata_line(line: str) -> bool:
    stripped = line.strip()
    return any(stripped.startswith(prefix) for prefix in _METADATA_PREFIXES)


def parse_notes(notes: str) -> tuple[list[str], str]:
    """Read requirements + original excerpt from clean or legacy notes."""
    reqs: list[str] = []
    evidence = ""
    fallback_source = ""
    lines = (notes or "").splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        text = line.strip()
        if text.startswith("详细要求（原文）") or text.startswith("详细要求(原文)"):
            i += 1
            block: list[str] = []
            while i < len(lines):
                t = lines[i].strip()
                if _is_metadata_line(t):
                    break
                if t:
                    block.append(t)
                i += 1
            if block and not evidence:
                evidence = "\n".join(block).strip()
            continue
        if text.startswith("详细要求：") or text.startswith("详细要求:"):
            i += 1
            while i < len(lines):
                t = lines[i].strip()
                if t.startswith("•") or t.startswith("-"):
                    subject = re.sub(r"^[•\-]\s*", "", t).strip()
                    if subject:
                        reqs.append(subject)
                    i += 1
                    continue
                if not t:
                    i += 1
                    continue
                break
            continue
        if text.startswith("原文出处"):
            i += 1
            block = []
            while i < len(lines):
                t = lines[i].strip()
                if _is_metadata_line(t) or t.startswith("详细要求"):
                    break
                block.append(lines[i].rstrip())
                i += 1
            value = "\n".join(block).strip()
            if value and not evidence:
                evidence = value
            continue
        if text.startswith("原文：") or text.startswith("原文:"):
            value = re.split(r"[:：]", line, maxsplit=1)[-1].strip()
            if value and not evidence:
                evidence = _strip_metadata(value)
            i += 1
            continue
        if text.startswith("来源：") or text.startswith("来源:"):
            value = re.split(r"[:：]", line, maxsplit=1)[-1].strip()
            if value and not fallback_source:
                fallback_source = _strip_metadata(value)
            i += 1
            continue
        i += 1
    if not evidence and fallback_source and not looks_like_file_source(fallback_source):
        evidence = fallback_source
    if not evidence and not fallback_source:
        # Older chat notes often put the content before an inline “来源：”
        # instead of using a dedicated 原文 line.
        m = re.search(r"\s*来源[：:]\s*", notes or "")
        if m and m.start() > 0:
            prefix = (notes or "")[:m.start()].strip()
            if prefix:
                evidence = _strip_metadata(prefix)
    return _requirement_lines(reqs), _strip_metadata(evidence)


def clean_legacy_notes(notes: str) -> str:
    reqs, evidence = parse_notes(notes)
    return clean_notes(reqs, evidence)


def clean_exam_notes(notes: str) -> str:
    """Exam imports used to store seat/teacher/course-code/source metadata.

    Those are not requirements or chat originals, so legacy exam notes clear.
    If the in-app re-review later added structured 详细要求/原文出处 sections,
    those are kept.
    """
    text = notes or ""
    if not any(marker in text for marker in ("详细要求", "原文：", "原文:", "原文出处")):
        return ""
    return clean_legacy_notes(text)


def clean_manual_notes(notes: str) -> str:
    """Older manually-marked events kept their whole description inline.

    Drop the linkage marker, the PDF/source tail and the app-generated
    duration/seat-number sentences, but keep the useful exam logistics.
    """
    text = _MANUAL_FINGERPRINT_RE.sub("", notes or "")
    text = re.split(r"\s*来源[：:]", text, maxsplit=1)[0]
    text = re.sub(r"准考证号[：:][^。]*。?", "", text)
    text = re.sub(r"测试时长未公布[^。]*。?", "", text)
    text = re.sub(r"\s+", " ", text).strip()
    return clean_notes([], text) if text else ""


def merge_notes(existing: str, requirements=None, evidence: str = "") -> str:
    """Keep reviewed requirements/original when a later extraction updates.

    The initial extraction schema has no requirements array, so an update must
    not silently wipe the bullets added by a previous “再审核”.
    """
    old_reqs, old_evidence = parse_notes(existing)
    reqs = _requirement_lines(requirements) or old_reqs
    ev = _strip_metadata(evidence) or old_evidence
    return clean_notes(reqs, ev)
