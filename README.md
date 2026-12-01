# 校园网门户自动登录（Dr.COM / 哆点）

开机登录 Windows 后自动完成 `http://10.0.1.5/` 的宽带认证，浏览器停在门户页。

- 门户：桂林电子科技大学 Dr.COM ePortal，`page_name = youxianbendi_17`
- 通道：**中国移动**（账号后缀 `@cmcc`）
- 平台：Windows 10/11 + Windows PowerShell 5.1 + Edge 或 Chrome，**无第三方模块**

---

## 一、目录结构

```
PortalAutoLogin/
├─ AutoLogin.ps1          唯一入口：参数解析、配置加载、重试主流程、退出码
├─ Config-Form.ps1        配置表单（学号 / 密码 / 供应商），保存后可直接触发登录
├─ run.cmd                唯一命令行入口：login / config / status / logout / browser / test
├─ AutoLogin.vbs          开机静默启动器（启动项调用它，不闪黑框）
├─ config.example.json    配置模板（入库）
├─ config.json            实际配置，含明文密码（**已被 .gitignore 排除**）
├─ lib/
│  ├─ Config.ps1          通道/后缀映射、字段校验、config.json 读写（唯一事实来源）
│  ├─ Common.ps1          日志（含轮转）、HTTP GET、本机 IP 探测
│  ├─ PortalHttp.ps1      门户 HTTP 接口：chkstatus / login / logout / md5 开关
│  └─ PortalBrowser.ps1   CDP 浏览器自动化：启动/复用浏览器、执行注入脚本
├─ assets/
│  ├─ LoginScript.js      注入门户页面执行的填表脚本（提交即返回，不等跳转）
│  └─ ProbeScript.js      只读探测页面结构（run.cmd browser 用）
├─ tests/
│  ├─ LoginScript.test.js LoginScript.js 的离线单测（Node，无网络、无浏览器）
│  └─ CdpClient.test.ps1  CDP 客户端握手/帧/跳转容忍的离线测试
└─ AutoLogin.log          运行日志，超过 logMaxKB 自动轮转为 AutoLogin.log.1
```

设计原则：**一个入口、一份配置、一处实现**。
- 入口只有两个：`run.cmd`（人用）和 `AutoLogin.vbs`（开机用），都指向 `AutoLogin.ps1`
- 学号/密码/供应商只从 `config.json` 读，不再写死在脚本里；填表入口是 `run.cmd config`
- 字段校验只在 `lib/Config.ps1` 定义一次，表单与命令行共用同一套规则
- 运营商后缀映射只在 `lib/Config.ps1` 定义一次（`$script:CarrierSuffixMap`）
- 页面注入逻辑只在 `assets/LoginScript.js` 里，PowerShell 侧不重复实现

---

## 二、运行入口

### 日常使用

```bat
run.cmd             :: 登录一次（默认）
run.cmd config      :: 打开配置表单：填学号 / 密码 / 供应商，可保存并直接登录
run.cmd status      :: 只看状态：在线与否、本机 IPv4/IPv6、门户是否可达、浏览器路径
run.cmd browser     :: 只探测门户页面结构（有没有表单、有哪些运营商选项），不提交
run.cmd logout      :: 只注销（会断网），排查用
run.cmd test        :: 自测：注销 → 自动登录，验证真的能从离线登回来
```

