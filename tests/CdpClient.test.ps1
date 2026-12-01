<#
=============================================================================
 CdpClient.test.ps1 —— Invoke-CdpEvaluate 的离线集成测试

 背景：真机验证需要 Edge 的调试端口，而本脚本运行的受限环境里浏览器
 进程会被回收（实证：端口在 3~12 秒内失联，msedge 进程随后消失）。
 为了仍然能验证"提交后页面跳转导致 WebSocket 断开"这条修复，这里用
 一个最小 WebSocket 服务端冒充 CDP，跑真实的握手与帧收发。

 覆盖：
   1. 正常应答                → 取回字符串结果
   2. 页面脚本抛异常          → 返回 JS-EXCEPTION: ...
   3. 服务端不回包直接断开    → 不加 -TolerateNavigation 时报 CDP-EXC
   4. 服务端不回包直接断开    → 加 -TolerateNavigation 时返回 CDP-NAVIGATED

 用法：powershell -NoProfile -ExecutionPolicy Bypass -File tests\CdpClient.test.ps1
=============================================================================
#>
param(
    [int]$Port = 19399,
    [string]$Mode = 'ok',
    [string]$ReadyFile = '',
    [switch]$Serve
)

# ============================== 服务端 ==============================
if ($Serve) {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    # 用就绪文件通知客户端，不能靠"试着连一下"探测：监听端只 accept 一次，
    # 探测连接会被当成真正的客户端吃掉。
    if ($ReadyFile) { [System.IO.File]::WriteAllText($ReadyFile, 'ready') }
    try {
        $client = $listener.AcceptTcpClient()
        $stream = $client.GetStream()

        # --- 读 HTTP 握手请求，取 Sec-WebSocket-Key ---
        $sb = New-Object System.Text.StringBuilder
        $one = New-Object byte[] 1
        while ($true) {
            if ($stream.Read($one, 0, 1) -le 0) { return }
            [void]$sb.Append([char]$one[0])
            $s = $sb.ToString()
            if ($s.Length -ge 4 -and $s.EndsWith("`r`n`r`n")) { break }
        }
        $request = $sb.ToString()
        $key = ''
        foreach ($line in $request -split "`r`n") {
            if ($line -match '^(?i)Sec-WebSocket-Key:\s*(.+)$') { $key = $matches[1].Trim() }
        }
        if (-not $key) { return }

        $sha1 = [System.Security.Cryptography.SHA1]::Create()
        $accept = [Convert]::ToBase64String($sha1.ComputeHash(
            [System.Text.Encoding]::ASCII.GetBytes($key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')))
        $response = "HTTP/1.1 101 Switching Protocols`r`nUpgrade: websocket`r`nConnection: Upgrade`r`n" +
                    "Sec-WebSocket-Accept: $accept`r`n`r`n"
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($response)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()

        # --- 读一帧（客户端发的帧必带掩码）---
        $hdr = New-Object byte[] 2
        $null = $stream.Read($hdr, 0, 2)
        $opcode = $hdr[0] -band 0x0F
        $len = $hdr[1] -band 0x7F
        if ($len -eq 126) {
            $ext = New-Object byte[] 2
            $null = $stream.Read($ext, 0, 2)
            $len = ([int]$ext[0] -shl 8) + [int]$ext[1]
        }
        elseif ($len -eq 127) {
            $ext = New-Object byte[] 8
            $null = $stream.Read($ext, 0, 8)
            $len = 0
            foreach ($b in $ext) { $len = ($len * 256) + $b }
        }
        $mask = New-Object byte[] 4
        $null = $stream.Read($mask, 0, 4)
        $payload = New-Object byte[] $len
        $read = 0
        while ($read -lt $len) {
            $n = $stream.Read($payload, $read, $len - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        for ($i = 0; $i -lt $len; $i++) { $payload[$i] = $payload[$i] -bxor $mask[$i % 4] }

        if ($opcode -eq 0x8) { $client.Close(); return }   # 客户端主动关闭

        # --- 按模式应答 ---
        if ($Mode -eq 'abort') {
            # 模拟页面跳转：不发任何帧，直接断 TCP（浏览器崩溃/导航时就是这样）
            $client.Client.LingerState = New-Object System.Net.Sockets.LingerOption($true, 0)
            $client.Close()
            return
        }

        if ($Mode -eq 'exception') {
            $json = '{"id":1,"result":{"exceptionDetails":{"text":"Uncaught","exception":{"description":"ReferenceError: login is not defined"}}}}'
        }
        else {
            $json = '{"id":1,"result":{"result":{"type":"string","value":"SERVER-OK"}}}'
        }
        $body = [System.Text.Encoding]::UTF8.GetBytes($json)
        $frame = New-Object System.Collections.Generic.List[byte]
        $frame.Add(0x81)
        if ($body.Length -lt 126) {
            $frame.Add([byte]$body.Length)
        }
        else {
            $frame.Add(126)
            $frame.Add([byte](($body.Length -shr 8) -band 0xFF))
            $frame.Add([byte]($body.Length -band 0xFF))
        }
        $frame.AddRange($body)
        $arr = $frame.ToArray()
        $stream.Write($arr, 0, $arr.Length)
        $stream.Flush()
        Start-Sleep -Milliseconds 200
        $client.Close()
    }
    finally {
        $listener.Stop()
    }
    return
}

# ============================== 客户端 ==============================
$root = Split-Path -Parent $PSScriptRoot
$script:PortalRoot = $root
. (Join-Path $root 'lib\Common.ps1')
. (Join-Path $root 'lib\PortalHttp.ps1')
. (Join-Path $root 'lib\PortalBrowser.ps1')

$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$failed = 0

function Start-FakeServer {
    param([string]$Mode, [int]$Port, [string]$ReadyFile)
    $p = Start-Process -FilePath $psExe -PassThru -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath,
        '-Serve', '-Mode', $Mode, '-Port', $Port, '-ReadyFile', $ReadyFile
    )
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 100
        if (Test-Path -LiteralPath $ReadyFile) { return $p }
        if ($p.HasExited) { break }
    }
    return $p
}

function Invoke-Case {
    param([string]$Name, [string]$Mode, [switch]$Tolerate, [scriptblock]$Assert)
    $port = 19400 + (Get-Random -Minimum 0 -Maximum 400)
    $ready = Join-Path $env:TEMP ("fake-cdp-{0}.ready" -f $port)
    if (Test-Path -LiteralPath $ready) { Remove-Item -LiteralPath $ready -Force }
    $proc = Start-FakeServer -Mode $Mode -Port $port -ReadyFile $ready
    try {
        $result = Invoke-CdpEvaluate -WsUrl ("ws://127.0.0.1:{0}/devtools/page/fake" -f $port) `
                                     -Expression "1+1" -TimeoutSec 10 -TolerateNavigation:$Tolerate
        & $Assert $result
    }
    finally {
        if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $ready) { Remove-Item -LiteralPath $ready -Force -ErrorAction SilentlyContinue }
    }
}

Write-Host '[1] 正常应答 → 取回字符串结果'
Invoke-Case -Name 'ok' -Mode 'ok' -Assert {
    param($r)
    if ($r -eq 'SERVER-OK') { Write-Host '  PASS  返回值 = SERVER-OK' }
    else { $script:failed++; Write-Host ("  FAIL  期望 SERVER-OK，实际：{0}" -f $r) }
}

Write-Host '[2] 页面脚本抛异常 → JS-EXCEPTION'
Invoke-Case -Name 'exception' -Mode 'exception' -Assert {
    param($r)
    if ($r -like 'JS-EXCEPTION: ReferenceError*') { Write-Host ("  PASS  {0}" -f $r) }
    else { $script:failed++; Write-Host ("  FAIL  期望 JS-EXCEPTION，实际：{0}" -f $r) }
}

Write-Host '[3] 服务端直接断开 + 不宽容 → CDP-EXC'
Invoke-Case -Name 'abort' -Mode 'abort' -Assert {
    param($r)
    if ($r -like 'CDP-EXC:*') { Write-Host '  PASS  识别为连接异常' }
    else { $script:failed++; Write-Host ("  FAIL  期望 CDP-EXC，实际：{0}" -f $r) }
}

Write-Host '[4] 服务端直接断开 + -TolerateNavigation → CDP-NAVIGATED（关键修复）'
Invoke-Case -Name 'abort-tolerant' -Mode 'abort' -Tolerate -Assert {
    param($r)
    if ($r -eq 'CDP-NAVIGATED') { Write-Host '  PASS  判为页面跳转，交给 chkstatus 轮询' }
    else { $script:failed++; Write-Host ("  FAIL  期望 CDP-NAVIGATED，实际：{0}" -f $r) }
}

Write-Host ''
if ($failed) { Write-Host ("FAILED: {0} case(s)" -f $failed); exit 1 }
Write-Host 'ALL CDP CLIENT CHECKS PASSED'
exit 0
