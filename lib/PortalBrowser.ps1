<#
=============================================================================
 PortalBrowser.ps1 —— 浏览器自动化通道（CDP，主力方案）
   启动/复用带调试端口的 Edge/Chrome，通过 DevTools 协议在门户页里
   执行 assets/LoginScript.js，等价于"人工点一遍"。

 为什么主力是它：门户的 HTTP 登录接口在离线瞬间极不稳定（实测连续
 203 Bad request(2)），而浏览器提交走的是门户自己的逻辑，成功率最高。
=============================================================================
#>

function New-BrowserLoginResult {
    param([bool]$Ok, [string]$Info, [string]$Step = '', [string]$Raw = '', [bool]$Started = $false)
    return [pscustomobject]@{ Ok = $Ok; Info = $Info; Step = $Step; Raw = $Raw; Started = $Started }
}

function Get-BrowserPath {
    $candidates = @(
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
        "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe"
    )
    foreach ($p in $candidates) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    return ''
}

# /json/list 返回的是本机调试端口上的目标列表；走 Invoke-PortalGet 以复用"绕过系统代理"
function Get-CdpTargetsJson {
    param([int]$Port, [int]$TimeoutSec = 4)
    return Invoke-PortalGet -Url ('http://127.0.0.1:{0}/json/list' -f $Port) -TimeoutSec $TimeoutSec
}

# 启动（或复用）带调试端口的浏览器，返回 @{ WsUrl; PageUrl }
function Start-AutomationBrowser {
    param([int]$Port, [string]$ProfileDir, [string]$Url)

    $json = Get-CdpTargetsJson -Port $Port
    if ($json) {
        Write-PortalLog ("复用已开启调试端口的浏览器（端口 {0}）" -f $Port) 'DEBUG'
    }
    else {
        $browser = Get-BrowserPath
        if (-not $browser) {
            Write-PortalLog '找不到 Edge/Chrome 可执行文件' 'ERROR'
            return $null
        }
        if (-not (Test-Path -LiteralPath $ProfileDir)) {
            New-Item -ItemType Directory -Force -Path $ProfileDir | Out-Null
        }
        # Edge 136+ 要求开调试端口必须使用非默认配置目录，否则端口不监听
        $argList = @(
            "--remote-debugging-port=$Port",
            "--user-data-dir=$ProfileDir",
            '--no-first-run',
            '--no-default-browser-check',
            '--disable-sync',
            '--disable-features=msEdgeWelcomePage,msEdgeIdentityFeature',
            '--window-size=1150,820',
            $Url
        )
        Write-PortalLog ("启动浏览器：{0}（调试端口 {1}）" -f $browser, $Port)
        try {
            Start-Process -FilePath $browser -ArgumentList $argList | Out-Null
        }
        catch {
            Write-PortalLog ("启动浏览器失败：{0}" -f $_.Exception.Message) 'ERROR'
            return $null
        }
        for ($i = 0; $i -lt 30; $i++) {
            Start-Sleep -Milliseconds 600
            $json = Get-CdpTargetsJson -Port $Port
            if ($json) { break }
        }
        if (-not $json) {
            # 常见原因：同配置目录已被另一个（无调试端口的）浏览器实例占用
            Write-PortalLog '浏览器调试端口未就绪（可能该配置目录已被其它实例占用）' 'WARN'
            return $null
        }
    }

    try { $targets = @($json | ConvertFrom-Json) }
    catch {
        Write-PortalLog '调试端口返回的不是合法 JSON' 'WARN'
        return $null
    }

    $pages = @($targets | Where-Object { $_.type -eq 'page' -and $_.webSocketDebuggerUrl })
    if ($pages.Count -eq 0) {
        Write-PortalLog '没有可用的浏览器页面目标' 'WARN'
        return $null
    }

    # 优先选门户页；否则选第一个非浏览器内部页
    $page = @($pages | Where-Object { $_.url -like "*$($script:PortalHost)*" }) | Select-Object -First 1
    if (-not $page) {
        $page = @($pages | Where-Object { $_.url -notlike 'edge://*' -and $_.url -notlike 'chrome://*' }) | Select-Object -First 1
    }
    if (-not $page) { $page = $pages[0] }

    return @{ WsUrl = $page.webSocketDebuggerUrl; PageUrl = $page.url }
}

