#requires -version 5.1
<#
  Basalt WebUI Kit —— 一键部署脚本
  把自建的 chat.html 装进 Basalt 引擎的 serve/web/，并给 serve/handler.py
  的静态文件白名单补上 .html 类型（缺这一条，/web/chat.html 会 404）。

  用法：
    .\install.bat                      自动探测 Basalt，部署并自检
    .\install.bat -BasaltRoot D:\basalt  指定安装根目录
    .\install.bat -SkipConfig          不改 basalt_config.json
    .\install.bat -WhatIf              只看会做什么，不动手
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$BasaltRoot = "",
    [switch]$SkipConfig
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
$KitDir = $PSScriptRoot
$Stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'

function Say-Head($t) { Write-Host " "; Write-Host "== $t" -ForegroundColor Cyan }
function Say-Ok($t)   { Write-Host "   [OK]  $t" -ForegroundColor Green }
function Say-Warn($t) { Write-Host "   [!]   $t" -ForegroundColor Yellow }
function Say-Bad($t)  { Write-Host "   [X]   $t" -ForegroundColor Red }
function Say-Info($t) { Write-Host "         $t" -ForegroundColor Gray }

Write-Host " "
Write-Host "  Basalt WebUI Kit  ·  网页对话一键部署" -ForegroundColor White
Write-Host "  ------------------------------------------------" -ForegroundColor DarkGray

# ---------------------------------------------------------------- 1. 定位 Basalt
Say-Head "1/5  定位 Basalt 安装"

