#!/bin/sh
# 启动 Basalt 管理辅助服务（模型管理 / 引擎更新 / 服务启停，监听 127.0.0.1:8090）
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
PY="$ROOT/.venv/bin/python"
[ -x "$PY" ] || PY=python3
exec "$PY" "$ROOT/basalt-admin.py"
