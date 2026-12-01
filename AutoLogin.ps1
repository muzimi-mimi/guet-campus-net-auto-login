<#
=============================================================================
 校园网门户自动登录（Dr.COM / 哆点 认证门户）—— 唯一入口

 门户 : http://10.0.1.5/   （桂林电子科技大学，page_name = youxianbendi_17）

 登录顺序（哪一种成功就停）：
   1) GET /drcom/chkstatus      已在线则直接收工
   2) 预热门户页                让 AC 登记本机
   3) 浏览器自动化（主力）      用 Edge/Chrome 的 DevTools 协议填表提交，
                                与人工登录完全等价
   4) HTTP 接口（备用）         只在前者失败时兜底

 依赖：Windows PowerShell 5.1+、Edge 或 Chrome。无第三方模块。
 配置：同目录 config.json（不入库），模板见 config.example.json。

 退出码：0 = 已在线/认证成功   1 = 认证失败   2 = 配置错误

 参数：
   -Force        即使已在线也强制登录一次
   -NoBrowser    只用 HTTP 接口，不启动浏览器
   -NoHttp       只用浏览器，跳过 HTTP 备用方式
   -StatusOnly   只打印状态与探测信息
   -Logout       只注销，不登录（自测用）
   -TestBrowser  只探测门户页面结构，不提交
   -ConfigPath   指定配置文件（默认同目录 config.json）
