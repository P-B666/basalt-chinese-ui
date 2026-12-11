# -*- coding: utf-8 -*-
"""
Basalt 管理辅助服务（stdlib only）
----------------------------------
浏览器页面本身不能读写磁盘、下载大文件或重启进程，所以把「模型管理 / 引擎更新 /
服务启停 / 配置修改」放在这个本地小服务里，控制台页面通过 CORS 调它。

只监听 127.0.0.1:8090，不对外网开放。

启动：  C:\\basalt\\start-admin.bat
接口：  GET  /admin/api/state
        GET  /admin/api/jobs
        POST /admin/api/service        {"action":"start|stop|restart"}
        POST /admin/api/config         {"patch":{...},"restart":true}
        POST /admin/api/model/add      {"file":"xxx.basalt","alias":"...","restart":true}
        POST /admin/api/model/remove   {"alias":"...","restart":true}
        POST /admin/api/model/activate {"alias":"...","restart":true}
        POST /admin/api/model/download {"url":"https://...","name":"xxx.basalt"}
        POST /admin/api/engine/check
        POST /admin/api/engine/update  {"url":"https://...zip"}
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("BASALT_ADMIN_PORT", "8090"))
CFG = os.path.join(ROOT, "basalt_config.json")
MODELS_DIR = os.path.join(ROOT, "models")
DAEMON = os.path.join(ROOT, "_basalt-daemon.bat")
DAEMON_SH = os.path.join(ROOT, "_basalt-daemon.sh")
GITHUB = "https://api.github.com/repos/jesdga95/basalt/releases/latest"
PROXIES = ["", "https://ghfast.top/", "https://gh-proxy.com/"]

JOBS = {}
JOBS_LOCK = threading.Lock()


# ---------------------------------------------------------------- 基础工具
def read_cfg():
    try:
        with open(CFG, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def write_cfg(cfg):
    tmp = CFG + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, CFG)


def tree_dir():
    try:
        for name in sorted(os.listdir(ROOT), reverse=True):
            if name.startswith("basalt-v") and os.path.isdir(os.path.join(ROOT, name)):
                if os.path.isfile(os.path.join(ROOT, name, "serve", "handler.py")):
                    return os.path.join(ROOT, name)
    except Exception:
        pass
    return None


def trees():
    out = []
    try:
        for name in sorted(os.listdir(ROOT)):
            p = os.path.join(ROOT, name)
            if name.startswith("basalt-v") and os.path.isdir(p) and os.path.isfile(os.path.join(p, "serve", "handler.py")):
                out.append({"name": name, "path": p, "version": name.split("-")[1] if "-" in name else "?"})
    except Exception:
        pass
    return out


def ps(script, timeout=25):
    """跑一段 PowerShell，返回 stdout 文本。失败返回空串。"""
    try:
        r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", script],
                           capture_output=True, text=True, timeout=timeout)
        return (r.stdout or "").strip()
    except Exception:
        return ""


def _list_procs_posix():
    """Linux/macOS：直接读 /proc/<pid>/cmdline，不依赖外部命令。"""
    res = []
    tree = (tree_dir() or "").lower()
    root = ROOT.lower()
    try:
        pids = [p for p in os.listdir("/proc") if p.isdigit()]
    except Exception:
        return []
    for pid in pids:
        try:
            with open("/proc/%s/cmdline" % pid, "rb") as f:
                raw = f.read().decode("utf-8", "replace")
        except Exception:
            continue
        args = [a for a in raw.split("\0") if a]
        if not args:
            continue
        exe = os.path.basename(args[0])
        cmd = " ".join(args)
        low = cmd.lower()
        if exe.startswith("basalt"):
            if tree and tree not in low:
                continue
            role = "引擎" if "--serve" in cmd else "启动器"
        elif "python" in exe and "serve.server" in cmd:
            if root not in low:
                continue
            role = "服务"
        else:
            continue
        res.append({"pid": int(pid), "name": exe, "role": role})
    return res


def list_procs():
    if os.name != "nt":
        return _list_procs_posix()
    out = ps("Get-CimInstance Win32_Process -Filter \"Name='basalt.exe' OR Name='python.exe'\" "
             "| Select-Object ProcessId,Name,CommandLine | ConvertTo-Json -Compress")
    if not out:
        return []
    try:
        data = json.loads(out)
    except Exception:
        return []
    if isinstance(data, dict):
        data = [data]
    tree = (tree_dir() or "").lower()
    res = []
    for p in data:
        cmd = p.get("CommandLine") or ""
        name = p.get("Name") or ""
        if name == "basalt.exe":
            if tree and tree not in cmd.lower():
                continue
            role = "引擎" if "--serve" in cmd else "启动器"
        else:
            if "serve.server" not in cmd or ROOT.lower() not in cmd.lower():
                continue
            role = "服务"
        res.append({"pid": p.get("ProcessId"), "name": name, "role": role})
    return res


def kill_all():
    for p in list_procs():
        if os.name == "nt":
            ps("Stop-Process -Id %s -Force -ErrorAction SilentlyContinue" % p["pid"], timeout=10)
        else:
            try:
                os.kill(int(p["pid"]), signal.SIGKILL)
            except Exception:
                pass
    for _ in range(20):
        if not list_procs():
            return True
        time.sleep(0.4)
    return False


def health(port):
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d/health" % port, timeout=3) as r:
            return json.loads(r.read())
    except Exception:
        return None


def service_port():
    cfg = read_cfg()
    try:
        return int(cfg.get("server", {}).get("port", 8080))
    except Exception:
        return 8080


def write_daemon(tree):
    bat = (
        "@echo off\r\n"
        "chcp 65001 >nul\r\n"
        "setlocal\r\n"
        'set "ROOT=%s"\r\n' % ROOT +
        'set "TREE=%s"\r\n' % tree +
        'if exist "%ROOT%\\cuda\\bin" set "PATH=%ROOT%\\cuda\\bin;%PATH%"\r\n'
        'set "PY=%ROOT%\\.venv\\Scripts\\python.exe"\r\n'
        'if not exist "%PY%" set "PY=python"\r\n'
        'cd /d "%TREE%"\r\n'
        '"%TREE%\\bin\\basalt.exe" serve --config "%ROOT%\\basalt_config.json" --python "%PY%" '
        '>> "%ROOT%\\server.log" 2>&1\r\n'
        "endlocal\r\n"
    )
    with open(DAEMON, "w", encoding="utf-8", newline="") as f:
        f.write(bat)


def write_daemon_sh(tree):
    """Linux/macOS 版守护脚本：注入 CUDA 运行库路径后拉起引擎。"""
    sh = (
        "#!/bin/sh\n"
        'ROOT="%s"\n' % ROOT +
        'TREE="%s"\n' % tree +
        'for d in "$ROOT/cuda/lib64" "$ROOT/cuda/lib" "$ROOT/cuda/bin"; do\n'
        '  [ -d "$d" ] && LD_LIBRARY_PATH="$d:$LD_LIBRARY_PATH"\n'
        "done\n"
        "export LD_LIBRARY_PATH\n"
        'PY="$ROOT/.venv/bin/python"\n'
        '[ -x "$PY" ] || PY=python3\n'
        'cd "$TREE" || exit 1\n'
        'exec "$TREE/bin/basalt" serve --config "$ROOT/basalt_config.json" --python "$PY" '
        '>> "$ROOT/server.log" 2>&1\n'
    )
    with open(DAEMON_SH, "w", encoding="utf-8", newline="\n") as f:
        f.write(sh)
    try:
        os.chmod(DAEMON_SH, 0o755)
    except Exception:
        pass


def start_service(wait=0):
    tree = tree_dir()
    if not tree:
        return {"ok": False, "error": "找不到引擎目录 basalt-v*"}
    try:
        if os.name == "nt":
            write_daemon(tree)
            flags = getattr(subprocess, "DETACHED_PROCESS", 0x00000008) | \
                getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0x00000200)
            subprocess.Popen(["cmd", "/c", DAEMON], cwd=ROOT, creationflags=flags, close_fds=True)
        else:
            write_daemon_sh(tree)
            subprocess.Popen(["/bin/sh", DAEMON_SH], cwd=ROOT, start_new_session=True,
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, close_fds=True)
    except Exception as e:
        return {"ok": False, "error": "拉起失败：%s" % e}
    port = service_port()
    deadline = time.time() + (wait or 0)
    while time.time() < deadline:
        if health(port):
            return {"ok": True, "status": "ready"}
        time.sleep(0.5)
    return {"ok": True, "status": "starting"}


def restart_service(wait=0):
    kill_all()
    time.sleep(1.0)
    return start_service(wait)


# ---------------------------------------------------------------- 任务
def job_new(kind, **kw):
    jid = "%s%d" % (kind[:3], int(time.time() * 1000) % 100000000)
    job = {"id": jid, "kind": kind, "status": "running", "done": 0, "total": 0, "speed": 0,
           "error": None, "started": time.time(), **kw}
    with JOBS_LOCK:
        JOBS[jid] = job
    return job


def job_set(jid, **kw):
    with JOBS_LOCK:
        if jid in JOBS:
            JOBS[jid].update(kw)


def _fetch(url, dest, jid):
    tmp = dest + ".part"
    req = urllib.request.Request(url, headers={"User-Agent": "basalt-admin/1.0"})
    with urllib.request.urlopen(req, timeout=60) as r, open(tmp, "wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        job_set(jid, total=total)
        done, t0, last = 0, time.time(), time.time()
        while True:
            chunk = r.read(4 << 20)
            if not chunk:
                break
            f.write(chunk)
            done += len(chunk)
            now = time.time()
            if now - last > 1.0:
                job_set(jid, done=done, speed=round(done / max(now - t0, 0.001)))
                last = now
    os.replace(tmp, dest)
    job_set(jid, status="done", done=done, total=done or total, path=dest)
    return True


def download(url, dest, jid):
    # GitHub Release 直链常返回 502，失败时依次尝试代理前缀
    tries = [url]
    if url.startswith("https://github.com/"):
        tries += [pre + url for pre in PROXIES if pre]
    last = None
    for u in tries:
        try:
            job_set(jid, url=u)
            return _fetch(u, dest, jid)
        except Exception as e:
            last = e
    job_set(jid, status="error", error=str(last))
    try:
        os.remove(dest + ".part")
    except Exception:
        pass
    return False


def do_model_download(url, name, jid):
    os.makedirs(MODELS_DIR, exist_ok=True)
    name = re.sub(r"[^\w.\-]", "_", name or os.path.basename(url.split("?")[0]) or "model.basalt")
    if not name.endswith(".basalt"):
        name += ".basalt"
    dest = os.path.join(MODELS_DIR, name)
    if download(url, dest, jid):
        job_set(jid, name=name)


def do_engine_update(url, jid):
    dest = os.path.join(ROOT, "_engine_update.zip")
    if not download(url, dest, jid):
        return
    try:
        job_set(jid, status="extracting")
        with zipfile.ZipFile(dest) as z:
            z.extractall(ROOT)
        os.remove(dest)
        new = tree_dir()
        if not new:
            job_set(jid, status="error", error="解压后没找到 basalt-v*-windows-x64 目录")
            return
        write_daemon(new)
        job_set(jid, status="restarting")
        r = restart_service(wait=90)
        job_set(jid, status="done" if r.get("ok") else "error", error=r.get("error"), tree=new)
    except Exception as e:
        job_set(jid, status="error", error=str(e))


def engine_check():
    last_err = None
    for pre in PROXIES:
        try:
            req = urllib.request.Request(pre + GITHUB if pre else GITHUB,
                                         headers={"User-Agent": "basalt-admin/1.0", "Accept": "application/vnd.github+json"})
            with urllib.request.urlopen(req, timeout=12) as r:
                d = json.loads(r.read())
            assets = [{"name": a["name"], "size": a["size"], "url": a["browser_download_url"]}
                      for a in d.get("assets", []) if "windows" in a["name"].lower() and a["name"].endswith(".zip")]
            return {"ok": True, "tag": d.get("tag_name"), "published": d.get("published_at"),
                    "page": d.get("html_url"), "assets": assets, "via": pre or "github"}
        except Exception as e:
            last_err = str(e)
    return {"ok": False, "error": last_err or "网络不可达"}


# ---------------------------------------------------------------- HTTP
def state():
    cfg = read_cfg()
    entries = cfg.get("models", []) or []
    in_cfg = {os.path.basename(e.get("model", "")): e for e in entries}
    files = []
    if os.path.isdir(MODELS_DIR):
        for name in sorted(os.listdir(MODELS_DIR)):
            if not name.endswith(".basalt"):
                continue
            p = os.path.join(MODELS_DIR, name)
            e = in_cfg.get(name) or {}
            files.append({"file": name, "path": p, "size": os.path.getsize(p),
                          "configured": bool(e), "alias": e.get("alias"),
                          "is_first": bool(entries) and entries[0].get("model", "").endswith(name)})
    port = service_port()
    procs = list_procs()
    h = health(port)
    cur = tree_dir()
    with JOBS_LOCK:
        jobs = list(JOBS.values())[-20:]
    free = shutil.disk_usage(ROOT).free
    return {"root": ROOT, "tree": cur, "trees": trees(),
            "version": (os.path.basename(cur).split("-")[1] if cur else None),
            "models": files, "config": cfg, "jobs": jobs,
            "service": {"running": bool(procs), "procs": procs, "port": port, "health": h},
            "disk_free": free, "models_dir": MODELS_DIR}


def merge(dst, src):
    for k, v in src.items():
        if isinstance(v, dict) and isinstance(dst.get(k), dict):
            merge(dst[k], v)
        else:
            dst[k] = v
    return dst


class Handler(BaseHTTPRequestHandler):
    server_version = "basalt-admin/1.0"

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if not n:
            return {}
        try:
            return json.loads(self.rfile.read(n).decode("utf-8"))
        except Exception:
            return {}

    def do_GET(self):
        p = self.path.split("?")[0]
        if p == "/admin/api/state":
            return self._send(200, state())
        if p == "/admin/api/jobs":
            with JOBS_LOCK:
                return self._send(200, {"jobs": list(JOBS.values())[-30:]})
        if p in ("/", "/admin", "/admin/"):
            return self._send(200, {"service": "basalt-admin", "port": PORT,
                                    "hint": "这是给控制台页面调用的接口，直接打开没有内容"})
        self._send(404, {"error": "not found"})

    def do_POST(self):
        p = self.path.split("?")[0]
        b = self._body()
        cfg = read_cfg()
        entries = cfg.setdefault("models", [])

        if p == "/admin/api/service":
            act = b.get("action")
            if act == "stop":
                return self._send(200, {"ok": kill_all()})
            if act == "start":
                return self._send(200, start_service(wait=int(b.get("wait", 0))))
            if act == "restart":
                return self._send(200, restart_service(wait=int(b.get("wait", 0))))
            return self._send(400, {"error": "action 必须是 start / stop / restart"})

        if p == "/admin/api/config":
            if b.get("replace") and isinstance(b.get("config"), dict):
                new = b["config"]
                new.setdefault("version", cfg.get("version", 2))
                cfg = new
            else:
                merge(cfg, b.get("patch") or {})
            write_cfg(cfg)
            if b.get("restart"):
                return self._send(200, restart_service(wait=int(b.get("wait", 0))))
            return self._send(200, {"ok": True, "config": cfg})

        if p == "/admin/api/model/add":
            f = b.get("file")
            path = os.path.join(MODELS_DIR, os.path.basename(f)) if f and not os.path.isabs(f) else f
            if not path or not os.path.isfile(path):
                return self._send(400, {"error": "模型文件不存在：%s" % f})
            alias = b.get("alias") or os.path.splitext(os.path.basename(path))[0].lower()
            if any(e.get("alias") == alias for e in entries):
                return self._send(400, {"error": "别名已存在：%s" % alias})
            entry = {"model": path.replace("\\", "/"), "alias": alias,
                     "gpu": b.get("gpu", "0"), "kv": b.get("kv", "int8"),
                     "max-context": int(b.get("max_context", 32768)),
                     "max-running": int(b.get("max_running", 1))}
            for k in ("vision", "reasoning-effort", "ple-io"):
                if b.get(k):
                    entry[k] = b[k]
            entries.append(entry)
            write_cfg(cfg)
            if b.get("restart"):
                return self._send(200, restart_service(wait=int(b.get("wait", 0))))
            return self._send(200, {"ok": True, "entry": entry})

        if p == "/admin/api/model/remove":
            alias = b.get("alias")
            before = len(entries)
            cfg["models"] = [e for e in entries if e.get("alias") != alias]
            if len(cfg["models"]) == before:
                return self._send(404, {"error": "没有这个别名：%s" % alias})
            write_cfg(cfg)
            if b.get("restart"):
                return self._send(200, restart_service(wait=int(b.get("wait", 0))))
            return self._send(200, {"ok": True})

        if p == "/admin/api/model/activate":
            alias = b.get("alias")
            hit = [e for e in entries if e.get("alias") == alias]
            if not hit:
                return self._send(404, {"error": "没有这个别名：%s" % alias})
            cfg["models"] = hit + [e for e in entries if e.get("alias") != alias]
            write_cfg(cfg)
            if b.get("restart", True):
                return self._send(200, restart_service(wait=int(b.get("wait", 0))))
            return self._send(200, {"ok": True})

        if p == "/admin/api/model/download":
            url = b.get("url")
            if not url or not url.startswith(("http://", "https://")):
                return self._send(400, {"error": "需要 http(s) 链接"})
            job = job_new("model", url=url, name=b.get("name"))
            threading.Thread(target=do_model_download, args=(url, b.get("name"), job["id"]), daemon=True).start()
            return self._send(200, {"ok": True, "job": job})

        if p == "/admin/api/engine/check":
            return self._send(200, engine_check())

        if p == "/admin/api/engine/update":
            url = b.get("url")
            if not url or not url.endswith(".zip"):
                return self._send(400, {"error": "需要 zip 直链"})
            job = job_new("engine", url=url)
            threading.Thread(target=do_engine_update, args=(url, job["id"]), daemon=True).start()
            return self._send(200, {"ok": True, "job": job})

        self._send(404, {"error": "not found"})


def main():
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print("[admin] Basalt 管理服务已启动  http://127.0.0.1:%d/admin/api/state" % PORT, flush=True)
    print("[admin] 根目录 %s" % ROOT, flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