function Find-Basalt([string]$hint) {
    $cands = New-Object System.Collections.Generic.List[string]
    if ($hint) { $cands.Add($hint) }
    if ($env:BASALT_ROOT) { $cands.Add($env:BASALT_ROOT) }
    $cands.Add('C:\basalt')
    $cands.Add((Join-Path $env:USERPROFILE 'basalt'))
    $cands.Add((Join-Path $env:USERPROFILE 'Downloads'))
    $cands.Add((Join-Path $env:USERPROFILE 'Desktop'))
    $cands.Add((Split-Path -Parent $KitDir))
    $cands.Add($KitDir)
    foreach ($d in @('D:\', 'E:\', 'F:\')) { $cands.Add($d) }

    foreach ($c in $cands) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        if (-not (Test-Path -LiteralPath $c)) { continue }
        $full = (Resolve-Path -LiteralPath $c).Path

        # 情况 A：直接指向引擎目录（里面就有 serve\handler.py）
        if (Test-Path -LiteralPath (Join-Path $full 'serve\handler.py')) {
            return [pscustomobject]@{ Root = (Split-Path -Parent $full); Tree = $full }
        }
        # 情况 B：指向 basalt 根目录，引擎在 basalt-v*-windows-x64 子目录里
        $subs = @(Get-ChildItem -LiteralPath $full -Directory -ErrorAction SilentlyContinue |
                  Where-Object { $_.Name -like 'basalt*' })
        foreach ($s in $subs) {
            if (Test-Path -LiteralPath (Join-Path $s.FullName 'serve\handler.py')) {
                return [pscustomobject]@{ Root = $full; Tree = $s.FullName }
            }
        }
    }
    return $null
}

$hit = Find-Basalt $BasaltRoot
if (-not $hit) {
    Say-Bad "没找到 Basalt 安装目录。"
    Say-Info "请确认已解压 basalt-v0.7.2-windows-x64，或用参数指定："
    Say-Info "  install.bat -BasaltRoot `"D:\basalt`""
    Say-Info "（目录里应当有 basalt-v0.7.2-windows-x64\serve\handler.py）"
    exit 1
}
$ROOT = $hit.Root
$TREE = $hit.Tree
Say-Ok "安装根目录：$ROOT"
Say-Info "引擎目录：  $TREE"

$handler = Join-Path $TREE 'serve\handler.py'
$webDir  = Join-Path $TREE 'serve\web'
$srcChat = Join-Path $KitDir 'chat.html'

if (-not (Test-Path -LiteralPath $srcChat)) {
    Say-Bad "部署包里缺 chat.html，请重新拷贝完整的 basalt-webui-kit 目录。"
    exit 1
}

# ---------------------------------------------------------------- 2. 安装页面
Say-Head "2/5  安装 chat.html"

$dstChat = Join-Path $webDir 'chat.html'
if (Test-Path -LiteralPath $dstChat) {
    $bak = "$dstChat.bak-$Stamp"
    if ($PSCmdlet.ShouldProcess($bak, '备份已有 chat.html')) {
        Copy-Item -LiteralPath $dstChat -Destination $bak -Force
        Say-Ok "已备份旧页面 → chat.html.bak-$Stamp"
    }
}
if ($PSCmdlet.ShouldProcess($dstChat, '写入 chat.html')) {
    Copy-Item -LiteralPath $srcChat -Destination $dstChat -Force
    $kb = [math]::Round((Get-Item -LiteralPath $dstChat).Length / 1KB, 1)
    Say-Ok "已写入 serve\web\chat.html（$kb KB）"
}

# 控制台首页：替换引擎自带的监控面板（原文件保留备份，可随时还原）
$srcDash = Join-Path $KitDir 'index.html'
$dstDash = Join-Path $webDir 'index.html'
if (Test-Path -LiteralPath $srcDash) {
    if (Test-Path -LiteralPath $dstDash) {
        $dashBak = "$dstDash.orig-basalt-$Stamp"
        if ($PSCmdlet.ShouldProcess($dashBak, '备份自带监控面板')) {
            Copy-Item -LiteralPath $dstDash -Destination $dashBak -Force
            Say-Ok "已备份自带面板 → index.html.orig-basalt-$Stamp"
        }
    }
    if ($PSCmdlet.ShouldProcess($dstDash, '写入中文控制台首页')) {
        Copy-Item -LiteralPath $srcDash -Destination $dstDash -Force
        Say-Ok '已写入中文控制台首页（根路径 /）'
    }
} else {
    Say-Warn '部署包内没有 index.html，跳过控制台首页安装'
}

# 中文请求监视页：替换引擎自带的英文页
$srcMon = Join-Path $KitDir 'monitor.html'
$dstMon = Join-Path $webDir 'monitor.html'
if (Test-Path -LiteralPath $srcMon) {
    if (Test-Path -LiteralPath $dstMon) {
        if ($PSCmdlet.ShouldProcess("$dstMon.orig-basalt-$Stamp", '备份自带监视页')) {
            Copy-Item -LiteralPath $dstMon -Destination "$dstMon.orig-basalt-$Stamp" -Force
            Say-Ok "已备份自带监视页 → monitor.html.orig-basalt-$Stamp"
        }
    }
    if ($PSCmdlet.ShouldProcess($dstMon, '写入中文监视页')) {
        Copy-Item -LiteralPath $srcMon -Destination $dstMon -Force
        Say-Ok '已写入中文请求监视页（/api-monitor）'
    }
}

# 主题样式表：三个页面共用，缺了主题切换会失效
$srcTheme = Join-Path $KitDir 'theme.css'
if (Test-Path -LiteralPath $srcTheme) {
    $dstTheme = Join-Path $webDir 'theme.css'
    if ($PSCmdlet.ShouldProcess($dstTheme, '写入主题样式表')) {
        Copy-Item -LiteralPath $srcTheme -Destination $dstTheme -Force
        Say-Ok '已写入 theme.css（主题切换）'
    }
}

# 管理辅助服务：模型管理 / 引擎更新 / 服务启停靠它执行
foreach ($f in @('basalt-admin.py', 'start-admin.bat')) {
    $src = Join-Path $KitDir $f
    if (Test-Path -LiteralPath $src) {
        $dst = Join-Path $ROOT $f
        if ($PSCmdlet.ShouldProcess($dst, "写入 $f")) {
            Copy-Item -LiteralPath $src -Destination $dst -Force
            Say-Ok "已写入 $f（管理服务，端口 8090）"
        }
    }
}

# ---------------------------------------------------------------- 3. 打补丁
Say-Head "3/5  给 handler.py 补 .html 白名单"
function Patch-Handler([string]$file) {
    $text = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8)
    if ($text -match '"\.html"') { return 'already' }

    $m = [regex]::Match($text, '(?s)(types\s*=\s*\{)(.*?)(\})')
    if (-not $m.Success) { return 'nomatch' }

    $g = $m.Groups[2]
    $inner = $g.Value.TrimEnd()
    if (-not $inner.EndsWith(',')) { $inner = $inner + ',' }
    $inner = $inner + ' ".html": "text/html; charset=utf-8"'

    $new = $text.Substring(0, $g.Index) + $inner + $text.Substring($g.Index + $g.Length)
    $enc = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($file, $new, $enc)
    return 'patched'
}

$state = 'skipped'
if ($PSCmdlet.ShouldProcess($handler, '补 .html 静态类型')) {
    $bak = "$handler.bak-$Stamp"
    Copy-Item -LiteralPath $handler -Destination $bak -Force
    $state = Patch-Handler $handler
}

switch ($state) {
    'already' {
        Say-Ok "补丁已存在，跳过（无需重复打）"
        Remove-Item -LiteralPath "$handler.bak-$Stamp" -Force -ErrorAction SilentlyContinue
    }
    'patched' {
        Say-Ok "已插入 .html → text/html（原文件备份 handler.py.bak-$Stamp）"
    }
    'nomatch' {
        Say-Bad "没在 handler.py 里找到 types 字典，版本可能已变。"
        Say-Info "请手动在 /web/ 静态白名单里加：`".html`": `"text/html; charset=utf-8`""
    }
    'skipped' { Say-Warn "已跳过（-WhatIf 模式）" }
}

