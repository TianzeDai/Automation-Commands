"""DeepSeek 调用用量台账。

官方 API 只提供账户余额，不提供按日用量查询。应用和各个自动化脚本在每次
调用成功后把响应里的 ``usage`` 追加到这里，设置页再按本机日期汇总。

这个模块只做尽力记录：任何异常都会被吞掉，绝不影响自动化本身。
"""
import datetime as dt
import json
import os
from pathlib import Path

DATA_DIR = Path.home() / "Documents/auto-command/data"
LEDGER = DATA_DIR / "ai_usage.jsonl"


def _int(value):
    try:
        return int(value or 0)
    except (TypeError, ValueError):
        try:
            return int(float(value))
        except (TypeError, ValueError):
            return 0


def record_usage(source, usage, model="deepseek-chat"):
    """记录一次调用；``usage`` 不是字典或没有 token 时静默跳过。"""
    try:
        if not isinstance(usage, dict):
            return
        prompt = _int(usage.get("prompt_tokens"))
        completion = _int(usage.get("completion_tokens"))
        total = _int(usage.get("total_tokens")) or prompt + completion
        if total <= 0:
            return
        cache_hit = _int(usage.get("prompt_cache_hit_tokens"))
        cache_miss = (_int(usage.get("prompt_cache_miss_tokens"))
                      if "prompt_cache_miss_tokens" in usage
                      else max(prompt - cache_hit, 0))
        entry = {
            "at": dt.datetime.now().strftime("%Y-%m-%dT%H:%M:%S"),
            "source": source,
            "model": model or "deepseek-chat",
            "prompt_tokens": prompt,
            "completion_tokens": completion,
            "total_tokens": total,
            "cache_hit_tokens": cache_hit,
            "cache_miss_tokens": cache_miss,
        }
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        line = (json.dumps(entry, ensure_ascii=False) + "\n").encode("utf-8")
        # O_APPEND 的整行写入可让多个脚本同时记录而不会互相覆盖。
        fd = os.open(LEDGER, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
        try:
            os.write(fd, line)
        finally:
            os.close(fd)
    except Exception:
        pass
