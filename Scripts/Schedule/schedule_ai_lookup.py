#!/usr/bin/env python3
"""Use the user's DeepSeek key to re-review a schedule item.

The same prompt resolves a missing time, rechecks an existing one, finds an
explicit location and extracts the detailed requirements from the original
chat.  ``--recheck`` also covers the 报名类活动 rows in ``skipped``; the nightly
path keeps its old behaviour of only looking at pending items without a clock
time.

This is deliberately read-only with respect to chats: it reads already-exported
transcripts and may use the hidden in-app WebKit service for a web page. It
never opens or operates a chat app in the foreground.
"""
import argparse
import datetime as dt
import json
import re
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path

from schedule_prompt import course_context, lookup_prompt, parse_json_loose
try:
    from ai_usage import record_usage
except ImportError:  # 缺少用量模块时不影响再审核本身
    def record_usage(*args, **kwargs):
        return None
from schedule_rules import (
    clean_location, course_anchor_events, extract_location, is_during_class,
    normalize_requirements, resolve_class_time, should_anchor_to_class,
    strip_schedule_prefix,
)

ROOT = Path(__file__).resolve().parent
HOME = Path.home()
KEYCHAIN_SERVICE = "com.automationcommands.deepseek"
APP_NAMES = {"wechat": "微信", "qq": "QQ", "wecom": "企业微信"}


def read_key():
    p = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
                       capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else ""


def parse_dt(value):
    if not value:
        return None
    text = str(value).strip().replace("Z", "")
    for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M",
                "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M"):
        try:
            return dt.datetime.strptime(text, fmt)
        except Exception:
            pass
    try:
        return dt.datetime.fromisoformat(text)
    except Exception:
        return None


def coerce_time(value, item, logs, now):
    """Parse an AI timestamp, including a Chinese date/clock expression."""
    parsed = parse_dt(value)
    if parsed:
        return parsed
    text = str(value or "").strip()
    if not text:
        return None
    try:
        from schedule_agent import resolve_pending_times
        probe = {"title": "", "evidence": text,
                 "source": item.get("source", "")}
        resolve_pending_times([probe], logs, now)
        return parse_dt(probe.get("start"))
    except Exception:
        return None


def normalize_result_times(item, result, logs, now):
    """Make every time the model returned a board-ready ISO string."""
    for key in ("start", "end", "deadline"):
        value = result.get(key)
        if not value:
            continue
        parsed = coerce_time(value, item, logs, now)
        result[key] = iso(parsed) if parsed else ""


def item_message_time(item, logs, now):
    """Timestamp of the chat message, used for “明天/本周三” in the prompt."""
    try:
        from schedule_agent import _pending_anchor_datetime
        return iso(_pending_anchor_datetime(logs, item, now))
    except Exception:
        return ""


def has_specific_time(item):
    for key in ("start", "end"):
        d = parse_dt(item.get(key))
        if d and (d.hour != 0 or d.minute != 0):
            return True
    return False


def read_source(logs, source):
    if not source or logs is None:
        return ""
    p = logs / source
    try:
        return p.read_text(encoding="utf-8", errors="ignore")
    except Exception:
        return ""


def read_all_transcripts(logs):
    if logs is None:
        return ""
    parts = []
    for p in sorted(logs.glob("*/chat_*/transcript*.txt")):
        try:
            t = p.read_text(encoding="utf-8", errors="ignore").strip()
        except Exception:
            continue
        if not t:
            continue
        rel = p.relative_to(logs)
        parts.append(f"\n===== {rel} =====\n{t}")
    return "\n".join(parts)[:140000]


def _post_chat(key, payload):
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        "https://api.deepseek.com/chat/completions", data=body,
        headers={"Content-Type": "application/json", "Authorization": "Bearer " + key}
    )
    with urllib.request.urlopen(req, timeout=150) as r:
        data = json.load(r)
    record_usage("lookup", data.get("usage"),
                 data.get("model") or payload.get("model", "deepseek-chat"))
    return data


def ask_ai(key, item, text, course_text=""):
    prompt = lookup_prompt(dt.datetime.now(), item, course_text, text)
    payload = {
        "model": "deepseek-chat",
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": 1600,
        "temperature": 0,
        "response_format": {"type": "json_object"}
    }
    try:
        data = _post_chat(key, payload)
    except urllib.error.HTTPError as exc:
        if exc.code != 400:
            raise
        payload.pop("response_format", None)
        data = _post_chat(key, payload)
    raw = data["choices"][0]["message"]["content"].strip()
    raw = re.sub(r"^```(?:json)?\s*", "", raw)
    raw = re.sub(r"\s*```$", "", raw)
    return parse_json_loose(raw)