### 直接用 PowerShell

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1            # 登录
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1 -StatusOnly
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1 -Force      # 已在线也强制登一次
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1 -NoBrowser  # 只用 HTTP 接口
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1 -NoHttp     # 只用浏览器
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1 -TestBrowser
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1 -Logout
powershell -NoProfile -ExecutionPolicy Bypass -File .\AutoLogin.ps1 -ConfigPath D:\other\config.json
```

### 退出码

| 码 | 含义 |
| --- | --- |
| `0` | 已在线，或本次认证成功 |
| `1` | 重试耗尽仍未认证成功 |
| `2` | 配置错误（文件缺失/JSON 非法/字段非法），**不会进入重试循环** |

---

## 三、依赖

| 依赖 | 要求 | 说明 |
| --- | --- | --- |
| Windows | 10 / 11 | 用到 `Get-NetIPAddress`、`HttpWebRequest`、`ClientWebSocket` |
| Windows PowerShell | 5.1（系统自带） | 脚本为 UTF-8 **带 BOM**，5.1 才能正确读中文；不需要 PowerShell 7 |
| 浏览器 | Edge 或 Chrome | 自动化用独立配置目录 + 调试端口，不影响日常浏览器 |
| 门户可达 | `10.0.1.5:80` | 未连校园网时不可达，属正常 |
| Node.js | 仅跑单测时需要 | 运行脚本本身**不需要** Node |

浏览器配置目录：`%LOCALAPPDATA%\PortalAutoLogin\edge-profile`（Edge 136+ 要求开调试端口必须用非默认配置目录）。

---

## 四、配置（表单）

> ⚠️ 仓库自带的默认值是**占位示例**（学号 `388114514`、密码 `0721`、供应商 中国移动），
> 不是任何人的真实账号。首次使用请先改成自己的学号与密码，否则登录必然失败。

首次使用、换学号、改密码、换供应商，都走表单：

```bat
run.cmd config
```

首次运行会在没有 `config.json` 时按 `config.example.json` 自动生成一份，所以表单里会带上这三个默认值，直接覆盖即可。

表单是一个与门户登录页同风格的卡片，三个字段都可直接编辑：

| 字段 | 控件 | 校验 |
| --- | --- | --- |
| 学号 | 文本框 | 必填；4~32 位字母/数字/下划线/点/短横线；**不能自带 `@cmcc` 之类后缀**（后缀由供应商决定） |
| 密码 | 密码框（`UseSystemPasswordChar`，输入即遮蔽） | 必填；4~64 位。已保存时字段会预填，可直接覆盖；清空后保存表示保留原密码 |
| 供应商 | 下拉框 | 必填；只能是 校园网 / 中国移动 / 中国联通 / 中国电信 |

- 未填或格式不对时，错误原因直接显示在表单里，并把光标定位到第一个出错的字段，不会写入文件
- 表单下方实时显示"将提交账号"，例如 `2500220712@cmcc`，避免用户自己手动拼后缀
- **保存并登录**：写入 `config.json` 后立刻调用现有 `AutoLogin.ps1`；**仅保存**：只写文件，稍后跑 `run.cmd`
- 保存只更新 `account` / `password` / `carrier` 三个键，文件里的其它字段（`maxTry`、`cdpPort` 等）原样保留

> 表单没有预设学号，也不会自动生成密码；唯一的默认值是供应商下拉框的选中项（沿用上次保存的通道）。

### 高级：直接改 config.json

界面之外的参数（重试轮数、调试端口等）仍在 `config.json` 里，字段说明：

| 字段 | 默认 | 说明 |
| --- | --- | --- |
| `portalHost` | `10.0.1.5` | 门户地址（只填主机名/IP，不带协议） |
| `portalUrl` | 由 host 推导 | 浏览器要打开的网址 |
| `account` | — | 学号/账号，**不要带 `@cmcc` 后缀** |
| `password` | — | 门户明文提交（`en_md5=0`），故此处为明文 |
| `carrier` | `中国移动` | 校园网 / 中国移动 / 中国联通 / 中国电信，决定账号后缀 |
| `suffixMode` | `auto` | `none` 只提纯账号；`portal` 交给门户按下拉框拼后缀；`auto` 单数轮 none、双数轮 portal |
| `maxTry` | `12` | 最多尝试轮数（开机时网络可能尚未就绪） |
| `retryDelaySec` | `10` | 每轮失败后等待秒数 |
| `cdpPort` | `19222` | 浏览器自动化调试端口 |
| `openBrowser` | `true` | 结束后是否保留/打开门户页 |
| `httpFallback` | `true` | 浏览器失败时是否用 HTTP 接口兜底 |
| `logMaxKB` | `1024` | 日志轮转阈值 |

通道与账号后缀的对应（由门户 `enable_r3=0` 决定，选择运营商等价于拼后缀）：

| 通道 | 后缀 | 实际提交账号 |
| --- | --- | --- |
| 校园网 | 无 | `学号` |
| 中国移动 | `@cmcc` | `学号@cmcc` |
| 中国联通 | `@unicom` | `学号@unicom` |
| 中国电信 | `@telecom` | `学号@telecom` |

`config.json` 不存在时会按本模板自动生成；模板里的 `account` / `password` / `carrier` 就是开箱默认值（占位示例）。

`config.json` 在启动时会被再次校验（表单一层、脚本一层，规则同一份）：学号/密码为空、供应商不在上表、学号自带 `@`、端口或轮数越界，都会直接以退出码 `2` 结束并写日志，不会静默空跑。

---

## 五、开机自启动

启动项只有一个快捷方式：

```
%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\Portal-AutoLogin.lnk
→ wscript.exe "D:\codex\PortalAutoLogin\AutoLogin.vbs"
```

- **关闭**：删除该 `.lnk`（`Win+R` → `shell:startup`），其余文件可保留
- **重建**：在 `shell:startup` 目录新建快捷方式，目标填
  `wscript.exe "D:\codex\PortalAutoLogin\AutoLogin.vbs"`

`AutoLogin.vbs` 只做三件事：切到脚本目录、检查 `AutoLogin.ps1` 与 `lib/` 是否存在、用隐藏窗口启动 PowerShell。开机阶段不弹任何对话框，失败信息只写 `AutoLogin.log`。

---

## 六、工作原理

```
run.cmd / AutoLogin.vbs
  └─ powershell -File AutoLogin.ps1
       ├─ 读 config.json 并校验（失败 → 退出码 2）
       └─ 最多 maxTry 轮，每轮：
            1) TCP 探测 10.0.1.5:80；不可达就等 retryDelaySec 再试
            2) GET /drcom/chkstatus；已在线 → 直接收工
            3) GET / 预热门户页（让 AC 登记本机）
            4) 浏览器自动化（主力）
                 Edge --remote-debugging-port=19222 → CDP Runtime.evaluate
                 注入 LoginScript.js：定位可见表单 → 填账号密码 → 选运营商
                 → 勾免责声明 → 补 term.ipv6 → 提交
                 提交后页面跳转、WebSocket 断开属预期（脚本按 CDP-NAVIGATED 处理），
                 改由 chkstatus 轮询最多 45s 判定是否真的上线
            5) HTTP 接口（备用，httpFallback=true 时）
                 GET /drcom/login?DDDDD=...&upass=...&v6ip=...
            6) 本轮失败 → 等 retryDelaySec 进入下一轮
       └─ 最终复查 chkstatus → 0 / 1
