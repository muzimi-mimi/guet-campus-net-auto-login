<#
=============================================================================
 校园网登录配置表单（WinForms）

 用途：让使用者自己填写 学号 / 密码 / 供应商，替代改脚本或手改 JSON。
   · 三个字段都可编辑，没有硬编码的账号或自动生成的凭据
   · 密码框遮蔽显示；已保存过密码时留空表示"不修改"
   · 必填与格式校验与命令行共用 lib/Config.ps1 的同一套规则
   · 保存写入 config.json 后，直接交给 AutoLogin.ps1（现有登录流程）

 入口：run.cmd config    或    powershell -File Config-Form.ps1
 测试：powershell -File Config-Form.ps1 -SmokeTest   （只建界面、不显示）
=============================================================================
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$SmokeTest
)

$ErrorActionPreference = 'Stop'
$script:PortalRoot = $PSScriptRoot
. (Join-Path $script:PortalRoot 'lib\Config.ps1')

$configFile   = if ($ConfigPath) { $ConfigPath } else { Join-Path $script:PortalRoot 'config.json' }

# 首次打开：按模板生成 config.json，让仓库自带的默认学号/密码/供应商直接出现在表单里
if (-not $ConfigPath) {
    [void](Initialize-PortalConfigFile -Path $configFile -ExamplePath (Join-Path $script:PortalRoot 'config.example.json'))
}

$existing     = Read-PortalConfigFile -Path $configFile
$hasPassword  = [bool]($existing -and $existing.PSObject.Properties['password'] -and $existing.password)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$portalUrl = 'http://10.0.1.5/'
if ($existing) {
    $h = [string](Get-ConfigValue $existing 'portalHost' '10.0.1.5')
    if ($h) { $portalUrl = 'http://' + $h + '/' }
}

# 门户用「供应商 -> 账号后缀」选择通道，这里给出实时预览，避免用户误以为要自己加 @cmcc
function Get-SubmitPreview {
    param([string]$Account, [string]$Carrier)
    $suffix = Get-CarrierSuffix $Carrier
    if ($null -eq $suffix) { return '供应商无效' }
    $acc = ($Account + '').Trim()
    if (-not $acc) { return '将提交账号：（待填写学号）' }
    return ('将提交账号：{0}' -f ($acc + $suffix))
}

# 校验：返回错误数组，空数组表示通过（规则全部来自 lib/Config.ps1）
function Get-FormErrors {
    param([string]$Account, [string]$Password, [string]$Carrier, [bool]$PasswordOptional)

    $errs = @()
    $m = Test-AccountValue $Account
    if ($m) { $errs += $m }

    if (-not ($PasswordOptional -and [string]::IsNullOrEmpty($Password))) {
        $m = Test-PasswordValue $Password
        if ($m) { $errs += $m }
    }
    $m = Test-CarrierValue $Carrier
    if ($m) { $errs += $m }
    return $errs
}

function Invoke-SaveConfig {
    param([string]$Account, [string]$Password, [string]$Carrier)

    $values = @{
        account = $Account.Trim()
        carrier = $Carrier
    }
    if (-not [string]::IsNullOrEmpty($Password)) { $values['password'] = $Password }
    Write-PortalConfigFile -Path $configFile -Values $values | Out-Null
}

