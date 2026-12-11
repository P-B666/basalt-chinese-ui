#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 Basalt 引擎打两个补丁（跨平台；Windows 的 install.ps1 里有等价实现）

  1) serve/handler.py  的 /web/ 静态白名单补上 .html
  2) serve/monitor.py  的 _truncate 改成保留首尾（否则 agent 请求末尾的用户输入会被截掉）

用法：  python3 patch_web.py <引擎目录>

改动前自动备份为 <文件>.bak-<时间戳>，改完做语法校验，校验失败立即回滚。
重复执行是幂等的。全程二进制读写，不改变原文件的换行符。"""
import ast
import os
import re
import shutil
import sys
import time

HANDLER_RE = re.compile(rb"(?s)(types\s*=\s*\{)(.*?)(\})")
MONITOR_RE = re.compile(
    rb"(?s)def _truncate\(value: str\) -> tuple\[str, bool\]:\r?\n"
    rb"    return value\[:CHARS\], len\(value\) > CHARS")

MONITOR_NEW = (
    'def _truncate(value: str) -> tuple[str, bool]:\n'
    '    """Keep the head and the tail of an over-long field. The newest user turn sits at the end of a\n'
    '    request body, so a head-only cut would drop exactly the part worth reading."""\n'
    '    if len(value) <= CHARS:\n'
    '        return value, False\n'
    '    gap = "\\n…[中间省略 %d 字]…\\n" % (len(value) - CHARS)\n'
    '    keep = CHARS - len(gap)\n'
    '    head = keep // 2\n'
    '    return value[:head] + gap + value[-(keep - head):], True')


def syntax_ok(path):
    try:
        with open(path, encoding="utf-8") as f:
            ast.parse(f.read())
        return True
    except Exception:
        return False


def apply(path, new_bytes, stamp):
    bak = "%s.bak-%s" % (path, stamp)
    shutil.copyfile(path, bak)
    with open(path, "wb") as f:
        f.write(new_bytes)
    if syntax_ok(path):
        return "patched", bak
    shutil.copyfile(bak, path)
    return "failed", bak


def patch_handler(path, stamp):
    with open(path, "rb") as f:
        data = f.read()
    if re.search(rb'"\.html"', data):
        return "already", None
    m = HANDLER_RE.search(data)
    if not m:
        return "nomatch", None
    inner = m.group(2).rstrip()
    if not inner.endswith(b","):
        inner += b","
    inner += b' ".html": "text/html; charset=utf-8"'
    return apply(path, data[:m.start(2)] + inner + data[m.end(2):], stamp)


def patch_monitor(path, stamp):
    with open(path, "rb") as f:
        data = f.read()
    if "中间省略".encode("utf-8") in data:
        return "already", None
    if not MONITOR_RE.search(data):
        return "nomatch", None
    eol = "\r\n" if b"\r\n" in data else "\n"
    new = MONITOR_NEW.replace("\n", eol).encode("utf-8")
    return apply(path, MONITOR_RE.sub(lambda _m: new, data), stamp)


def main():
    if len(sys.argv) < 2:
        print("用法: python3 patch_web.py <引擎目录>")
        return 2
    tree = sys.argv[1].rstrip("/\\")
    stamp = time.strftime("%Y%m%d-%H%M%S")
    rc = 0
    for rel, fn, label in (("serve/handler.py", patch_handler, "handler.py 静态白名单"),
                           ("serve/monitor.py", patch_monitor, "monitor.py 截断规则")):
        path = os.path.join(tree, rel)
        if not os.path.isfile(path):
            print("   [!]   找不到 %s，跳过" % path)
            continue
        state, bak = fn(path, stamp)
        if state == "already":
            print("   [OK]  %s 已打过补丁" % label)
        elif state == "patched":
            print("   [OK]  %s 已打补丁（备份 %s）" % (label, os.path.basename(bak)))
        elif state == "nomatch":
            print("   [!]   %s 没匹配到，版本可能已变，未改动" % label)
        else:
            print("   [X]   %s 语法校验失败，已回滚" % label)
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main())