```

为什么主力是浏览器：门户的 HTTP 登录接口在离线瞬间极不稳定（实测连续返回 `203 Bad request(2)`），而浏览器提交走的是门户自己的 `login.init`，与人工点击完全等价。

---

## 七、实现约束（都是踩过的坑）

1. **`0MKKey` 选择器必须带引号**：`input[name="0MKKey"]`。属性值以数字开头不加引号会抛 `not a valid selector`，自动化静默失败。
2. **门户登录页是 JS 动态渲染的**：离线页 HTML（`Dr.COMWebLoginID_0.htm`）里没有 form/input，必须等渲染完。
3. **页面上有 f1~f5 多个表单**：全局取第一个 `upass` 会填到隐藏表单里，提交出去是空密码（门户回 ldap auth error）。必须按"可见的账号+密码表单"定位。
4. **必须带 `v6ip`**：门户 `ee()` 在 `enablev6` 且 `term.ipv6` 为空时会静默 `return false`——表现为"点了登录毫无反应、一个请求都不发"。脚本会轮换本机全局 IPv6 候选。
5. **不要附加 `jsVersion` 参数**：加了会走另一条内核分支并稳定返回 203。
6. **提交后页面跳转会关闭调试 WebSocket**：这属于正常现象，不能据此判定登录失败，否则每次都要白等一轮（旧实现即有此问题）。
7. **页面可能没有 `login` 全局对象**：直接 `login.form = form` 会抛 `ReferenceError`，导致整段脚本异常退出、一次都不提交。现用 `typeof` 保护并回退到点按钮。
8. **密码是明文提交**（`en_md5=0`），因此 `config.json` 里是明文密码，且**不入库**。

---

## 八、验证与自测

```bat
run.cmd status      :: 只读检查：在线状态 / 本机 IP / 门户可达 / 浏览器路径
run.cmd browser     :: 只读检查：门户页面结构（表单、运营商选项、term/login 是否存在）
run.cmd test        :: 真实验证：先注销断网，再自动登录（会断网几秒）
```

单测（不需要网络和浏览器）：

```bat
node tests\LoginScript.test.js
powershell -NoProfile -ExecutionPolicy Bypass -File tests\CdpClient.test.ps1
```

- `LoginScript.test.js`：用最小 DOM 桩跑真实的 `LoginScript.js`，覆盖四条路径——多表单只填可见表单、缺少 `login` 全局对象时回退点按钮、密码写不进去时拒绝提交、页面上没有表单时快速返回 `form-not-found`。
- `CdpClient.test.ps1`：用最小 WebSocket 服务端冒充 CDP，验证握手、帧收发、`JS-EXCEPTION` 提取，以及"提交后连接断开"是否被正确判为 `CDP-NAVIGATED` 而不是失败。

期望日志（成功）：

```
[INFO] 第 1/12 轮：已预热门户页（Dr.COMWebLoginID_0.htm）
[INFO] 已连接浏览器，正在填写登录表单…
[INFO] 浏览器自动化返回：{"ok":true,"step":"login.init(门户拼后缀)","isp":"radio value=@cmcc",...}
[INFO] 浏览器登录成功：已在线 uid=2500220712@cmcc
[INFO] 结果：认证成功，网络已通畅
```

---

## 九、排错

| 现象 | 含义 / 处理 |
| --- | --- |
| 退出码 `2` | 配置问题。日志里会写具体哪个字段不合法 |
| `门户 10.0.1.5:80 暂不可达` | 网线/Wi-Fi 未就绪，或不在校园网内。脚本会继续重试 |
| `203 Bad request(2)` | HTTP 接口被拒（离线时常见）。属备用通道，不影响浏览器通道 |
| `form-not-found` | 页面上没有登录表单，通常表示**已经在线**（在线页是 `Dr.COMWebLoginID_1.htm`）。脚本会继续轮询状态确认 |
| `CDP-NAVIGATED` | 提交后页面跳转、调试连接断开，属预期；以 chkstatus 结果为准 |
| `浏览器调试端口未就绪` | 该配置目录已被另一个（未开调试端口的）Edge 实例占用。关掉那个窗口再试；连续 3 轮起不来后，本次运行余下轮次只走 HTTP 备用通道 |
| `JS-EXCEPTION: ...` | 页面脚本报错，日志带具体原因；配合 `run.cmd browser` 看页面结构 |
| 一直失败 | 先 `run.cmd status` 确认门户可达，再 `run.cmd browser` 看表单是否存在，最后手动登录一次对照 |

日志：同目录 `AutoLogin.log`（超过 `logMaxKB` 轮转为 `AutoLogin.log.1`）。

---

## 十、安全说明

- `config.json` 含明文密码，已加入 `.gitignore`，不会入库；提交前请确认 `git status` 里没有它。
- 本仓库历史提交中曾包含明文口令（脚本外置配置之前）。如果这份历史会被推送到公共远程，**请先修改校园网密码**，或只推送不含历史的干净副本。
- 浏览器自动化使用独立配置目录 `%LOCALAPPDATA%\PortalAutoLogin\edge-profile`，与日常浏览器隔离；认证按 IP/MAC 生效，认证成功后该窗口可直接关闭。