# 语法自检：能解析说明补丁没破坏文件。
# 返回 $true 通过 / $false 失败 / $null 没有可用 python（此时跳过校验，不能因此回滚）。
# Win10 上常没有 python 命令，只有 py 启动器；而 WindowsApps 里的 python 是商店占位符，会弹窗，必须排除。
function Test-PySyntax([string]$file, [string]$root) {
    $code = "import ast,sys;ast.parse(open(sys.argv[1],encoding='utf-8').read())"
    $cands = @()
    $venv = Join-Path $root '.venv\Scripts\python.exe'
    if (Test-Path -LiteralPath $venv) { $cands += , @($venv) }
    foreach ($name in @('python', 'py')) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -notlike '*WindowsApps*') {
            if ($name -eq 'py') { $cands += , @('py', '-3') } else { $cands += , @('python') }
        }
    }
    if ($cands.Count -eq 0) { return $null }
    foreach ($c in $cands) {
        try {
            $exe = $c[0]
            $pre = @()
            if ($c.Count -gt 1) { $pre = $c[1..($c.Count - 1)] }
            & $exe @pre -c $code $file 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { return $true }
        } catch { }
    }
    return $false
}
if ($state -eq 'patched') {
    $chk = Test-PySyntax $handler $ROOT
    if ($chk -eq $true) { Say-Ok "handler.py 语法校验通过" }
    elseif ($null -eq $chk) { Say-Warn '没找到可用的 python，跳过语法校验（补丁已保留）' }
    else {
        Say-Bad "语法校验失败，正在回滚……"
        Copy-Item -LiteralPath "$handler.bak-$Stamp" -Destination $handler -Force
        Say-Warn "已回滚到打补丁前的 handler.py，网页对话将不可用（请手动打补丁）"
    }
}