def infer_app(result, text):
    app = (result.get("app") or "").lower()
    if app in APP_NAMES:
        return app
    if "企业微信" in text:
        return "wecom"
    if "QQ" in text or "qq" in text:
        return "qq"
    if "微信" in text:
        return "wechat"
    return ""


def default_direction(item, result, app):
    direction = (result.get("direction") or "").strip()
    if direction:
        return direction
    kw = "、".join(str(x) for x in (result.get("keywords") or []) if str(x).strip())
    if app in APP_NAMES:
        return "去%s查找%s" % (APP_NAMES[app], kw or item.get("title", "相关聊天"))
    return "请人工查看原始聊天记录，确认具体时间"


def iso(d):
    return d.strftime("%Y-%m-%dT%H:%M:%S")


def read_calendar_events(start, end):
    p = subprocess.run(["osascript", str(ROOT / "applescript/cal_list.applescript"), iso(start), iso(end)],
                       capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout).strip())
    rows = []
    for rec in p.stdout.split("\x1e"):
        f = rec.strip("\n").split("\x1f")
        if len(f) >= 6:
            rows.append({"calendar": f[0], "uid": f[1], "summary": f[2],
                         "start": f[3], "end": f[4], "description": f[5]})
    return rows


def course_anchors(now):
    try:
        rows = read_calendar_events(now - dt.timedelta(days=1), now + dt.timedelta(days=21))
    except Exception:
        return []
    return course_anchor_events(rows)


def apply_class_anchor(item, anchors, now):
    """Deterministically resolve 当堂/随堂 to the matching class start."""
    title = item.get("title") or ""
    evidence = (item.get("evidence") or "") + " " + (item.get("reason") or "")
    content = strip_schedule_prefix(title)
    if not item.get("location"):
        item["location"] = clean_location(extract_location(title, evidence))
    if not anchors or not is_during_class(content + " " + evidence):
        return False
    if not should_anchor_to_class(content, evidence):
        return False
    day = None
    for key in ("start", "end"):
        parsed = parse_dt(item.get(key))
        if parsed:
            day = parsed.date()
            break
    day = day or now.date()
    rule = resolve_class_time(content, evidence, day, anchors, now)
    if not rule or rule["start"] <= now:
        return False
    if rule["kind"] == "ddl":
        item["start"] = ""
        item["end"] = iso(rule["start"])
        item["ai_note"] = "“当堂”=课堂开始：%s（%s 起），按截止处理" % (
            rule.get("course", ""), rule["start"].strftime("%m-%d %H:%M"))
    else:
        item["start"] = iso(rule["start"])
        item["end"] = iso(rule["end"])
        item["ai_note"] = "“当堂”=课堂开始：%s（%s 起）" % (
            rule.get("course", ""), rule["start"].strftime("%m-%d %H:%M"))
    item["ai_resolved"] = True
    item.pop("ai_direction", None)
    return True


def apply_review_extras(item, result):
    """Apply the location and detailed requirements from one review reply.

    These two fields are useful even when the time is still unresolved, so
    they must not sit behind ``apply_resolution``'s ``resolved`` return value.
    """
    if not isinstance(result, dict):
        return False
    changed = False
    location = clean_location(result.get("location"))
    if not location:
        # The model sometimes returns only the quote; keep the deterministic
        # campus-place extraction as a fallback instead of dropping the place.
        location = clean_location(extract_location(
            item.get("title", ""), item.get("evidence", ""), item.get("reason", "")))
    if location and location != item.get("location"):
        item["location"] = location
        changed = True
    requirements = normalize_requirements(
        result.get("requirements") or result.get("requirement"))
    if requirements and requirements != item.get("requirements"):
        item["requirements"] = requirements
        changed = True
    return changed


def _set_resolved_time(item, start, end, note):
    item["start"] = iso(start) if start else ""
    item["end"] = iso(end) if end else ""
    item["ai_note"] = note
    item["ai_resolved"] = True
    item.pop("ai_direction", None)
    return True


