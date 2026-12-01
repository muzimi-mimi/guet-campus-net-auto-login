<#
=============================================================================
 Config.ps1 —— 配置层（唯一事实来源）
   通道/后缀映射、字段校验、config.json 读写

 CLI（AutoLogin.ps1）与表单（Config-Form.ps1）都从这里取规则，
 避免"表单能存、脚本读不了"或两处校验不一致。
=============================================================================
#>

# 通道 -> 账号后缀（来自门户下发的 carrier 配置，enable_r3 = 0）
$script:CarrierSuffixMap = [ordered]@{
    '校园网'   = ''
    '中国移动' = '@cmcc'
    '中国联通' = '@unicom'
    '中国电信' = '@telecom'
}

function Get-CarrierSuffix {
    param([string]$Carrier)
    if ($script:CarrierSuffixMap.Contains($Carrier)) { return [string]$script:CarrierSuffixMap[$Carrier] }
    return $null
}

function Get-CarrierNames { return @($script:CarrierSuffixMap.Keys) }

# ---------------------------------------------------------------------------
# 字段级校验：返回空字符串表示通过，否则返回中文错误原因
# 表单与 CLI 共用，规则只在这里写一次
# ---------------------------------------------------------------------------
function Test-AccountValue {
    param([string]$Account)
    $a = ($Account + '').Trim()
    if (-not $a) { return '学号不能为空' }
    if ($a -match '@') { return '学号不要带运营商后缀（如 @cmcc），后缀由"供应商"决定' }
    if ($a -notmatch '^[A-Za-z0-9_\.\-]{4,32}$') { return '学号只能是 4~32 位字母、数字、下划线、点或短横线' }
    return ''
}

function Test-PasswordValue {
    param([string]$Password)
    if (-not $Password) { return '密码不能为空' }
    if ($Password.Length -lt 4) { return '密码至少 4 位' }
    if ($Password.Length -gt 64) { return '密码最多 64 位' }
    return ''
}

function Test-CarrierValue {
    param([string]$Carrier)
    if ($null -eq (Get-CarrierSuffix $Carrier)) {
        return ("供应商无效，可选：{0}" -f ((Get-CarrierNames) -join ' / '))
    }
    return ''
}

function Test-SuffixModeValue {
    param([string]$SuffixMode)
    if (@('none', 'portal', 'auto') -notcontains $SuffixMode) { return "suffixMode 无效，可选：none / portal / auto" }
    return ''
}

# ---------------------------------------------------------------------------
# 读写 config.json
# ---------------------------------------------------------------------------
function Read-PortalConfigFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        return ((Get-Content -LiteralPath $Path -Raw -Encoding UTF8) | ConvertFrom-Json)
    }
    catch { return $null }
}