# ---------------------------------------------------------------------------
# 界面：沿用门户登录页的"单卡片 + 一个主操作"风格
# ---------------------------------------------------------------------------
function New-ConfigForm {
    param([string]$Account, [string]$Password, [string]$Carrier, [bool]$PasswordOptional)

    $fontUI   = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $fontBig  = New-Object System.Drawing.Font('Microsoft YaHei UI', 13, [System.Drawing.FontStyle]::Bold)
    $fontHint = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)

    $form = New-Object System.Windows.Forms.Form
    $form.Text            = '校园网登录配置'
    $form.ClientSize      = New-Object System.Drawing.Size(420, 396)
    $form.StartPosition   = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox     = $false
    $form.MinimizeBox     = $false
    $form.BackColor       = [System.Drawing.Color]::White
    $form.Font            = $fontUI

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text     = '校园网登录配置'
    $lblTitle.Font     = $fontBig
    $lblTitle.Location = New-Object System.Drawing.Point(28, 20)
    $lblTitle.Size     = New-Object System.Drawing.Size(360, 28)
    $form.Controls.Add($lblTitle)

    $lblSub = New-Object System.Windows.Forms.Label
    $lblSub.Text      = ('门户 {0}    凭据只保存在本机 config.json' -f $portalUrl)
    $lblSub.Font      = $fontHint
    $lblSub.ForeColor = [System.Drawing.Color]::FromArgb(0x5F, 0x63, 0x68)
    $lblSub.Location  = New-Object System.Drawing.Point(28, 50)
    $lblSub.Size      = New-Object System.Drawing.Size(370, 20)
    $form.Controls.Add($lblSub)

    # --- 学号 ---
    $lblAcc = New-Object System.Windows.Forms.Label
    $lblAcc.Text     = '学号'
    $lblAcc.Location = New-Object System.Drawing.Point(28, 82)
    $lblAcc.Size     = New-Object System.Drawing.Size(360, 20)
    $form.Controls.Add($lblAcc)

    $txtAcc = New-Object System.Windows.Forms.TextBox
    $txtAcc.Location = New-Object System.Drawing.Point(28, 104)
    $txtAcc.Size     = New-Object System.Drawing.Size(360, 26)
    $txtAcc.Text     = $Account
    $txtAcc.MaxLength = 32
    $form.Controls.Add($txtAcc)

    # --- 密码 ---
    $lblPwd = New-Object System.Windows.Forms.Label
    $lblPwd.Text     = if ($PasswordOptional) { '密码（已保存，留空表示不修改）' } else { '密码' }
    $lblPwd.Location = New-Object System.Drawing.Point(28, 140)
    $lblPwd.Size     = New-Object System.Drawing.Size(360, 20)
    $form.Controls.Add($lblPwd)

    $txtPwd = New-Object System.Windows.Forms.TextBox
    $txtPwd.Location            = New-Object System.Drawing.Point(28, 162)
    $txtPwd.Size                = New-Object System.Drawing.Size(360, 26)
    $txtPwd.Text                = $Password          # 预填当前配置，仍是遮蔽显示，可直接覆盖
    $txtPwd.UseSystemPasswordChar = $true      # 遮蔽显示
    $txtPwd.MaxLength           = 64
    $form.Controls.Add($txtPwd)

    # --- 供应商 ---
    $lblCarrier = New-Object System.Windows.Forms.Label
    $lblCarrier.Text     = '供应商'
    $lblCarrier.Location = New-Object System.Drawing.Point(28, 198)
    $lblCarrier.Size     = New-Object System.Drawing.Size(360, 20)
    $form.Controls.Add($lblCarrier)

    $cmbCarrier = New-Object System.Windows.Forms.ComboBox
    $cmbCarrier.Location      = New-Object System.Drawing.Point(28, 220)
    $cmbCarrier.Size          = New-Object System.Drawing.Size(200, 26)
    $cmbCarrier.DropDownStyle = 'DropDownList'
    [void]$cmbCarrier.Items.AddRange((Get-CarrierNames))
    if ($Carrier -and $cmbCarrier.Items.Contains($Carrier)) { $cmbCarrier.SelectedItem = $Carrier }
    elseif ($cmbCarrier.Items.Count -gt 0) { $cmbCarrier.SelectedIndex = 0 }
    $form.Controls.Add($cmbCarrier)

    $lblSuffix = New-Object System.Windows.Forms.Label
    $lblSuffix.Text      = ('后缀 {0}' -f $(if ((Get-CarrierSuffix $cmbCarrier.SelectedItem) -ne '') { Get-CarrierSuffix $cmbCarrier.SelectedItem } else { '（无）' }))
    $lblSuffix.Font      = $fontHint
    $lblSuffix.ForeColor = [System.Drawing.Color]::FromArgb(0x5F, 0x63, 0x68)
    $lblSuffix.Location  = New-Object System.Drawing.Point(238, 224)
    $lblSuffix.Size      = New-Object System.Drawing.Size(150, 20)
    $form.Controls.Add($lblSuffix)

    # --- 实时预览 ---
    $lblPreview = New-Object System.Windows.Forms.Label
    $lblPreview.Text      = Get-SubmitPreview -Account $Account -Carrier ([string]$cmbCarrier.SelectedItem)
    $lblPreview.Font      = $fontHint
    $lblPreview.ForeColor = [System.Drawing.Color]::FromArgb(0x1F, 0x6F, 0xEB)
    $lblPreview.Location  = New-Object System.Drawing.Point(28, 256)
    $lblPreview.Size      = New-Object System.Drawing.Size(360, 20)
    $form.Controls.Add($lblPreview)

    # --- 错误提示 ---
    $lblError = New-Object System.Windows.Forms.Label
    $lblError.Text      = ''
    $lblError.Font      = $fontHint
    $lblError.ForeColor = [System.Drawing.Color]::FromArgb(0xC5, 0x22, 0x1F)
    $lblError.Location  = New-Object System.Drawing.Point(28, 280)
    $lblError.Size      = New-Object System.Drawing.Size(360, 40)
    $form.Controls.Add($lblError)

    # --- 按钮 ---
    $btnSaveLogin = New-Object System.Windows.Forms.Button
    $btnSaveLogin.Text      = '保存并登录'
    $btnSaveLogin.Location  = New-Object System.Drawing.Point(28, 330)
    $btnSaveLogin.Size      = New-Object System.Drawing.Size(120, 36)
    $btnSaveLogin.BackColor = [System.Drawing.Color]::FromArgb(0x1F, 0x6F, 0xEB)
    $btnSaveLogin.ForeColor = [System.Drawing.Color]::White
    $btnSaveLogin.FlatStyle = 'Flat'
    $btnSaveLogin.FlatAppearance.BorderSize = 0
    $form.Controls.Add($btnSaveLogin)

    $btnSaveOnly = New-Object System.Windows.Forms.Button
    $btnSaveOnly.Text     = '仅保存'
    $btnSaveOnly.Location = New-Object System.Drawing.Point(158, 330)
    $btnSaveOnly.Size     = New-Object System.Drawing.Size(100, 36)
    $form.Controls.Add($btnSaveOnly)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text         = '取消'
    $btnCancel.Location     = New-Object System.Drawing.Point(268, 330)
    $btnCancel.Size         = New-Object System.Drawing.Size(90, 36)
    $btnCancel.DialogResult = 'Cancel'
    $form.Controls.Add($btnCancel)

    $form.AcceptButton = $btnSaveLogin
    $form.CancelButton = $btnCancel

    # --- 交互 ---
    $refreshPreview = {
        $lblPreview.Text = Get-SubmitPreview -Account $txtAcc.Text -Carrier ([string]$cmbCarrier.SelectedItem)
        $sfx = Get-CarrierSuffix ([string]$cmbCarrier.SelectedItem)
        $lblSuffix.Text = '后缀 ' + $(if ($sfx) { $sfx } else { '（无）' })
    }
    $txtAcc.Add_TextChanged($refreshPreview)
    $cmbCarrier.Add_SelectedIndexChanged($refreshPreview)

    $submit = {
        param([bool]$AndLogin)

        $lblError.Text = ''
        $errs = @(Get-FormErrors -Account $txtAcc.Text -Password $txtPwd.Text `
                                 -Carrier ([string]$cmbCarrier.SelectedItem) -PasswordOptional $PasswordOptional)
        if ($errs.Count -gt 0) {
            $lblError.Text = ($errs -join "`r`n")
            if ($errs[0] -like '学号*') { [void]$txtAcc.Focus() }
            elseif ($errs[0] -like '密码*') { [void]$txtPwd.Focus() }
            else { [void]$cmbCarrier.Focus() }
            return
        }

        try {
            Invoke-SaveConfig -Account $txtAcc.Text -Password $txtPwd.Text -Carrier ([string]$cmbCarrier.SelectedItem)
        }
        catch {
            $lblError.Text = '保存失败：' + $_.Exception.Message
            return
        }

        if ($AndLogin) {
            $ps1 = Join-Path $script:PortalRoot 'AutoLogin.ps1'
            try {
                # 交给现有登录流程：新开一个控制台窗口，保持可见输出
                Start-Process -FilePath 'powershell.exe' -WorkingDirectory $script:PortalRoot -ArgumentList @(
                    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ps1
                ) | Out-Null
            }
            catch {
                [void][System.Windows.Forms.MessageBox]::Show(
                    ("已保存，但启动登录失败：`r`n{0}`r`n`r`n可手动运行 run.cmd" -f $_.Exception.Message),
                    '校园网登录配置', 'OK', 'Warning')
            }
        }
        else {
            [void][System.Windows.Forms.MessageBox]::Show(
                ("已保存到：`r`n{0}`r`n`r`n可随时运行 run.cmd 登录。" -f $configFile),
                '校园网登录配置', 'OK', 'Information')
        }

        $form.DialogResult = 'OK'
        $form.Close()
    }

    $btnSaveLogin.Add_Click({ & $submit $true })
    $btnSaveOnly.Add_Click({ & $submit $false })

    return $form
}

# ---------------------------------------------------------------------------
$initialAccount  = if ($existing) { [string](Get-ConfigValue $existing 'account' '') } else { '' }
$initialPassword = if ($existing) { [string](Get-ConfigValue $existing 'password' '') } else { '' }
$initialCarrier  = if ($existing) { [string](Get-ConfigValue $existing 'carrier' '中国移动') } else { '中国移动' }

$form = New-ConfigForm -Account $initialAccount -Password $initialPassword -Carrier $initialCarrier -PasswordOptional $hasPassword

if ($SmokeTest) {
    # 无桌面环境下的构建自检：控件齐不齐、校验规则是否可用
    $names = @($form.Controls | ForEach-Object { $_.GetType().Name })
    Write-Host ("controls={0}  (TextBox={1}, ComboBox={2}, Button={3})" -f `
        $form.Controls.Count,
        @($names | Where-Object { $_ -eq 'TextBox' }).Count,
        @($names | Where-Object { $_ -eq 'ComboBox' }).Count,
        @($names | Where-Object { $_ -eq 'Button' }).Count)
    Write-Host ("password masked = {0}" -f (@($form.Controls | Where-Object { $_ -is [System.Windows.Forms.TextBox] -and $_.UseSystemPasswordChar }).Count -eq 1))
    Write-Host ("carriers = {0}" -f ((Get-CarrierNames) -join '/'))
    Write-Host ("prefilled account = {0}, password chars = {1}" -f $initialAccount, $initialPassword.Length)
    Write-Host ("valid set  -> errors: [{0}]" -f ((Get-FormErrors -Account '388114514' -Password '0721' -Carrier '中国移动' -PasswordOptional $false) -join '; '))
    Write-Host ("bad account-> errors: [{0}]" -f ((Get-FormErrors -Account '38@cmcc' -Password '0721' -Carrier '中国移动' -PasswordOptional $false) -join '; '))
    Write-Host ("bad pass   -> errors: [{0}]" -f ((Get-FormErrors -Account '388114514' -Password '123' -Carrier '中国移动' -PasswordOptional $false) -join '; '))
    Write-Host ("no carrier -> errors: [{0}]" -f ((Get-FormErrors -Account '388114514' -Password '0721' -Carrier '不存在' -PasswordOptional $false) -join '; '))
    Write-Host ("pwd optional + empty -> errors: [{0}]" -f ((Get-FormErrors -Account '388114514' -Password '' -Carrier '中国移动' -PasswordOptional $true) -join '; '))
    $form.Dispose()
    exit 0
}

[void]$form.ShowDialog()
$form.Dispose()
exit 0