# 监视记录的截断规则：改成保留首尾，否则 agent 请求里排在末尾的本轮用户输入会被截掉
$monitorPy = Join-Path $TREE 'serve\monitor.py'
if (Test-Path -LiteralPath $monitorPy) {
    $mstate = 'skipped'
    if ($PSCmdlet.ShouldProcess($monitorPy, '改监视记录截断规则')) {
        Copy-Item -LiteralPath $monitorPy -Destination "$monitorPy.bak-$Stamp" -Force
        $mtext = [IO.File]::ReadAllText($monitorPy, [Text.Encoding]::UTF8)
        if ($mtext -match '中间省略') {
            $mstate = 'already'
        } else {
            $pat = '(?s)def _truncate\(value: str\) -> tuple\[str, bool\]:\r?\n    return value\[:CHARS\], len\(value\) > CHARS'
            if ([regex]::IsMatch($mtext, $pat)) {
                $rep = @"
def _truncate(value: str) -> tuple[str, bool]:
    """Keep the head and the tail of an over-long field. The newest user turn sits at the end of a
    request body, so a head-only cut would drop exactly the part worth reading."""
    if len(value) <= CHARS:
        return value, False
    gap = "\n…[中间省略 %d 字]…\n" % (len(value) - CHARS)
    keep = CHARS - len(gap)
    head = keep // 2
    return value[:head] + gap + value[-(keep - head):], True
"@
                [IO.File]::WriteAllText($monitorPy, [regex]::Replace($mtext, $pat, $rep), (New-Object System.Text.UTF8Encoding($false)))
                $mstate = 'patched'
            } else { $mstate = 'nomatch' }
        }
    }
    switch ($mstate) {
        'already' { Say-Ok 'monitor.py 截断规则已是首尾保留'; Remove-Item -LiteralPath "$monitorPy.bak-$Stamp" -Force -ErrorAction SilentlyContinue }
        'patched' {
            $mchk = Test-PySyntax $monitorPy $ROOT
            if ($mchk -eq $true) { Say-Ok "monitor.py 已改为保留首尾（原文件备份 monitor.py.bak-$Stamp）" }
            elseif ($null -eq $mchk) { Say-Warn 'monitor.py 已改为保留首尾（没找到 python，跳过语法校验）' }
            else {
                Copy-Item -LiteralPath "$monitorPy.bak-$Stamp" -Destination $monitorPy -Force
                Say-Warn 'monitor.py 语法校验失败，已回滚；监视页仍可用，但 agent 输入可能看不到末尾'
            }
        }
        'nomatch' { Say-Warn 'monitor.py 里没找到 _truncate，版本可能已变，未改动' }
        default { }
    }
}
Say-Head "4/5  配置体检与启动器"

$cfgPath = Join-Path $ROOT 'basalt_config.json'
$port = 8080

if (Test-Path -LiteralPath $cfgPath) {
    try {
        $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($cfg.PSObject.Properties['server'] -and $cfg.server.PSObject.Properties['port']) {
            $port = [int]$cfg.server.port
        }

        if (-not $SkipConfig) {
            $need = $true
            if ($cfg.PSObject.Properties['engine'] -and $cfg.engine -and
                $cfg.engine.PSObject.Properties['fit-max-tokens']) {
                $need = $false
            }
            if ($need) {
                if (-not $cfg.PSObject.Properties['engine'] -or -not $cfg.engine) {
                    $cfg | Add-Member -NotePropertyName engine -NotePropertyValue ([pscustomobject]@{}) -Force
                }
                $cfg.engine | Add-Member -NotePropertyName 'fit-max-tokens' -NotePropertyValue $true -Force
                if ($PSCmdlet.ShouldProcess($cfgPath, '写入 fit-max-tokens')) {
                    Copy-Item -LiteralPath $cfgPath -Destination "$cfgPath.bak-$Stamp" -Force
                    $json = $cfg | ConvertTo-Json -Depth 12
                    [IO.File]::WriteAllText($cfgPath, $json, (New-Object System.Text.UTF8Encoding($false)))
                    Say-Ok "已开启 fit-max-tokens（防止 max_tokens 超限报 400）"
                }
            } else {
                Say-Ok "fit-max-tokens 已是开启状态"
            }
        } else {
            Say-Warn "按 -SkipConfig 跳过配置修改"
        }
    } catch {
        Say-Warn "basalt_config.json 解析失败，未做修改：$($_.Exception.Message)"
    }
} else {
    Say-Warn "未找到 basalt_config.json，跳过配置体检（端口按 $port 处理）"
}