# 在页面里执行 JS 表达式，返回结果字符串。
# -TolerateNavigation：提交表单后页面跳转会关闭 WebSocket，这属于预期行为，
#   此时返回 'CDP-NAVIGATED'，由调用方改用 chkstatus 轮询判定，而不是判失败。
function Invoke-CdpEvaluate {
    param(
        [string]$WsUrl,
        [string]$Expression,
        [int]$TimeoutSec = 60,
        [switch]$TolerateNavigation
    )

    $ws = $null
    $cts = $null
    $sent = $false
    try {
        $ws  = New-Object System.Net.WebSockets.ClientWebSocket
        $cts = New-Object System.Threading.CancellationTokenSource
        $cts.CancelAfter($TimeoutSec * 1000)
        $tok = $cts.Token

        $ws.ConnectAsync([Uri]$WsUrl, $tok).GetAwaiter().GetResult() | Out-Null

        $payload = @{
            id     = 1
            method = 'Runtime.evaluate'
            params = @{
                expression    = $Expression
                awaitPromise  = $true
                returnByValue = $true
                userGesture   = $true
            }
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 8 -Compress))
        $seg   = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $bytes)
        $ws.SendAsync($seg, [Net.WebSockets.WebSocketMessageType]::Text, $true, $tok).GetAwaiter().GetResult() | Out-Null
        $sent = $true

        $buf = New-Object byte[] 262144
        $sb  = New-Object Text.StringBuilder
        while ($true) {
            $seg2 = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $buf)
            $res  = $ws.ReceiveAsync($seg2, $tok).GetAwaiter().GetResult()

            if ($res.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) {
                if ($TolerateNavigation) { return 'CDP-NAVIGATED' }
                return $null
            }

            [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $res.Count))
            if (-not $res.EndOfMessage) { continue }

            $raw = $sb.ToString()
            [void]$sb.Clear()

            $obj = $null
            try { $obj = $raw | ConvertFrom-Json } catch { continue }
            if (-not $obj -or $obj.id -ne 1) { continue }   # 页面的运行期事件，忽略

            if ($obj.result -and $obj.result.exceptionDetails) {
                $ex  = $obj.result.exceptionDetails
                $msg = $ex.text
                try { if ($ex.exception.description) { $msg = $ex.exception.description } } catch { }
                return "JS-EXCEPTION: $msg"
            }
            if ($obj.error) { return ('CDP-ERROR: ' + ($obj.error | ConvertTo-Json -Depth 5 -Compress)) }
            if ($obj.result -and $obj.result.result -and
                ($obj.result.result.PSObject.Properties.Name -contains 'value')) {
                return [string]$obj.result.result.value
            }
            return ($obj | ConvertTo-Json -Depth 8 -Compress)
        }
    }
    catch {
        # 已经发出去的命令因为跳转/关闭而收不到回复 —— 不等于失败
        if ($sent -and $TolerateNavigation) { return 'CDP-NAVIGATED' }
        return "CDP-EXC: $($_.Exception.Message)"
    }
    finally {
        if ($ws)  { try { $ws.Dispose() }  catch { } }
        if ($cts) { try { $cts.Dispose() } catch { } }
    }
}

# 读取 assets 下的注入脚本，并把 __PARAMS__ 替换成 JSON 字面量
function Get-InjectedScript {
    param([string]$FileName, [hashtable]$Parameters = $null)

    $path = Join-Path $script:PortalRoot (Join-Path 'assets' $FileName)
    if (-not (Test-Path -LiteralPath $path)) { throw ("注入脚本缺失：{0}" -f $path) }

    $code = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    if ($null -eq $Parameters) { return $code }        # 无参脚本（如 ProbeScript.js）原样返回

    if ($code -notmatch '__PARAMS__') { throw ("注入脚本缺少 __PARAMS__ 占位符：{0}" -f $path) }

    $json = $Parameters | ConvertTo-Json -Depth 4 -Compress
    return $code.Replace('__PARAMS__', $json)
}

# 登录失败但原因明确、无需再等 45 秒的步骤
function Get-FatalSubmitStep {
    return @{
        'form-not-found'   = '页面上找不到登录表单（可能已在线，或门户改版）'
        'input-not-found'  = '表单里缺少账号/密码输入框（门户改版）'
        'pass-empty-abort' = '密码无法写入页面，已拒绝提交空密码'
    }
}

