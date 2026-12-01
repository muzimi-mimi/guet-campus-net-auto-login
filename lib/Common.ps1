<#
=============================================================================
 Common.ps1 —— 公共层
   配置加载与校验 / 日志（含轮转）/ HTTP GET / 本机网络探测

 本文件只被 AutoLogin.ps1 以 . (dot-source) 方式加载，不单独运行。
 入口脚本需先设置 $script:PortalRoot，否则回退到本文件所在目录的上级。
=============================================================================
#>

if (-not $script:PortalRoot) { $script:PortalRoot = Split-Path -Parent $PSScriptRoot }

# ---------------------------------------------------------------------------
# 运行期共享状态（由 AutoLogin.ps1 在加载配置后赋值）
# ---------------------------------------------------------------------------
$script:LogFile      = Join-Path $script:PortalRoot 'AutoLogin.log'
$script:LogMaxKB     = 1024
$script:PortalHost   = '10.0.1.5'
$script:PortalUrl    = 'http://10.0.1.5/'
$script:CdpPort      = 19222
$script:ProfileDir   = Join-Path $env:LOCALAPPDATA 'PortalAutoLogin\edge-profile'
$script:UserAgent    = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/154.0.0.0 Safari/537.36'

# ---------------------------------------------------------------------------
# 日志：控制台 + 文件；文件超过上限时轮转为 <name>.1（保留上一份现场）
# ---------------------------------------------------------------------------
function Write-PortalLog {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'DEBUG')][string]$Level = 'INFO'
    )

    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    switch ($Level) {
        'ERROR' { Write-Host $line -ForegroundColor Red }
        'WARN'  { Write-Host $line -ForegroundColor Yellow }
        default { Write-Host $line }
    }

    if (-not $script:LogFile) { return }
    try {
        $dir = Split-Path -Parent $script:LogFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        if ((Test-Path -LiteralPath $script:LogFile) -and
            (Get-Item -LiteralPath $script:LogFile).Length -gt ($script:LogMaxKB * 1KB)) {
            Move-Item -LiteralPath $script:LogFile -Destination ($script:LogFile + '.1') -Force -ErrorAction SilentlyContinue
        }
        Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        # 日志写不进去（磁盘满/权限）不应影响登录主流程，控制台输出已给出
    }
}

# ---------------------------------------------------------------------------
# HTTP：统一用 HttpWebRequest，显式绕过系统代理（本机装了 Clash 时很关键）
#   返回响应正文；门户在“失败”时也常把 JSON 放在 4xx/5xx 正文里，必须读出来。
# ---------------------------------------------------------------------------
function Invoke-PortalGet {
    param(
        [string]$Url,
        [int]$TimeoutSec = 8,
        [string]$Referer = ''
    )

    $req = $null
    $resp = $null
    $reader = $null
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Method           = 'GET'
        $req.Timeout          = $TimeoutSec * 1000
        $req.ReadWriteTimeout = $TimeoutSec * 1000
        $req.UserAgent        = $script:UserAgent
        $req.KeepAlive        = $false
        $req.Proxy            = $null
        if ($Referer) { $req.Referer = $Referer }

        $resp = $req.GetResponse()
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        return $reader.ReadToEnd()
    }
    catch {
        try {
            $errResp = $_.Exception.Response
            if ($errResp) {
                $reader = New-Object System.IO.StreamReader($errResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
                $text = $reader.ReadToEnd()
                if ($text) { return $text }
            }
        }
        catch { }
        return $null
    }
    finally {
        if ($reader) { try { $reader.Dispose() } catch { } }
        if ($resp)   { try { $resp.Dispose() }   catch { } }
        if ($req)    { try { $req.Abort() }      catch { } }
    }
}

# ---------------------------------------------------------------------------
# 本机网络信息
# ---------------------------------------------------------------------------
function Test-PortalTcp {
    param([string]$HostName, [int]$Port = 80, [int]$TimeoutMs = 2000)

    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    }
    catch { return $false }
    finally { if ($client) { try { $client.Close() } catch { } } }
}

function Get-LocalIPv4 {
    $udp = $null
    try {
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Connect($script:PortalHost, 80)          # UDP 不握手，只借路由表选出出口地址
        $ip = $udp.Client.LocalEndPoint.Address.ToString()
        if ($ip -and $ip -notmatch '^(127\.|0\.0\.0\.0$|169\.254\.)') { return $ip }
    }
    catch { }
    finally { if ($udp) { try { $udp.Close() } catch { } } }
    return ''
}

# 门户的 ee() 在 enablev6 且缺 v6ip 时会静默 return false（点了登录毫无反应），
# 所以必须挑一个可用的全局 IPv6 一并提交。
function Get-LocalIPv6List {
    $out = @()
    $usable = { $_.IPAddress -notmatch '^(fe80|::1|fd[0-9a-f]{2}|fc[0-9a-f]{2}|2001:0:)' -and $_.AddressState -eq 'Preferred' }
    try {
        $v4  = Get-LocalIPv4
        $idx = $null
        if ($v4) {
            $idx = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                   Where-Object { $_.IPAddress -eq $v4 } |
                   Select-Object -First 1 -ExpandProperty InterfaceIndex
        }
        $all = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object $usable)
        if ($idx) {
            $onIf = @($all | Where-Object { $_.InterfaceIndex -eq $idx })
            if ($onIf.Count -gt 0) {
                # 优先稳定地址（非临时/随机），再补上其余的
                $out += @($onIf | Where-Object { $_.SuffixOrigin -ne 'Random' } | Select-Object -ExpandProperty IPAddress)
                $out += @($onIf | Select-Object -ExpandProperty IPAddress)
            }
        }
        $out += @($all | Select-Object -ExpandProperty IPAddress)
    }
    catch { }
    return @($out | Select-Object -Unique)
}

# 在候选 IPv6 里按下标轮换，避免总是提交同一个可能不被 AC 接受的地址
function Select-IPv6Candidate {
    param([string[]]$Candidates, [int]$Round)
    if (-not $Candidates -or $Candidates.Count -eq 0) { return '' }
    return [string]$Candidates[($Round - 1) % $Candidates.Count]
}