=============================================================================
#>
[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$NoBrowser,
    [switch]$NoHttp,
    [switch]$StatusOnly,
    [switch]$Logout,
    [switch]$TestBrowser,
    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'
$script:PortalRoot = $PSScriptRoot

. (Join-Path $script:PortalRoot 'lib\Config.ps1')
. (Join-Path $script:PortalRoot 'lib\Common.ps1')
. (Join-Path $script:PortalRoot 'lib\PortalHttp.ps1')
. (Join-Path $script:PortalRoot 'lib\PortalBrowser.ps1')

# ============================== 配置加载 ==============================
$configFile = if ($ConfigPath) { $ConfigPath } else { Join-Path $script:PortalRoot 'config.json' }

# 首次运行自动按模板生成，模板里的默认学号/密码/供应商即为开箱可用的默认值
if (-not $ConfigPath) {
    $examplePath = Join-Path $script:PortalRoot 'config.example.json'
    if (Initialize-PortalConfigFile -Path $configFile -ExamplePath $examplePath) {
        Write-PortalLog ("未找到 config.json，已按 config.example.json 的默认参数生成：{0}" -f $configFile)
    }
}

try {
    $cfg = Get-PortalConfig -Path $configFile
}
catch {
    Write-PortalLog ("配置错误：{0}" -f $_.Exception.Message) 'ERROR'
    exit 2
}

$script:PortalHost = $cfg.PortalHost
$script:PortalUrl  = $cfg.PortalUrl
$script:CdpPort    = $cfg.CdpPort
$script:LogMaxKB   = $cfg.LogMaxKB

$suffix       = Get-CarrierSuffix $cfg.Carrier
$userNoSuffix = $cfg.Account
$userPortal   = $cfg.Account + $suffix

function Format-Online {
    param($Value)
    if ($null -eq $Value) { return '未知' }
    if ($Value) { return 'True' }
    return 'False'
}

# ================================ 主流程 ================================
try {
    Write-PortalLog '==================== 门户自动登录启动 ===================='
    Write-PortalLog ("账号={0}  通道={1}（后缀'{2}'）  后缀模式={3}" -f $cfg.Account, $cfg.Carrier, $suffix, $cfg.SuffixMode)
    Write-PortalLog ("门户={0}  脚本目录={1}" -f $cfg.PortalUrl, $script:PortalRoot)
    Write-PortalLog ("配置={0}" -f $configFile)

    # ---------------------------- 只查状态 ----------------------------
    if ($StatusOnly) {
        $st  = Get-PortalStatus
        $v4  = Get-LocalIPv4
        $v6  = @(Get-LocalIPv6List)
        $ok  = Test-PortalTcp -HostName $cfg.PortalHost -Port 80
        $mk  = Invoke-PortalPrime

        Write-PortalLog ("状态：Online={0}  Uid={1}" -f (Format-Online $st.Online), $st.Uid)
        Write-PortalLog ("本机 IPv4={0}   门户 80 可达={1}" -f $v4, $ok)
        Write-PortalLog ("本机 IPv6 候选={0}" -f ($(if ($v6.Count) { $v6 -join ' , ' } else { '(无)' })))
        Write-PortalLog ("门户页标记=Dr.COMWebLoginID_{0}.htm" -f $mk)
        Write-PortalLog ("浏览器={0}" -f (Get-BrowserPath))
        exit 0
    }

    # ---------------------------- 只注销 ----------------------------
    if ($Logout) {
        Write-PortalLog '【自测】正在注销当前认证…'
        Write-PortalLog ("注销返回：{0}" -f (Invoke-PortalLogout))
        Start-Sleep -Seconds 3
        Write-PortalLog ("注销后状态：Online={0}" -f (Format-Online (Get-PortalStatus).Online))
        Write-PortalLog '【自测】已注销。再运行一次（或 run.cmd test）验证能否自动登回。'
        exit 0
    }

    # ------------------------ 只探测浏览器通道 ------------------------
    if ($TestBrowser) {
        Write-PortalLog ("浏览器={0}" -f (Get-BrowserPath))
        $probe = Invoke-BrowserProbe
        if (-not $probe) {
            Write-PortalLog '浏览器自动化通道不可用（详见上文）' 'ERROR'
            exit 1
        }
        Write-PortalLog ("页面探测返回：{0}" -f $probe)
        exit 0
    }

    # ---------------------------- 正式登录 ----------------------------
    $success        = $false
    $lastMsg        = ''
    $browserStarted = $false
    $browserSkips   = 0        # 浏览器通道连续启动失败次数

    for ($round = 1; $round -le $cfg.MaxTry; $round++) {

        if (-not (Test-PortalTcp -HostName $cfg.PortalHost -Port 80 -TimeoutMs 2000)) {
            Write-PortalLog ("第 {0}/{1} 轮：门户 {2}:80 暂不可达，{3}s 后重试" -f $round, $cfg.MaxTry, $cfg.PortalHost, $cfg.RetryDelaySec) 'WARN'
            if ($round -lt $cfg.MaxTry) { Start-Sleep -Seconds $cfg.RetryDelaySec }
            continue
        }

        if (-not $Force) {
            $st = Get-PortalStatus
            if ($st.Online -eq $true) {
                Write-PortalLog ("检测到网络已在线（uid={0}），无需登录" -f $st.Uid)
                $success = $true
                break
            }
            if (-not $st.Known) {
                Write-PortalLog '状态接口无响应，按离线处理' 'WARN'
            }
        }

        $marker = Invoke-PortalPrime
        if ($marker) {
            Write-PortalLog ("第 {0}/{1} 轮：已预热门户页（Dr.COMWebLoginID_{2}.htm）" -f $round, $cfg.MaxTry, $marker)
        }

        # 本轮账号写法：none = 纯账号；portal = 交给门户按下拉框拼后缀
        switch ($cfg.SuffixMode) {
            'none'   { $mode = 'none' }
            'portal' { $mode = 'portal' }
            default  { $mode = if ($round % 2 -eq 1) { 'none' } else { 'portal' } }
        }
        $userNow = if ($mode -eq 'none') { $userNoSuffix } else { $userPortal }

        # 本机 IPv6 每轮只取一次，浏览器与 HTTP 共用同一个值
        $ips6 = @(Get-LocalIPv6List)
        $ip6  = Select-IPv6Candidate -Candidates $ips6 -Round $round

        # ---- 主力：浏览器自动化 ----
        # 连续 3 轮都起不来（例如配置目录被另一个 Edge 实例占用）时，
        # 后续轮次直接走 HTTP，避免每轮白等 18 秒端口就绪。
        if ($NoBrowser) {
            $lastMsg = '已用 -NoBrowser 禁用浏览器方式'
            Write-PortalLog $lastMsg 'WARN'
        }
        elseif ($browserSkips -ge 3) {
            Write-PortalLog ("第 {0}/{1} 轮：浏览器通道连续 {2} 轮无法启动，本轮只走 HTTP" -f $round, $cfg.MaxTry, $browserSkips) 'WARN'
        }
        else {
            Write-PortalLog ("第 {0}/{1} 轮：浏览器方式（写法={2} 提交账号='{3}' IPv4={4} IPv6={5}）" -f `
                             $round, $cfg.MaxTry, $mode, $userNow, (Get-LocalIPv4), $ip6)

            # 浏览器通道的任何意外（资产文件缺失、目录权限、CDP 异常）都不应该
            # 终止整个重试流程，降级到 HTTP 备用通道继续
            try {
                $b = Invoke-BrowserLogin -Account $cfg.Account -Password $cfg.Password `
                                         -Carrier $cfg.Carrier -SuffixMode $mode -Ip6 $ip6
            }
            catch {
                $b = New-BrowserLoginResult $false ("浏览器通道异常：{0}" -f $_.Exception.Message)
                Write-PortalLog ("浏览器通道抛出未处理异常，本轮改走 HTTP：{0}" -f $_.Exception.Message) 'WARN'
            }

            if ($b.Started) { $browserStarted = $true; $browserSkips = 0 }
            else            { $browserSkips++ }

            if ($b.Ok) {
                Write-PortalLog ("浏览器登录成功：{0}" -f $b.Info)
                $success = $true
                break
            }
            $lastMsg = $b.Info
            Write-PortalLog ("第 {0}/{1} 轮：浏览器方式未成功 — {2}" -f $round, $cfg.MaxTry, $b.Info) 'WARN'
        }

        # ---- 备用：HTTP 接口 ----
        if ($cfg.HttpFallback -and -not $NoHttp -and -not $success) {
            $md5Flag = Get-PortalMd5Flag
            $r = Invoke-PortalLogin -User $userNow -Password $cfg.Password -UseMd5 ([bool]($md5Flag -eq 1)) -Ip6 $ip6
            Write-PortalLog ("第 {0}/{1} 轮：HTTP 备用方式（账号='{2}' v6ip={3}）返回 {4}" -f `
                             $round, $cfg.MaxTry, $userNow, $ip6, $r.Message)
            if ($r.Ok) {
                Start-Sleep -Seconds 3
                if ((Get-PortalStatus).Online -eq $true) {
                    Write-PortalLog 'HTTP 备用方式登录成功'
                    $success = $true
                    break
                }
            }
            $lastMsg = $r.Message
        }

        if ($round -lt $cfg.MaxTry) { Start-Sleep -Seconds $cfg.RetryDelaySec }
    }

    # ---------------------------- 结果判定 ----------------------------
    $finalStatus = Get-PortalStatus
    Write-PortalLog ("最终状态：Online={0}  Uid={1}" -f (Format-Online $finalStatus.Online), $finalStatus.Uid)

    if ($finalStatus.Online -eq $true) {
        if ($success) { Write-PortalLog '结果：认证成功，网络已通畅' }
        else          { Write-PortalLog '结果：最终复查确认已在线' }
        $success = $true
    }
    else {
        Write-PortalLog ("结果：认证未成功，最后信息：{0}" -f $lastMsg) 'ERROR'
        Write-PortalLog '排查建议：run.cmd browser 看页面结构；run.cmd status 看网络与门户连通性。' 'WARN'
    }

    # ---------------------------- 浏览器收尾 ----------------------------
    if ($cfg.OpenBrowser -and -not $NoBrowser) {
        if ($browserStarted) {
            Write-PortalLog '浏览器窗口已打开在门户页'
        }
        elseif (Test-PortalTcp -HostName $cfg.PortalHost -Port 80) {
            try {
                Start-Process $cfg.PortalUrl
                Write-PortalLog ("已打开浏览器：{0}" -f $cfg.PortalUrl)
            }
            catch {
                Write-PortalLog ("打开浏览器失败：{0}" -f $_.Exception.Message) 'WARN'
            }
        }
        else {
            Write-PortalLog '门户不可达，跳过打开浏览器' 'WARN'
        }
    }

    Write-PortalLog '==================== 门户自动登录结束 ===================='
}
catch {
    Write-PortalLog ("未预期的错误：{0}" -f $_.Exception.Message) 'ERROR'
    Write-PortalLog ($_.ScriptStackTrace) 'ERROR'
    exit 1
}

if ($success) { exit 0 } else { exit 1 }
