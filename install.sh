#!/usr/bin/env bash
# Basalt WebUI Kit —— Linux / macOS 安装脚本
# 作用：把中文控制台、对话页、请求监视页、主题样式装进 Basalt 引擎，并打两个补丁。
#
# 用法：
#   ./install.sh                 完整安装（控制台 + 对话 + 监视 + 管理服务）
#   ./install.sh --minimal       只装请求监视页 + 主题 + 补丁
#   BASALT_ROOT=/data/basalt ./install.sh    指定安装根目录
set -euo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MINIMAL=0
for a in "$@"; do
  case "$a" in
    --minimal) MINIMAL=1 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "未知参数：$a（用 --help 看用法）"; exit 2 ;;
  esac
done

say()  { printf '\n== %s\n' "$*"; }
ok()   { printf '   [OK]  %s\n' "$*"; }
warn() { printf '   [!]   %s\n' "$*"; }
bad()  { printf '   [X]   %s\n' "$*"; }

echo
echo "  Basalt WebUI Kit  ·  网页控制台安装（Linux / macOS）"
echo "  ------------------------------------------------"

# ---------------------------------------------------------------- 1. 定位
say "1/5  定位 Basalt 安装"
ROOT=""; TREE=""
for c in "${BASALT_ROOT:-}" "$HOME/basalt" "$HOME/Basalt" /opt/basalt /usr/local/basalt \
         "$(dirname "$KIT")" "$KIT"; do
  [ -n "$c" ] && [ -d "$c" ] || continue
  if [ -f "$c/serve/handler.py" ]; then ROOT="$(dirname "$c")"; TREE="$c"; break; fi
  for t in "$c"/basalt-v*; do
    [ -f "$t/serve/handler.py" ] && { ROOT="$c"; TREE="$t"; break 2; }
  done
done
if [ -z "$TREE" ]; then
  bad "没找到 Basalt 安装目录"
  echo "         请确认已解压 basalt-v*-linux-x64，或用 BASALT_ROOT 指定："
  echo "         BASALT_ROOT=/data/basalt ./install.sh"
  exit 1
fi
ok "安装根目录：$ROOT"
echo "         引擎目录：  $TREE"

if ! command -v python3 >/dev/null 2>&1; then
  bad "没有 python3，无法打补丁（Basalt 本身也需要 Python）"
  exit 1
fi

# ---------------------------------------------------------------- 2. 页面
say "2/5  安装页面"
WEBDIR="$TREE/serve/web"
STAMP="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$WEBDIR"
FILES="chat.html index.html monitor.html theme.css"
[ "$MINIMAL" = 1 ] && FILES="monitor.html theme.css"
for f in $FILES; do
  src="$KIT/$f"
  [ -f "$src" ] || { warn "部署包里没有 $f，跳过"; continue; }
  if [ -f "$WEBDIR/$f" ]; then
    cp -p "$WEBDIR/$f" "$WEBDIR/$f.bak-$STAMP"
    ok "已备份旧 $f"
  fi
  cp "$src" "$WEBDIR/$f"
  ok "已写入 serve/web/$f"
done

# ---------------------------------------------------------------- 3. 补丁
say "3/5  打补丁（.html 白名单 / 监视记录保留首尾）"
python3 "$KIT/patch_web.py" "$TREE"

# ---------------------------------------------------------------- 4. 管理服务与启动器
say "4/5  管理服务与启动脚本"
if [ "$MINIMAL" = 1 ]; then
  warn "按 --minimal 跳过管理服务与启动脚本"
else
  cp "$KIT/basalt-admin.py" "$ROOT/basalt-admin.py"
  ok "已写入 basalt-admin.py（管理服务，端口 8090）"
  if [ -f "$KIT/start-admin.sh" ]; then
    cp "$KIT/start-admin.sh" "$ROOT/start-admin.sh"
    chmod +x "$ROOT/start-admin.sh" 2>/dev/null || true
    ok "已写入 start-admin.sh"
  fi
  cat > "$ROOT/start-basalt.sh" <<EOF
#!/bin/sh
# 启动 Basalt 推理服务（日志追加到 server.log）
ROOT="$ROOT"
TREE="$TREE"
for d in "\$ROOT/cuda/lib64" "\$ROOT/cuda/lib" "\$ROOT/cuda/bin"; do
  [ -d "\$d" ] && LD_LIBRARY_PATH="\$d:\$LD_LIBRARY_PATH"
done
export LD_LIBRARY_PATH
PY="\$ROOT/.venv/bin/python"
[ -x "\$PY" ] || PY=python3
cd "\$TREE" || exit 1
exec "\$TREE/bin/basalt" serve --config "\$ROOT/basalt_config.json" --python "\$PY" >> "\$ROOT/server.log" 2>&1
EOF
  chmod +x "$ROOT/start-basalt.sh" 2>/dev/null || true
  ok "已生成 start-basalt.sh"
fi

# ---------------------------------------------------------------- 5. 自检
say "5/5  连通性自检"
PORT="$(python3 - "$ROOT/basalt_config.json" <<'PY' 2>/dev/null || echo 8080
import json, sys
try:
    print(int(json.load(open(sys.argv[1], encoding="utf-8"))["server"]["port"]))
except Exception:
    print(8080)
PY
)"
BASE="http://127.0.0.1:$PORT"
if command -v curl >/dev/null 2>&1; then
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 5 "$BASE/health" || echo 000)"
  if [ "$code" = "200" ]; then
    ok "/health          200  服务在运行"
    for p in / /web/chat.html /api-monitor /web/theme.css; do
      case "$p" in
        /|/web/chat.html) [ "$MINIMAL" = 1 ] && continue ;;
      esac
      c="$(curl -s -o /dev/null -w '%{http_code}' -m 5 "$BASE$p" || echo 000)"
      if [ "$c" = "200" ]; then ok "$p  200"; else bad "$p  $c"; fi
    done
  else
    warn "服务未启动（/health 返回 $code），跳过在线自检"
    echo "         先运行 $ROOT/start-basalt.sh，等出现 [server] ready 后重跑本脚本即可自检"
  fi
else
  warn "没有 curl，跳过在线自检"
fi

echo
echo "  ------------------------------------------------"
echo "  安装完成。访问地址（注意是 http，不是 https）："
echo "    控制台首页  $BASE/"
echo "    网页对话    $BASE/web/chat.html"
echo "    请求监视    $BASE/api-monitor"
echo
echo "  提示：升级 Basalt 会覆盖 serve/web 与两个补丁，需重跑本脚本。"
echo
