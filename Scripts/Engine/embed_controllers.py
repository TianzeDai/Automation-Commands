#!/usr/bin/env python3
"""Embed the JS controllers into engine.applescript as Base64 strings."""
import base64
import sys
from pathlib import Path

src_path, y_path, m_path, out_path = map(Path, sys.argv[1:])
src = src_path.read_text(encoding="utf-8")
y = base64.b64encode(y_path.read_bytes()).decode("ascii")
m = base64.b64encode(m_path.read_bytes()).decode("ascii")
if "__YUKETANG_JS_BASE64__" not in src or "__MOOC_JS_BASE64__" not in src:
    raise SystemExit("engine.applescript 缺少 JS 占位符")
out_path.write_text(
    src.replace("__YUKETANG_JS_BASE64__", y).replace("__MOOC_JS_BASE64__", m),
    encoding="utf-8",
)