# 启动器：服务端
$starter = Join-Path $ROOT 'start-basalt.bat'
if (-not (Test-Path -LiteralPath $starter)) {
    $bat = @"
@echo off
chcp 65001 >nul
setlocal
set "ROOT=$ROOT"
set "TREE=$TREE"
if exist "%ROOT%\cuda\bin" set "PATH=%ROOT%\cuda\bin;%PATH%"
set "PY=%ROOT%\.venv\Scripts\python.exe"
if not exist "%PY%" set "PY=python"
cd /d "%TREE%"
"%TREE%\bin\basalt.exe" serve --config "%ROOT%\basalt_config.json" --python "%PY%" %*
endlocal
"@
    if ($PSCmdlet.ShouldProcess($starter, '生成启动脚本')) {
        [IO.File]::WriteAllText($starter, $bat, (New-Object System.Text.UTF8Encoding($false)))
        Say-Ok "已生成 start-basalt.bat"
    }
} else {
    Say-Ok "start-basalt.bat 已存在"
}

# 快捷入口：打开网页对话
$openBat = Join-Path $ROOT '打开网页对话.bat'
$openTxt = "@echo off`r`nrem Open Basalt webchat (server must be running)`r`nstart `"`" `"http://127.0.0.1:$port/web/chat.html`"`r`n"
if ($PSCmdlet.ShouldProcess($openBat, '生成快捷入口')) {
    [IO.File]::WriteAllText($openBat, $openTxt, (New-Object System.Text.UTF8Encoding($false)))
    Say-Ok "已生成 打开网页对话.bat"
}

# ---------------------------------------------------------------- 5. 自检
Say-Head "5/5  连通性自检（端口 $port）"

function Get-Code([string]$url) {
    try {
        $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 4 -ErrorAction Stop
        return [int]$r.StatusCode
    } catch {
        if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
        return 0
    }
}

$base = "http://127.0.0.1:$port"
$health = Get-Code "$base/health"

if ($health -eq 200) {
    Say-Ok "/health          200  服务在运行"
    $c1 = Get-Code "$base/web/chat.html"
    $c2 = Get-Code "$base/api-monitor"
    if ($c1 -eq 200) { Say-Ok "/web/chat.html   200  网页对话可用" }
    else { Say-Bad "/web/chat.html   $c1  补丁未生效，请重启服务后再试" }
    if ($c2 -eq 200) { Say-Ok "/api-monitor     200  请求监视页可用（引擎自带）" }
    else { Say-Bad "/api-monitor     $c2  异常，检查引擎版本" }
} else {
    Say-Warn "服务未启动（/health 返回 $health），跳过在线自检。"
    Say-Info "先运行 $ROOT\start-basalt.bat，看到 [server] ready 后重跑本脚本即可自检。"
}

# ---------------------------------------------------------------- 收尾
Write-Host " "
Write-Host "  ------------------------------------------------" -ForegroundColor DarkGray
Write-Host "  部署完成。访问地址：" -ForegroundColor White
Write-Host "    网页对话    $base/web/chat.html" -ForegroundColor Cyan
Write-Host "    请求监视    $base/api-monitor" -ForegroundColor Cyan
Write-Host "    控制台首页  $base/" -ForegroundColor Cyan
Write-Host " "
Write-Host "  提示：升级 Basalt 会覆盖 handler.py，补丁需重跑本脚本。" -ForegroundColor Yellow
Write-Host " "