def apply_resolution(item, result):
    apply_review_extras(item, result)
    kind = (result.get("kind") or "event").lower()
    start = parse_dt(result.get("start"))
    end = parse_dt(result.get("end"))
    deadline = parse_dt(result.get("deadline"))
    if kind == "ddl":
        point = deadline or end or start
        if point:
            if point.hour == 0 and point.minute == 0:
                # Date-only deadline: let the deterministic parser take the
                # clock from the original chat instead of showing midnight.
                # Keep the date (at 00:00) so a missing clock cannot lose
                # the day and fall back to tomorrow; the deterministic parser
                # replaces the clock when the original text has one.
                item["start"] = iso(point)
                item["end"] = ""
                item["ai_note"] = "AI 只找到截止日期，钟点按原文继续核对"
                item["ai_resolved"] = True
                item.pop("ai_direction", None)
                return True
            return _set_resolved_time(item, None, point,
                                      "AI 已从原始聊天记录找到截止时间")
        return False
    # An event with only one side is still useful: keep the known moment and
    # give the board a sane, editable counterpart instead of discarding it.
    if start is None and end is not None:
        return _set_resolved_time(item, None, end,
                                  "AI 只找到结束/截止时刻，已按单一时点预填")
    if start is None and deadline is not None:
        start = deadline
    if start is None:
        return False
    note = "AI 已从原始聊天记录找到开始和结束时间"
    if end is None:
        if start.hour == 0 and start.minute == 0:
            # The model only resolved the date.  Keep it for the board but let
            # the deterministic parser take the clock from the original chat
            # instead of inventing a 00:00–02:00 block.
            item["start"] = iso(start)
            item["end"] = ""
            item["ai_note"] = "AI 只找到日期，钟点按原文继续核对"
            item["ai_resolved"] = True
            item.pop("ai_direction", None)
            return True
        end = start + dt.timedelta(hours=2)
        note = "AI 只找到开始时间，结束时间按 2 小时预填，可修改"
    elif end < start:
        end = start + dt.timedelta(hours=2)
        note = "AI 给出的结束时间早于开始时间，已按 2 小时预填，可修改"
    elif end - start <= dt.timedelta(minutes=1):
        end = start
        note = "AI 从原始聊天记录找到单一时点"
    return _set_resolved_time(item, start, end, note)


def deterministic_time_fill(item, logs, now):
    """Last resort: resolve the date/clock written in the original chat.

    The model can miss a perfectly explicit “本周三晚 18:40”; the same parser
    used for 待确认 rows then fills the time so the board still opens on it.
    """
    if has_specific_time(item):
        return False
    try:
        from schedule_agent import resolve_pending_times
        before = (item.get("start"), item.get("end"))
        resolve_pending_times([item], logs, now)
        if (item.get("start"), item.get("end")) == before:
            return False
    except Exception:
        return False
    if not item.get("start") and not item.get("end"):
        return False
    item["ai_note"] = "AI 未给出完整时间，已按聊天原文的日期和钟点补齐"
    item["ai_resolved"] = True
    item.pop("ai_direction", None)
    return True


def web_lookup(url):
    data = Path.home() / "Documents/auto-command/data"
    request = data / "ai_web_request.json"
    result = data / "ai_web_result.json"
    if not url.startswith(("http://", "https://")):
        return None
    token = str(__import__("uuid").uuid4())
    try:
        result.unlink()
    except FileNotFoundError:
        pass
    request.write_text(json.dumps({"id": token, "url": url}, ensure_ascii=False), encoding="utf-8")
    deadline = time.time() + 35
    while time.time() < deadline:
        try:
            obj = json.loads(result.read_text(encoding="utf-8"))
            if obj.get("id") == token:
                try:
                    result.unlink()
                except FileNotFoundError:
                    pass
                return obj
        except Exception:
            pass
        time.sleep(0.25)
    return None


def review_targets(report, recheck):
    """Rows the review should touch; skipped rows are the 报名类活动 cards."""
    rows = list(report.get("pending", []))
    if recheck:
        rows += list(report.get("skipped", []))
    return rows