# 完整走一遍浏览器登录：打开门户 → 填表提交 → 轮询状态确认真实上线
# 返回值里的 Started 表示"浏览器是否真的连上了调试端口"，
# 供调用方区分"起不来"（可降级）与"起来了但没登上"（换写法重试）。
function Invoke-BrowserLogin {
    param(
        [string]$Account,
        [string]$Password,
        [string]$Carrier,
        [string]$SuffixMode = 'none',
        [string]$Ip6 = ''
    )

    $target = Start-AutomationBrowser -Port $script:CdpPort -ProfileDir $script:ProfileDir -Url $script:PortalUrl
    if (-not $target) {
        return (New-BrowserLoginResult $false '浏览器启动失败或调试端口未就绪')
    }

    try {
        if ($target.PageUrl -notlike "*$($script:PortalHost)*") {
            $nav = "location.href={0}; 'navigating'" -f (ConvertTo-Json $script:PortalUrl -Compress)
            [void](Invoke-CdpEvaluate -WsUrl $target.WsUrl -Expression $nav -TimeoutSec 20 -TolerateNavigation)
            Start-Sleep -Seconds 4
        }

        $js = Get-InjectedScript -FileName 'LoginScript.js' -Parameters @{
            account    = $Account
            password   = $Password
            carrier    = $Carrier
            ipv4       = (Get-LocalIPv4)
            ipv6       = $Ip6
            suffixMode = $SuffixMode
        }

        Write-PortalLog '已连接浏览器，正在填写登录表单…'
        $raw = Invoke-CdpEvaluate -WsUrl $target.WsUrl -Expression $js -TimeoutSec 60 -TolerateNavigation
        Write-PortalLog ("浏览器自动化返回：{0}" -f $raw)

        $step = ''
        if ($raw -like 'CDP-EXC:*' -or $raw -like 'CDP-ERROR:*' -or $raw -like 'JS-EXCEPTION:*') {
            return (New-BrowserLoginResult $false $raw $step $raw -Started $true)
        }

        if ($raw -and $raw -ne 'CDP-NAVIGATED') {
            $obj = $null
            try { $obj = $raw | ConvertFrom-Json } catch { }
            if ($obj -and $obj.step) { $step = [string]$obj.step }
        }

        $fatal = Get-FatalSubmitStep
        if ($step -and $fatal.ContainsKey($step)) {
            return (New-BrowserLoginResult $false $fatal[$step] $step $raw -Started $true)
        }
        if ($step -like 'submit-error*') {
            return (New-BrowserLoginResult $false ("提交时页面脚本报错：{0}" -f $step) $step $raw -Started $true)
        }
        if ($raw -eq 'CDP-NAVIGATED') {
            Write-PortalLog '提交后页面已跳转（WebSocket 关闭属预期），改为轮询状态确认'
        }

        # 提交已发出：以门户状态为准，最多等 45 秒
        for ($i = 0; $i -lt 15; $i++) {
            Start-Sleep -Seconds 3
            $st = Get-PortalStatus
            if ($st.Online -eq $true) {
                return (New-BrowserLoginResult $true ("已在线 uid={0}" -f $st.Uid) $step $raw -Started $true)
            }
        }
        return (New-BrowserLoginResult $false ("提交后仍未在线（步骤：{0}）" -f $step) $step $raw -Started $true)
    }
    catch {
        # 注入脚本缺失、磁盘读失败等：浏览器已起来，但这一轮做不了事
        return (New-BrowserLoginResult $false ("浏览器通道异常：{0}" -f $_.Exception.Message) '' '' -Started $true)
    }
}

# -TestBrowser：只探测页面结构，不提交
function Invoke-BrowserProbe {
    $target = Start-AutomationBrowser -Port $script:CdpPort -ProfileDir $script:ProfileDir -Url $script:PortalUrl
    if (-not $target) { return $null }

    Write-PortalLog ("已连接：{0}" -f $target.WsUrl)
    $js = Get-InjectedScript -FileName 'ProbeScript.js'
    return (Invoke-CdpEvaluate -WsUrl $target.WsUrl -Expression $js -TimeoutSec 40)
}
