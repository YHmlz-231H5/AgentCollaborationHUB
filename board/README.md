# 协作看板（board）

> 状态：**P0（零依赖静态快照）已实现并通过验收**；P1 起上 Node/Vite。
> 依据：[方案 §13](../docs/方案-本地协作看板-v1.md) 与 [审核答复](../docs/评审回复-方案-本地协作看板-v1.1.md)。
> 硬约束：**通道只读**——本目录任何代码都不得写协作空间里的文件；可写的只有 `board/out/`（已进 .gitignore）。

## 是什么

把本机「协作空间」（`<空间>\agents connection\`）摊成一块只读面板：状态、时间线、信件正文。

P0 目标是先证明**解析**对，UI 只是把正确数据画出来；所以先出一张静态 HTML，等解析稳定了再套框架。

## 现在能跑

```powershell
# 生成快照（可传多个空间）
node board/tools/snapshot.mjs "D:\某个协作空间" --out board/out/demo

# 打开 board/out/demo/index.html
```

输出：

| 文件 | 内容 |
|---|---|
| `board/out/<名>/index.html` | 单文件静态面板（内联 CSS，无脚本、无外链） |
| `board/out/<名>/snapshot.json` | 同一份数据的结构化版本，供后续服务与验收断言 |

## 验收

```powershell
pwsh -NoProfile -File board/tools/acceptance.ps1
# 期望：SUMMARY pass=11 fail=0
```

覆盖：完整行解析、半行丢弃、补全后出现、类型/标题取自 md、状态推断（最新是 ask → 等人拍板）、双指标时长、HTML 内容、无脚本标签、**每次快照前后协作空间整树指纹不变**。

## 解析口径（必须与通道/提醒器一致）

- 只认**完整索引行**：最后一行不以 `xxx.md` 结尾就丢掉；以 `#` 开头的说明行忽略。
- 索引行必须正好 5 段（`时间 | 编号 | 从→到 | 主题 | 文件名`），编号 4–5 位数字，方向用 U+2192。
- `type` / 标题 / 问题摘要从**信件 md 前 100 行**取，与 `remindme/lib/detect.ps1` 同规则。
- 键 = 协作空间绝对路径 + 编号。

## 目录

```text
board/
  tools/
    snapshot.mjs     # P0 快照生成器（零依赖）
    acceptance.ps1   # P0 验收（11 条）
  out/               # 生成物（gitignore）
```

## 尚未做

- P1：Node 服务 + Vite/React 壳（含 SSE 或轮询刷新）
- P2：提醒器配置面（读写 `remindme/settings.json`，原子写 + `.bak` + revision/409）
- P3：`ctl.json` 预览通道（看板 → 提醒器真全屏）
- P4：视觉打磨（丑的修复排在这里）

## 边界

- 不 Ack、不 Append、不碰 `.offset-*` / `.channel.lock` / `.heartbeat-*`。
- 不启动/停止任何 Agent，不挂 `watch-loop`，不代发信。
- 只绑 `127.0.0.1`（P1 起）。
- 提醒器配置只有一份事实源：`remindme/settings.json`；`board/` 不得再存 `spaces`。