def review_item(item, key, logs, all_text, course_text, anchors, now, summary):
    """Run the exact same re-review for one row, whether it came from the
    report or from an exam card, and return the updated dict."""
    summary["reviewed"] += 1

    if not item.get("location"):
        item["location"] = clean_location(extract_location(
            item.get("title", ""), item.get("evidence", ""), item.get("reason", "")))

    result = {}
    text = ""
    resolved = False
    if key:
        source_text = read_source(logs, item.get("source", ""))
        # 聊天记录被清理后，条目自身保留的原文片段仍然足够重新核对地点与要求。
        evidence = (item.get("evidence") or "").strip()
        text = (source_text + "\n\n" + all_text + "\n\n" + evidence).strip()[:160000]
        prompt_item = dict(item)
        message_time = item_message_time(item, logs, now)
        if message_time:
            prompt_item["message_time"] = message_time
        try:
            if text:
                result = ask_ai(key, prompt_item, text, course_text)
        except Exception as exc:
            print("AI lookup failed:", exc, flush=True)

        # Normalise whatever shape the model used (“2026-12-17 16:00”,
        # “本周三晚 18:40”) before it reaches the report/board.
        normalize_result_times(item, result, logs, now)
        # Location and detailed requirements are independent of whether the
        # model managed to resolve the time; always keep what it found.
        apply_review_extras(item, result)
        resolved = apply_resolution(item, result)

    if key or not has_specific_time(item):
        if apply_class_anchor(item, anchors, now):
            resolved = True

    # Only chase a web page when the time is still missing.  A manual
    # re-review of an already timed item is about place and requirements.
    if key and not has_specific_time(item):
        web_url = (result.get("web_url") or "").strip()
        if web_url:
            web = web_lookup(web_url)
            if web and web.get("ok"):
                if web.get("login_required"):
                    result["direction"] = "网页需要登录，无法自动查找：" + web_url
                else:
                    web_text = (web.get("title") or "") + "\n" + (web.get("text") or "")
                    try:
                        second = ask_ai(key, prompt_item, web_text, course_text)
                        normalize_result_times(item, second, logs, now)
                        apply_review_extras(item, second)
                        resolved = apply_resolution(item, second) or resolved
                        if apply_class_anchor(item, anchors, now):
                            resolved = True
                        result = second
                    except Exception as exc:
                        print("AI lookup after web failed:", exc, flush=True)

    # Even when the model missed it (or there is no key), use the explicit
    # date and clock in the original chat.  This is what makes the board's
    # time field open on the confirmed time.
    if not has_specific_time(item) and deterministic_time_fill(item, logs, now):
        resolved = True

    if resolved:
        summary["resolved"] += 1
    if has_specific_time(item):
        item.pop("ai_direction", None)
    elif not key:
        item["ai_direction"] = "未配置 AI API，请人工查看原始聊天记录"
        summary["directions"].append({"title": item.get("title", ""),
                                      "direction": item["ai_direction"]})
    else:
        app = infer_app(result, text + " " + (item.get("reason") or ""))
        direction = default_direction(item, result, app)
        item["ai_direction"] = direction
        summary["directions"].append({"title": item.get("title", ""), "direction": direction})
    if item.get("requirements"):
        summary["requirements"] += 1
    return item


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--logs", default="",
                    help="已导出的聊天记录目录；被清理时可以只靠条目里的原文片段")
    ap.add_argument("--report", required=True)
    ap.add_argument("--summary", required=True)
    ap.add_argument("--only-title", default="")
    ap.add_argument("--only-source", default="")
    ap.add_argument("--item-json", default="",
                    help="只审核这一条日程（考试卡片等非报告行），JSON 路径")
    ap.add_argument("--result-json", default="",
                    help="与 --item-json 配合：把审核后的条目写回这里")
    ap.add_argument("--recheck", action="store_true",
                    help="手动再审核：也检查报名类活动，并重新核对已有时间、地点和详细要求")
    args = ap.parse_args()
    logs = Path(args.logs) if args.logs else None
    report_path = Path(args.report)
    summary_path = Path(args.summary)
    key = read_key()
    now = dt.datetime.now()
    anchors = course_anchors(now)
    course_text = course_context(anchors, now)
    summary = {"reviewed": 0, "resolved": 0, "requirements": 0, "directions": []}

    # Exam cards live in the calendar rather than schedule_report.json.  They
    # pass their own item JSON and receive the reviewed item back unchanged in
    # shape, so the caller can write the new time/place/requirements to the
    # calendar event.  The review itself is the same function used below.
    if args.item_json:
        try:
            item = json.loads(Path(args.item_json).read_text(encoding="utf-8"))
        except Exception as exc:
            summary_path.write_text(json.dumps({"error": str(exc), "directions": []},
                                               ensure_ascii=False), encoding="utf-8")
            print(json.dumps(summary, ensure_ascii=False))
            return
        all_text = read_all_transcripts(logs) if key else ""
        review_item(item, key, logs, all_text, course_text, anchors, now, summary)
        if args.result_json:
            Path(args.result_json).write_text(
                json.dumps(item, ensure_ascii=False, indent=2), encoding="utf-8")
        summary_path.write_text(json.dumps(summary, ensure_ascii=False), encoding="utf-8")
        print(json.dumps(summary, ensure_ascii=False, indent=2))
        return

    try:
        report = json.loads(report_path.read_text(encoding="utf-8"))
    except Exception as exc:
        summary_path.write_text(json.dumps({"error": str(exc), "directions": []}, ensure_ascii=False), encoding="utf-8")
        print(json.dumps(summary, ensure_ascii=False))
        return

    targets = review_targets(report, args.recheck)
    all_text = read_all_transcripts(logs) if key else ""
    for item in targets:
        if args.only_title and item.get("title", "") != args.only_title:
            continue
        if args.only_source and (item.get("source") or "") != args.only_source:
            continue
        if not args.recheck and has_specific_time(item):
            continue
        review_item(item, key, logs, all_text, course_text, anchors, now, summary)
        report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")

    summary_path.write_text(json.dumps(summary, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
