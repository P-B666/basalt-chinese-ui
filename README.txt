Basalt WebUI Kit —— 网页对话一键部署
=====================================

一、这是什么
------------
Basalt 0.7.2 的发布包只带监控面板，没有聊天界面。本包把自建的网页对话
（chat.html）装进引擎，并给静态文件服务补上 .html 类型，一次双击完成。

包内文件：
  Windows 用：
    install.bat      双击入口（只负责调用 install.ps1）
    install.ps1      实际逻辑：定位 / 安装 / 打补丁 / 体检 / 自检
    start-admin.bat  管理辅助服务的启动入口
  Linux / macOS 用：
    install.sh       安装脚本（bash）
    start-admin.sh   管理辅助服务的启动入口
  两边共用：
    chat.html        对话页面（多会话、图片上传、思考折叠、Markdown）
    index.html       中文控制台首页，替换引擎自带监控面板（根路径 /）
    monitor.html     中文请求监视页，替换引擎自带英文页（/api-monitor）
    theme.css        主题样式表（三个页面共用）
    basalt-admin.py  管理辅助服务：模型管理 / 引擎更新 / 服务启停（端口 8090）
    patch_web.py     跨平台补丁器（install.sh 调用；install.ps1 里有等价实现）

关于 api-monitor：引擎自带的是英文页，本包用 monitor.html 把它换成中文版；
原文件会备份成 monitor.html.orig-basalt-<时间戳>。

关于管理辅助服务：浏览器页面不能读写磁盘、下载大文件或重启进程，
所以「切换模型 / 下载模型 / 更新引擎 / 启停服务」都由这个本地小服务代劳。
它只监听 127.0.0.1:8090。控制台的「模型与引擎」页要用到它，
用之前先双击 start-admin.bat（可以放进开机启动）。


二、怎么用（其他设备上）
------------------------
前提：目标机器已经装好 Basalt 引擎（能跑起来），并且有 basalt_config.json。
      如果还没装，先把引擎装好再来。

【Windows 10 / 11】
  1. 把整个 basalt-webui-kit 文件夹拷到目标机器（U 盘 / 网盘均可）
  2. 双击 install.bat
  3. 看到「部署完成」即可

  脚本会自动找 Basalt 安装位置，顺序为：
    - 命令行参数 -BasaltRoot
    - 环境变量 BASALT_ROOT
    - C:\basalt
    - 用户目录下的 basalt / Downloads / Desktop
    - 本包所在目录的上一级
    - D:\ E:\ F:\ 的一级子目录
  找不到会明确提示，不会乱改文件。

【Linux / macOS】
  1. 把文件夹拷到目标机器
  2. chmod +x install.sh && ./install.sh
     只要请求监视页的话： ./install.sh --minimal
     装到别处：         BASALT_ROOT=/data/basalt ./install.sh
  3. 看到「安装完成」即可

  脚本按 BASALT_ROOT → ~/basalt → /opt/basalt → /usr/local/basalt →
  本包上一级 的顺序找；引擎目录匹配 basalt-v*（linux-x64 也在内）。
  需要 python3（Basalt 本身也要用）和 curl（只用于自检，没有就跳过）。

【两边共同注意】
  - 访问地址一律是 http://，Basalt 不提供 HTTPS。
  - 装完要重启推理服务，改动才会加载。
  - 管理服务要单独启动：Windows 双击 start-admin.bat，
    Linux 运行 ./start-admin.sh。


三、常用参数
------------
  install.bat -BasaltRoot "D:\basalt"   指定安装根目录
  install.bat -SkipConfig               不改 basalt_config.json
  install.bat -WhatIf                   演练：只打印要做什么，不动文件

用 PowerShell 直接跑也可以：
  powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -WhatIf


四、脚本到底改了什么
--------------------
1) 复制 chat.html 到  <引擎>\serve\web\chat.html
   若已存在，先备份为 chat.html.bak-<时间戳>

2) 在 <引擎>\serve\handler.py 的静态白名单里插入一行：
       ".html": "text/html; charset=utf-8"
   原文件备份为 handler.py.bak-<时间戳>；改完自动做语法校验，
   校验失败会立刻回滚，不会留下坏文件。

2b) 把包内 index.html 覆盖到 <引擎>\serve\web\index.html（中文控制台首页）。
    引擎自带的监控面板先备份为 index.html.orig-basalt-<时间戳>，
    想还原只需把备份改回 index.html。

3) 若 basalt_config.json 里没有 fit-max-tokens，则补上 true
   （作用：prompt + max_tokens 超上下文时自动收敛，而不是直接报 400）
   原文件备份为 basalt_config.json.bak-<时间戳>；已有该键则完全不碰。

4) 若不存在则生成 start-basalt.bat（启动服务）和 打开网页对话.bat（打开页面）

5) 若服务已在运行，自动探测 /health、/web/chat.html、/api-monitor 是否 200


五、部署完怎么用
----------------
  1. 双击 start-basalt.bat，等约 15 秒出现 [server] ready
  2. 浏览器打开  http://127.0.0.1:8080/web/chat.html
     （端口取自 basalt_config.json 的 server.port，不是 8080 时脚本会按实际端口提示）
  3. 请求监视页  http://127.0.0.1:8080/api-monitor
     运行面板    http://127.0.0.1:8080/


六、常见问题
------------
Q: 打开 /web/chat.html 报 404
A: handler.py 补丁没生效，通常是服务没重启。关掉服务重开即可；
   若仍 404，说明引擎版本变了，打开 handler.py 搜 "types = {"，
   手动加 ".html": "text/html; charset=utf-8"。

Q: 升级了 Basalt 之后对话页打不开
A: 升级会覆盖 handler.py 和 serve\web\ 目录。重跑一次 install.bat 就行，
   脚本是幂等的，重复执行不会重复打补丁。

Q: 页面能开，但发消息没反应
A: 页面靠 /v1/models 自动识别模型名，说明服务没起或端口不对。
   先确认 /health 返回 ok。

Q: 安全软件拦截 PowerShell
A: 脚本只用系统自带 cmdlet，不联网、不下载、不写注册表。
   被拦时可右键 install.bat → 以管理员身份运行，或先临时放行。

Q: 想把对话页改个名字
A: chat.html 是纯静态单文件，改成任何名字都可以，访问路径跟着变；
   注意 handler.py 的白名单只认 .css/.js/.svg/.png/.html 五种后缀。