# 只更新传入的键，保留文件里其它字段（如 _readme、maxTry 等手工调整项）
function Write-PortalConfigFile {
    param([string]$Path, [hashtable]$Values)

    $obj = Read-PortalConfigFile -Path $Path
    if ($null -eq $obj) { $obj = [pscustomobject]@{} }

    foreach ($key in $Values.Keys) {
        $value = $Values[$key]
        if ($obj.PSObject.Properties[$key]) { $obj.$key = $value }
        else { $obj | Add-Member -NotePropertyName $key -NotePropertyValue $value -Force }
    }

    $json = $obj | ConvertTo-Json -Depth 6
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

    # JSON 用 UTF-8 无 BOM：带 BOM 时部分解析器会报错
    [System.IO.File]::WriteAllText($Path, $json + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    return $Path
}

# 首次运行：没有 config.json 时按 config.example.json 生成一份，
# 让仓库里带的默认参数直接可用，而不是一启动就报"找不到配置文件"。
function Initialize-PortalConfigFile {
    param([string]$Path, [string]$ExamplePath)

    if (Test-Path -LiteralPath $Path) { return $false }
    if (-not (Test-Path -LiteralPath $ExamplePath)) { return $false }
    Copy-Item -LiteralPath $ExamplePath -Destination $Path -Force
    return $true
}

function Get-ConfigValue {
    param($Object, [string]$Name, $Default)

    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    if ($prop.Value -is [string] -and [string]::IsNullOrWhiteSpace($prop.Value)) { return $Default }
    return $prop.Value
}

function ConvertTo-ConfigBool {
    param($Value, [bool]$Default)
    if ($null -eq $Value) { return $Default }
    if ($Value -is [bool]) { return $Value }
    $s = ([string]$Value).Trim().ToLowerInvariant()
    if ($s -eq 'true' -or $s -eq '1' -or $s -eq 'yes') { return $true }
    if ($s -eq 'false' -or $s -eq '0' -or $s -eq 'no') { return $false }
    return $Default
}

# 数值字段：写错时给出"哪个字段、什么值"的中文提示，而不是 .NET 的 Cast 异常
function ConvertTo-ConfigInt {
    param($Value, [string]$Name, [int]$Default)

    if ($null -eq $Value) { return $Default }
    $text = ([string]$Value).Trim()
    if (-not $text) { return $Default }
    $n = 0
    if (-not [int]::TryParse($text, [ref]$n)) {
        throw ("配置项 {0} 不是整数：'{1}'" -f $Name, $text)
    }
    return $n
}

# 读取 + 校验，返回强类型配置对象；不合法直接 throw（CLI 会转为退出码 2）
function Get-PortalConfig {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw ("找不到配置文件：{0}`n请运行 run.cmd config 填写学号/密码/供应商，或复制 config.example.json 为 config.json 后编辑。" -f $Path)
    }

    try {
        $json = (Get-Content -LiteralPath $Path -Raw -Encoding UTF8) | ConvertFrom-Json
    }
    catch {
        throw ("配置文件不是合法 JSON：{0}`n{1}" -f $Path, $_.Exception.Message)
    }

    $hostName = ([string](Get-ConfigValue $json 'portalHost' '10.0.1.5')).Trim()
    $cfg = [pscustomobject]@{
        PortalHost    = $hostName
        PortalUrl     = [string](Get-ConfigValue $json 'portalUrl' '')
        Account       = ([string](Get-ConfigValue $json 'account' '')).Trim()
        Password      = [string](Get-ConfigValue $json 'password' '')
        Carrier       = ([string](Get-ConfigValue $json 'carrier' '中国移动')).Trim()
        SuffixMode    = ([string](Get-ConfigValue $json 'suffixMode' 'auto')).Trim().ToLowerInvariant()
        MaxTry        = ConvertTo-ConfigInt (Get-ConfigValue $json 'maxTry' $null) 'maxTry' 12
        RetryDelaySec = ConvertTo-ConfigInt (Get-ConfigValue $json 'retryDelaySec' $null) 'retryDelaySec' 10
        CdpPort       = ConvertTo-ConfigInt (Get-ConfigValue $json 'cdpPort' $null) 'cdpPort' 19222
        OpenBrowser   = ConvertTo-ConfigBool (Get-ConfigValue $json 'openBrowser' $null) $true
        HttpFallback  = ConvertTo-ConfigBool (Get-ConfigValue $json 'httpFallback' $null) $true
        LogMaxKB      = ConvertTo-ConfigInt (Get-ConfigValue $json 'logMaxKB' $null) 'logMaxKB' 1024
    }
    if (-not $cfg.PortalUrl) { $cfg.PortalUrl = 'http://' + $cfg.PortalHost + '/' }

    $errors = @()
    if ($cfg.PortalHost -notmatch '^[A-Za-z0-9\.\-]+$') { $errors += "portalHost 非法：'$($cfg.PortalHost)'" }
    foreach ($msg in @((Test-AccountValue $cfg.Account), (Test-PasswordValue $cfg.Password),
                       (Test-CarrierValue $cfg.Carrier), (Test-SuffixModeValue $cfg.SuffixMode))) {
        if ($msg) { $errors += $msg }
    }
    if ($cfg.MaxTry -lt 1 -or $cfg.MaxTry -gt 100) { $errors += "maxTry 需在 1..100（当前 $($cfg.MaxTry)）" }
    if ($cfg.RetryDelaySec -lt 1 -or $cfg.RetryDelaySec -gt 600) { $errors += "retryDelaySec 需在 1..600（当前 $($cfg.RetryDelaySec)）" }
    if ($cfg.CdpPort -lt 1024 -or $cfg.CdpPort -gt 65535) { $errors += "cdpPort 需在 1024..65535（当前 $($cfg.CdpPort)）" }
    if ($cfg.LogMaxKB -lt 64) { $errors += "logMaxKB 需 >= 64（当前 $($cfg.LogMaxKB)）" }

    if ($errors.Count -gt 0) {
        throw ("配置校验失败：{0}  {1}" -f $Path, ($errors -join '；'))
    }
    return $cfg
}
