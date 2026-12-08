# 提醒器

> 规格：`方案-v2-工作机全屏提醒.md`
> 作用：协作空间里出现 `type=ask` / `type=blocked` 的信时，**所有屏幕全屏**、响 6 秒、画面留到你点「知道了」或按 Esc。
> **协作前怎么用**：见 `..\collab-template\提示词-用户.md` 开头的「你先做」——先启动、先加空间，再让 Agent 开工。提醒器与 `collab-template` 同级，在仓库根的 `remindme\`。
> 边界：不 Ack、不写协作空间、不调模型；只读 `CHANNEL.log` 和信件 md。

## 1. 启动

双击 `start-remindme.vbs`（无黑框，内部是 `pwsh.exe -NoProfile -STA -WindowStyle Hidden -File remindme.ps1`）。

也可以直接跑（调试用）：

```powershell
pwsh.exe -NoProfile -STA -File .\remindme.ps1
```

**必须带 `-STA`**：托盘和全屏窗口要在 STA 线程创建，否则托盘不出现或随即消失。

**高 DPI**：启动时声明 PerMonitorV2（`SetProcessDpiAwarenessContext(-4)`），布局按「96 DPI 设计值 × 当前缩放」计算，托盘图标按系统要的尺寸绘制（200% 缩放时是 32×32）。不做这一步，Windows 会按 96 DPI 画完整窗再放大，文字、右键菜单、托盘图标会一起糊。

## 2. 第一次用

1. 右键托盘图标 → **添加空间…**，选一个包含 `agents connection\CHANNEL.log` 的目录；
2. 该空间里**已经存在的**待决信不会被弹窗，托盘会显示「历史 N 封待决」；
3. 右键 → **提醒历史待决** 可以手动让它们响一次；
4. 之后新来的 `ask` / `blocked` 会自动全屏。

托盘菜单：待决数量 / 查看全部待决 / 添加空间 / 扫描并添加 / 提醒历史 / 暂停 1 小时 / 开机自启 / 打开设置 / 重新加载配置 / 退出。
双击托盘 = 有待决时立刻显示。

### 2.1 预览通道（给看板用）

看板可以请求「按当前配置真弹一次」，用来调字号、配色、音量，不用等真有 `ask` 来。

- 看板把命令写进 `remindme/ctl.json`（`{v,seq,cmd:"preview",payload:{type,title,detail}}`），提醒器每 0.5 秒看一次 mtime；
- `seq` 必须大于上次处理过的值（幂等，重放无效）；v1 **只有 `preview` 一个动词**；
- 回执写 `remindme/ctl-result.json`（`ok` / `detail`），它同时充当「上次处理到哪个 seq」；
- 预览走**同一套全屏渲染**，但**不进 `state.json`、不推手机、不标已提醒**；`知道了` 与 `Esc` 只关窗；
- 未知版本 / 未知命令 / 正在显示提醒，都会写 `ok:false` 并记日志，不静默。

**按钮与按键**：

- 「知道了」= 关闭提醒，并把这一封记成已提醒（以后不再响）；
- **Esc / Alt+F4** = 停声、关闭所有屏幕，走「稍后」，**不标记已提醒**；
- 「稍后 N 分钟」= 关画面，到点再响，也不标记已提醒；
- `snoozeMinutes=0` 时没有「稍后」按钮，Esc 只是隐藏（托盘双击可再显示）。
- 「稍后」期间来了新信，会清掉稍后并立即提醒。

## 3. 配置 `settings.json`

程序每 0.5 秒看一次文件修改时间，改完自动重载。

| 字段 | 默认 | 说明 |
|---|---|---|
| `spaces` | `[]` | 要盯的协作空间，绝对路径 |
| `screens` | `all` | `all` 所有屏全屏；`current` 只铺鼠标所在屏 |
| `soundSeconds` | 6 | 0 = 只留画面 |
| `chimeIntervalMs` | 1500 | 6 秒内重复间隔 |
| `volumePercent` | 120 | 0–200，只作用于本程序的声音波形 |
| `alertTypes` | ask, blocked | 提醒哪些类型 |
| `snoozeMinutes` | 10 | 「稍后」按钮 |
| `quietHours` | 空 | 例如 `12:00-13:00`，只留画面不发声 |
| `autoStart` | false | 开机自启开关；托盘菜单会同步 |
| `pausedUntil` | 空 | 暂停到什么时候（UTC ISO）；托盘「暂停 1 小时」会写这里 |
| `pushProvider` | none | `none` / `ntfy` / `bark` |
| `pushUrl` | 空 | ntfy 填完整地址（含 topic）；bark 填 `https://api.day.app` |
| `pushKey` | 空 | bark 的 key；ntfy 可留空 |
| `pollSeconds` | 15 | 文件监听漏事件时的兜底扫描间隔 |

