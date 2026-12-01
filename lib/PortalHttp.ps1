<#
=============================================================================
 PortalHttp.ps1 —— 门户 HTTP 接口通道（Dr.COM ePortal）
   状态查询 / 预热 / 直接登录 / 注销 / MD5 开关探测

 接口（桂林电子科技大学 10.0.1.5）：
   GET /drcom/chkstatus   在线状态
   GET /drcom/login       提交认证（明文密码，en_md5 = 0）
   GET /drcom/logout      注销

 已知限制：离线瞬间该接口经常连续返回 203 Bad request(2)，
 因此它在 AutoLogin.ps1 里只作为浏览器自动化失败后的备用通道。
=============================================================================
#>

function Get-PortalReferer { return ('http://{0}/' -f $script:PortalHost) }

# 在线状态：Online 为 $true / $false；接口无响应时为 $null（区别于“明确离线”）
function Get-PortalStatus {
    $url  = 'http://{0}/drcom/chkstatus?callback=cb' -f $script:PortalHost
    $text = Invoke-PortalGet -Url $url -TimeoutSec 8 -Referer (Get-PortalReferer)

    $st = [pscustomobject]@{
        Online = $null
        Known  = $false
        Uid    = ''
        Raw    = $text
    }
    if (-not $text) { return $st }

    if ($text -match '"result"\s*:\s*(\d+)') {
        $st.Online = ([int]$matches[1] -eq 1)
        $st.Known  = $true
    }
    if ($text -match '"uid"\s*:\s*"([^"]*)"') { $st.Uid = $matches[1] }
    return $st
}

# 预热：像浏览器一样先请求一次门户根路径，让 AC 登记本机，返回门户页标记号
function Invoke-PortalPrime {
    $text = Invoke-PortalGet -Url ('http://{0}/' -f $script:PortalHost) -TimeoutSec 10 -Referer (Get-PortalReferer)
    if ($text -and $text -match 'Dr\.COMWebLoginID_(\d+)') { return $matches[1] }
    return ''
}

# 门户是否要求 MD5 口令（en_md5）。取不到时按 0（明文）处理。
function Get-PortalMd5Flag {
    $url  = 'http://{0}:801/eportal/portal/page/loadConfig?program_index=2' -f $script:PortalHost
    $text = Invoke-PortalGet -Url $url -TimeoutSec 6 -Referer (Get-PortalReferer)
    if ($text -and $text -match '"en_md5"\s*:\s*"?(\d)"?') { return [int]$matches[1] }
    return 0
}

# 直接调用登录接口。-User 是最终提交的账号原文（是否带 @cmcc 由调用方决定）
function Invoke-PortalLogin {
    param(
        [string]$User,
        [string]$Password,
        [bool]$UseMd5 = $false,
        [string]$Ip6 = ''
    )

    $ip   = Get-LocalIPv4
    $pass = $Password
    $r2   = ''

    if ($UseMd5) {
        # 门户 en_md5=1 时的构造：md5('1' + pass + '12345678') + '12345678' + '1'
        $md5  = [System.Security.Cryptography.MD5]::Create()
        try {
            $hash = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes('1' + $Password + '12345678'))
        }
        finally { $md5.Dispose() }
        $pass = (($hash | ForEach-Object { $_.ToString('x2') }) -join '') + '12345678' + '1'
        $r2   = '1'
    }

    $query = @(
        'callback=cb',
        'DDDDD=' + [uri]::EscapeDataString($User),
        'upass=' + [uri]::EscapeDataString($pass),
        '0MKKey=123456',
        'R1=0',
        'R2=' + $r2,
        'R3=0',
        'R6=0',
        'para=00',
        'v4ip=' + $ip,
        'v6ip=' + [uri]::EscapeDataString($Ip6),
        'terminal_type=1',
        'lang=zh-cn'
    ) -join '&'

    # 不要附加 jsVersion 参数：加了会走另一条内核分支并稳定返回 203
    $text = Invoke-PortalGet -Url ('http://{0}/drcom/login?{1}' -f $script:PortalHost, $query) -TimeoutSec 20 -Referer (Get-PortalReferer)

    $res = [pscustomobject]@{ Ok = $false; Result = $null; Message = ''; Raw = $text }
    if (-not $text) { $res.Message = '登录接口无响应'; return $res }

    if ($text -match '"result"\s*:\s*("?[^",}]*"?)') { $res.Result = $matches[1].Trim('"') }
    if     ($text -match '"msga"\s*:\s*"([^"]*)"') { $res.Message = $matches[1] }
    elseif ($text -match '"msg"\s*:\s*"([^"]*)"')  { $res.Message = $matches[1] }
    elseif ($text -match '<body>\s*([^<]*)')       { $res.Message = $matches[1].Trim() }
    else   { $res.Message = $text.Trim() }

    if ($res.Result -eq '1' -or $res.Result -eq 'ok') { $res.Ok = $true }
    elseif ($res.Message -match '(?i)clientip\s+online') {
        $res.Ok = $true
        $res.Message = 'clientip online（本机已在线）'
    }
    return $res
}

function Invoke-PortalLogout {
    $url = 'http://{0}/drcom/logout?callback=cb' -f $script:PortalHost
    return Invoke-PortalGet -Url $url -TimeoutSec 15 -Referer (Get-PortalReferer)
}