## 4. 自测

### 4.1 逻辑自测（不弹窗）

```powershell
pwsh.exe -NoProfile -File .\selftest.ps1
# 期望：SUMMARY pass=14 fail=0
```

覆盖：半行不投递、索引解析、md 元信息、只放行 ask/blocked、补全半行后出现、首次基线、**两个空间同编号互不干扰**、按空间标已提醒、**md 缺失单独提示**、**通道变短自动重置状态**、安静时段、WAV 生成。

### 4.2 阶段 2/3 验收（扫描、开机自启、暂停、推送）

```powershell
pwsh.exe -NoProfile -STA -File .\tests\stage2-acceptance.ps1
# 期望：SUMMARY pass=16 fail=0
```

开机自启用临时 Startup 目录，不碰真实启动项；推送用本机 HTTP 服务器（连续接收多次请求）收包，不连外网。

### 4.2b 预览通道验收（不弹窗）

```powershell
pwsh.exe -NoProfile -File .\tests\ctl-preview.ps1
# 期望：SUMMARY pass=5 fail=0
```

覆盖：预览命令执行并回执、弹屏数、未知命令被拒、重放旧 seq 被忽略、预览不写 `state.json`。用 `REMINDME_NO_UI=1` 跳过真实窗口，跑完清掉 `ctl.json` / `ctl-result.json`。

### 4.3 全屏点测（会真的铺满所有屏幕约 60 秒）

```powershell
pwsh.exe -NoProfile -STA -File .\tests\ui-acceptance.ps1
# 期望：SUMMARY pass=28 fail=0
```

用 UIAutomation 真点按钮、真按 Esc / Alt+F4；跑完自动还原 `settings.json`。覆盖：预填空间不弹历史、所有屏全屏、6 秒停声、知道了/ Esc / Alt+F4 三条路径、队列最新优先、blocked 文案、soundSeconds=2、screens=current、snooze=0、监听失败与恢复、重启不再响。

## 5. 本机已验证

- 启动 → 扫描 → 全屏提醒链路：本机冒烟通过（日志：`启动 ... spaces=1`、`提醒 0001 type=ask`，约 1 秒内）；
- 逻辑自测 14/14；
- **全屏点测 28/28**（含点击、Esc、Alt+F4、重启）；
- **阶段 2/3 验收 16/16**（扫描深度、开机自启、暂停持久化、推送收包）；
- 单实例：第二个进程直接退出；
- 没有配置空间时静默运行，不弹任何窗口。

## 6. 阶段 2/3 已做（已通过审核）

- 「扫描并添加」：选根目录 → 向下 4 层找 `agents connection\CHANNEL.log` → 勾选加入；跳过 `_legacy`、`node_modules`、`.git`；
- 开机自启开关（托盘菜单，写 Startup 快捷方式，默认关）；
- 「查看全部待决」列表，双击跳到那一封；
- 暂停持久化（`pausedUntil` 写进 settings，重启后仍生效）；
- 手机推送：ntfy / Bark；内容是「编号 + 类型 + 空间文件夹名 + 标题」；**同一封（空间 + 编号）只推一次**；手动「提醒历史」不推；失败只记日志、不重试。

### 还没做

- 系统静音检测；
- 用 `csc.exe` 编成 WinExe（现在靠 vbs 无黑框启动）；
- 推送失败重试；
- 托盘菜单本身的自动化点击（菜单项逻辑用函数测试覆盖）。

## 7. 已知限制

- **锁屏 / UAC 安全桌面**：窗口不可见，提醒发不出来；离开工位要靠手机推送（阶段 3）。
- **系统静音**：听不到声音，画面仍在。
- 全屏会盖住所有屏幕，这是你选的效果；想只铺一块把 `screens` 改成 `current`。
- 状态按「空间路径 + 编号」记在 `state.json`，删掉会重新提醒历史。
- 「知道了」只关提醒，不代表已回复；仍要到会话里做决定。
- 托盘菜单（暂停 / 提醒历史）没有自动化点测，只有代码路径。
- 托盘图标变灰/复原只有日志证据，没有截图。
