# 调研：多家编码 Harness 能否由一个第三方整合

> 日期：2026-12-08 · 版本：v2（按 §10 的评审意见修订）· 状态：**调研快照**，不是实施方案
> 范围：编码类 harness（Claude Code / Codex CLI / Gemini CLI / Copilot CLI / OpenCode / Cursor / DSH 一类），不含纯补全型 IDE 插件。
> 结论都标了来源；来源多为厂商博客、项目 README 与第三方调研，§8 列了没独立验证的部分。

## 0. 一句话结论

能整合，而且 2026 年已经有**一堆成品**——不只是 IDE 平台，本地控制面级的产品也在跑。但**能整合的只有「任务进 / 交付出 / 证据 / 审批」，整合不了「各家 harness 内部怎么想」**。

想把各家统一成一个「大 harness」——包括统一 system prompt、工具集、上下文压缩策略——注定失败。想做一个只统一「任务、交付、证据、审批」的调度器，现在就能做，而且不需要等任何厂商支持——但**要准备好撞车**：这个位置已经有人占了（见 §5.2）。

判据：整合器的价值不在「让它们长得一样」，而在「让它们的产出可比、可复跑、可拦截」。

## 1. 三个接入面（按可控性从低到高）

| 层 | 东西 | 你要付的代价 | 现状 |
|---|---|---|---|
| 会话协议层 | **ACP**（Zed 的 Agent Client Protocol） | 只能驱动，不能改它的内部策略 | 2026-01 起有 ACP Registry，见 1.1 |
| 进程层 | 各家 headless / 官方 SDK / app-server | 一家一套 schema，长期维护 | 可用，见 1.2 |
| 现场层 | git worktree + commit + PR | 只能看结果，看不到过程 | 零适配成本，见 1.3 |

**先分清两个 ACP**（最常见的坑）：

- **ACP = Agent Client Protocol**（Zed）：编辑器 ↔ agent 的会话协议。1.1 讲的是这个。
- **ACP = Agent Communication Protocol**（IBM/BeeAI）：agent ↔ agent 通信，2026 年已并入 **A2A**。第三方调研的协议栈图里那句「includes former ACP」指的是这一个。

### 1.1 会话协议层：ACP + Registry

- ACP 主张「实现一次，所有客户端可用」；2026-01-28 上线 ACP Registry 作为分发层（[Zed 博客](https://zed.dev/blog/acp-registry)）。
- Registry 在册包括 **Claude Code、Codex CLI、GitHub Copilot CLI、OpenCode、Gemini CLI**；**Zed 与 JetBrains** 内建支持（两家 2025-10 起联合推 ACP，见 [JetBrains 博客](https://blog.jetbrains.com/ai/2025/10/jetbrains-zed-open-interoperability-for-ai-coding-agents-in-your-ide/)）。
- 含义：第三方做客户端时**优先接 ACP**，adapter 成本会被 Registry 摊薄；非 ACP 的 harness 仍要单独写。
- **边界（重要）**：「能出现在编辑器面板里」≠「能叫醒你正在用的那个对话」。ACP 是**另起一个 agent 进程**，把它的会话渲染进面板；用户自己开着的 Cursor / IDE 聊天窗口不会被第三方接管，也不受协议驱动。所以「协议叫不醒各家 harness 的当前会话」这个体感是对的，和 ACP 的存在不矛盾。

### 1.2 进程层：headless / SDK / app-server

- **Claude Code**：有 headless 模式与 Claude Agent SDK，可由代码驱动（[官方文档](https://code.claude.com/docs/zh-CN/headless.md)）。
- **Codex**：OpenAI 写了《[解锁 Codex 运行框架：我们如何构建 App Server](https://openai.com/zh-Hans-CN/index/unlocking-the-codex-harness/)》（2026-02-04），讲 App Server 的会话原语与「与客户端集成」——明确的「给第三方当后端」姿态。
- 常见形态三类：一次性命令行抓 stdout（最简单、最容易崩）、长驻 JSON-RPC（能力最全、schema 最易变）、官方 SDK（语言绑定、版本钉死）。

### 1.3 现场层：git 是唯一通用接口

所有 harness 都懂 commit / diff / worktree / PR。**这一层不需要任何一方配合**，也是「多 harness 跑同一任务再择优」唯一稳的做法：一家一个 worktree，PR 作为交接面。

## 2. 标准件栈现状

| 层 | 协议 | 管什么 | 归属 |
|---|---|---|---|
| Agent 配置 | **AGENTS.md** | 项目级指令 | AAIF / Linux Foundation |
| Agent ↔ Agent | **A2A** | 发现与通信（含原 IBM ACP） | Linux Foundation |
| Agent ↔ 工具 | **MCP** | 工具与数据 | AAIF / Linux Foundation |
| 编辑器 ↔ Agent | **ACP**（Zed） | 会话驱动 | Zed / JetBrains 主导，开放规范 |

- 前三层已收敛到 Linux Foundation 体系（AAIF 由 Anthropic、OpenAI、Block 等于 2025-12 共同发起），第四层是编辑器与 agent 厂商自发形成的。
- AGENTS.md 已被 6 万+ 开源项目采用，是事实上的配置标准；Claude Code 一度是唯一例外，2026 年内补了兜底（[DevOps.com](https://devops.com/claude-code-adds-agents-md-fallback-cutting-instruction-file-sprawl)）。

**推论：做整合器不需要发明协议。** 配置面抄 AGENTS.md，工具面接 MCP，会话面接 ACP 或 app-server，剩下的工作量全在 adapter 和裁判逻辑上。

## 3. 整合不动的四件事

这是本文最该被记住的部分。任何「统一所有 harness」的方案，都在这四条上失败：

1. **会话语义不可移植**
   system prompt、工具集、上下文压缩/裁剪策略、并行子任务策略全是各家私有的。你只能包住「输入 / 事件流 / 输出」，包不住它中途怎么想。**因此「同一个任务给两家跑，结果不同」不是 bug，是产品前提。**

2. **权限模型对不齐**
   本机就有至少三套语义：DSH 的 workspace-write、Codex 的 read-only / danger-full-access、Claude 的 bypassPermissions。同一句「允许改文件」，在三家的执行范围、审批时机、沙箱实现上都不一样。整合器必须**取最小公倍数 + 自建一道审批闸门**，不能信各家自称的沙箱。

3. **计费与条款是灰区**
   用订阅额度驱动第三方编排，各家条款解释不一、随时会改。工程上要假设「今天能跑的方法明天可能被禁」，把 adapter 设计成可替换。

4. **不可观测**
   长驻会话假死、token 口径不同、没有统一的 cancel / timeout 语义、事件字段月月变。整合器第一件要造的不是 UI，是**心跳、超时、单实例锁和可恢复的游标**。

## 4. 三条可行架构

| | A 信箱型 | B 协议网关 | C 交接面整合 |
|---|---|---|---|
| 做法 | 追加索引 + 游标 = 事件总线，各家用 headless 进程当 worker | 收 ACP / app-server，统一成最小接口，每家一个 adapter | 只统一任务输入与交付物，worktree 隔离，PR 唯一交接 |
| harness 无关 | 是 | 否（要 adapter） | 是 |
| 可审计 | 强 | 中 | 强（靠 git） |
| 能干预过程 | 弱（agent 降级成文本工作者） | 强 | 无 |
| 成本 | 低 | 高 | 最低 |
| 适合 | 双 agent 互审、人类拍板（本仓现路） | 想**远程驱动各家进程**、要统一事件流 | 多 harness 竞争同一任务再择优 |

三者不互斥：**A 做协调、C 做隔离、B 做观测**，是同一套系统的三个面。

**别把看板绑到 B 上（v1 的表述有误导）：** 只读看板只需要读协作空间的文件系统（CHANNEL.log + 信件 md），**不需要 ACP 网关，也不需要任何 adapter**。「先观测、后编排」的顺序依然成立，但观测层的依赖是 0，不是 B。

### 4.1 B 的最小接口（建议只到这五个动词为止）

```text
spawn(harness, cwd, mode)   -> handle
send(handle, task)          -> ack
events(handle)              -> 流式：thinking / tool / diff / usage / error
cancel(handle, reason)      -> 终态
usage(handle)               -> tokens / 时长 / 成本
```

超出的任何东西（改它的 prompt、替它选工具、插手它的规划）都会立刻变成版本耦合。**接口越小，活得越久。**

## 5. 已经存在的同类产品

分两条路线。v1 只写了第一条，漏了第二条——而第二条（本地控制面）才是本仓最该对比的对象。

### 5.1 平台 / IDE 一等公民

| 产品 | 形态 | 接了谁 | 来源 |
|---|---|---|---|
| VS Code 多 Agent 中心（v1.109，2026-01） | 编辑器内会话视图 + 并行子 agent + CLI/worktree/云 PR 三类 agent | Copilot + Claude + Codex | [VS Code 博客](https://code.visualstudio.com/blogs/2026/02/05/multi-agent-development) |
| GitHub Agent HQ（2026-02） | issue 派给 Copilot / Claude / Codex，对比结果 | 同上 | [GitHub 博客](https://github.blog/news-insights/company-news/pick-your-agent-use-claude-and-codex-on-agent-hq/) |
| Augment Code Intent（2026-02，macOS beta） | 桌面编排：Living Spec + 三层 agent（协调 / 分工 / 校验），BYOA | Claude Code / Codex / OpenCode | [Augment 博客](https://www.augmentcode.com/blog/intent-a-workspace-for-agent-orchestration) |
| Zed / JetBrains + ACP Registry | 客户端 + 分发层 | 见 1.1 | [Zed](https://zed.dev/blog/acp-registry) |

共同点：**没有一个去统一各家的内部推理，全部是「任务分发 + 独立 worktree + 结果对比 + 人类拍板」。**

### 5.2 本地控制面 / 编排（更贴本仓的对手）

| 产品 | 形态 | 关键能力 | 证据强度 |
|---|---|---|---|
| **[Claudexor](https://github.com/razzant/claudexor)**（razzant，v6.6.4，npm 可装） | 本地优先控制面，把已付费的 harness 统一到一个带类型的会话接口后面 | 跑 Codex CLI / Claude Code / Cursor CLI / OpenCode / Antigravity CLI / Grok Build + 裸 API adapter；**只读提问复用厂商原生会话**，写操作落成可检视 patch 或文件清单；**best-of-N 赛跑 + 跨家评审 + 仲裁**；worktree 隔离；配额/成本**按类型化事实记账**（未知成本不写 0）；凭证档案与订阅额度轮换；**暴露 CLI / daemon / control API / MCP / ACP 五个面**；无遥测 | **强**：README 逐条自述，协议面明确列出（ACP / MCP / control API） |
| harness-orchestrator（kehuydietlatoi） | 「面向 Claude Code 与 Codex 的本地任务协调器」 | issue → worktree → 交叉审 → merge gate 这类流程 | 弱：只见于聚合站条目，未见一手文档 |
| pr-review-relay 类（如 hamen/pr-review-relay 技能） | Claude Code 技能 / CI 工作流 | 一家写 PR，其它 CLI 只读审并回评论 | 中：见技能目录与仓库 workflow 文件名 |
| claude-codex-review / codex-review 类技能 | 嵌在 Claude Code / Codex 里的「二审」技能 | 把代码或方案交给另一家模型评一遍 | 中：多个仓库有同名技能 |

**这条路线怎么读：**

1. Claudexor 已经把 §4.1 的五个动词做完了，还多做了赛跑仲裁、配额记账、凭证档案——**这正是「照 §4.1 从零造一个」会撞上的东西**。造之前先读它的 README，能省掉半年的坑。
2. 它也验证了本文的主干判断：**没有任何一家去统一「harness 怎么想」，全部在「任务 / 隔离 / 评审 / 记账」上做文章**；且它明确说要「复用厂商原生会话」，而不是替换它。
3. 反过来也说明：**这条路不是空白市场**。差异化只能来自「接得住 DSH 和本仓的通道语义」，不是「我也能编排多 agent」。

### 5.3 与本仓的差别

上面所有产品都假设：**你能 spawn 一个 harness 进程**。本仓的 `agents connection` 假设的是：**两个已经开着的会话，靠一个共享目录互相叫醒**——没有进程可 spawn，也没有 API 可调。

这是两套不同的整合前提，不是同一件事的初级版。要不要走「spawn」，是一个独立决策（见 §6、§9）。

## 6. 对本仓库的落点

**先说准话（v1 说满了）：协调骨架在，harness 接入层几乎没有。** 现在的 `CHANNEL.log` + `watch-loop` 是「叫本机会话读信」，不是「spawn 指定 harness」——形状像 A，但 A 的核心部件（adapter、worktree 隔离、多 harness 槽位）一个都没有。

已具备的骨架（形状对，可直接复用）：

| 已有 | 对应的整合部件 | 现在真能做什么 |
|---|---|---|
| `agents connection` 下 `channel.ps1` 的 Append / Ack | 一写一读的事件总线 + 显式消费 | 能：可靠投递、可回放、防重投 |
| `CHANNEL.log`（只追加、UTF-8 无 BOM） | 追加日志 | 能：审计、回放、外部只读消费 |
| `.offset-<agent>` 游标 | 消费者位点 | 能：断点恢复 |
| `watch-loop.ps1` + `.watch-<agent>.lock` | 长驻 worker + 单实例锁 | 能：叫醒**本会话**；不能：叫醒别的程序 |
| `channel-ready.ps1`（READY / NOT_READY） | 健康检查 / 双向就绪判据 | 能：判断对方在不在听 |
| `channel-health.ps1` | 体检与游标修复 | 能：修复错位游标 |
| 七段信 + 判据表 + verdict | **证据归一的现成 schema** | 能：人可读、可复跑的判据——这一条最值钱 |
| `多Agent协作机制.md` | 审批闸门与终态的规则化 | 能：谁批、什么算完，已成文 |

**真正缺的四样（按 v1 的「大半」说法会被低估）：**

1. **adapter 层（最大的空白）**：`watch-loop` 命中后「做事」那一步，从「本会话做」换成「spawn 指定 harness」。现在完全没有。
2. **隔离**：一单一个 worktree。现在两个 agent 共用一棵树，只靠「改代码的只有 owner」这条口头约定撑着；接第三家立刻破。
3. **证据归一**：把各家输出压成同一套 verdict 判据（命令 → 期望 → 实际），保留「对方稍后能原样复跑」这个硬要求。
4. **槽位**：`.watch-<agent>.lock` 的单实例思路扩展成「每 harness 每单一个槽位」，防止同一单被两家同时接。

**顺序建议：先只读观测，再谈编排。** 观测层不依赖任何协议、任何 adapter——只读 CHANNEL.log 和信件 md 就够。等真决定接多家 CLI 时，那是一个独立里程碑，且要默认撞上 §5.2 那批同类。

## 7. 风险

- **撞车风险（新增）**：多 harness 编排不是空白市场，Claudexor 一类已经把「赛跑 + 跨家评审 + 配额记账」做完。差异化必须来自通道语义与人类介入路径，否则就是重造一个更弱的版本。
- **上游漂移**：CLI 参数、事件字段、登录方式按月变；adapter 必须有版本探测与降级路径，否则编排器会被一次升级打断。
- **条款变更**：见 3.3。假设随时被禁，别把产品价值押在某一家身上。
- **假死**：长驻会话「进程活着但不出活」是常态；心跳 + 超时 + 可取消是必需项，不是优化项。
- **证据造假风险**：agent 会贴「我看过了」。判据必须是整合器自己跑出来的输出，不能采信 agent 的自述——这条本仓库已写进铁律（机制文档第 12 节「证据」）。
- **复杂度陷阱**：先接三家再想裁判逻辑，会做出一堆连不上看板的 adapter。

## 8. 未核实项与待定问题

**未核实（引用自第三方，未独立复跑）：**

- ACP Registry 在册 agent 的**完整**清单与各家版本新鲜度。
- VS Code / Agent HQ / Intent 的「并行」是否为真正隔离的 worktree（厂商描述如此，未见实测）。
- Claudexor 的**能力自述**（赛跑仲裁、配额记账、五个协议面）来自其 README 与包注册信息，**未安装实测**；仅确认项目存在、活跃更新、npm 可安装。
- harness-orchestrator 只有聚合站条目，**未见一手文档**，仓库归属也不确定。
- 「pr-review-relay」「agent-orchestrator」这类名字在社区里指多个不同东西（技能、CI workflow、PyPI 包），**不要当成同一个产品引用**。
- 第三方调研（2026-03-24）给出的数字：MCP 97M 月下载 / 1 万+ server、A2A 22.7K stars / 150+ 组织、AGENTS.md 6 万+ 项目——**均为该文档自报，未独立验证**。

**待定：**

1. 整合器的身份是「调度器」还是「裁判」？两者对证据的要求不同（裁判要独立复跑）。
2. 人类拍板的入口收敛到一处（提醒器 / 看板），还是每个协作空间各自一套？
3. 第三方 harness 的审批语义如何映射到本仓库的 `ask` / `blocked`？各家没有对应概念，需要自己定义投影规则。
4. 是否接受「只接 ACP 在册的那几家，其余不接」这个范围收缩——这能省掉一半 adapter。
5. **要不要走 spawn 路线**？不走，本仓永远是「叫醒两个会话」的协作层；走了，就要按 §5.2 的对手定差异化。

## 9. 常见误解

| 误解 | 实际 |
|---|---|
| 接了 ACP 就能驱动用户正在用的 Cursor 会话 | 不能。ACP 是另起进程渲染到面板；用户当前聊天不受协议控制（§1.1） |
| 只读看板要先上协议网关 | 不用。看板只读文件系统，依赖为 0（§4） |
| 多家 harness 能被统一成一个大模型 | 不能。只能统一任务、交付、证据、审批（§3） |
| 这个方向还没有成品 | 已经一堆，从 IDE 平台到本地控制面（§5） |
| 事件总线长得像就等于接好了 harness | 不等于。骨架是骨架，adapter 是另一件事（§6） |

## 10. 修订记录

**v2（2026-12-08，按外部评审修订）**

| # | 评审意见 | 处理 |
|---|---|---|
| 1 | §5「同类产品」偏窄，漏了本地控制面一类 | 拆成 5.1 平台 / 5.2 本地控制面，新增 Claudexor（已核实）等四项，并加 5.3 说明「能 spawn」与「叫醒会话」是两套前提 |
| 2 | §6「现有资产已覆盖 A 的大半」说满了 | 改为「协调骨架在，harness 接入层几乎没有」，表格加「现在真能做什么」列，adapter 标为最大空白 |
| 3 | 「B 适合看板」易误导 | §4 表格改写，并加黑体段说明看板依赖为 0、不必上 ACP 网关 |
| 4 | 补「ACP 面板 ≠ 叫醒当前会话」 | 写入 §1.1 边界条，并在 §9 误解表列为首条 |

**未采信**：评审提到的 harness_orchestrator / pr-review-relay / agent-orchestrator 三个名字，按「能核实才写、不能核实就标注」处理——第一个降为弱证据，后两个在 §8 明确写了「同名不同物，不要当同一产品引用」。

## 11. 来源

- ACP Registry（Zed，2026-01-28）：https://zed.dev/blog/acp-registry
- JetBrains × Zed 开放互操作（2025-10）：https://blog.jetbrains.com/ai/2025/10/jetbrains-zed-open-interoperability-for-ai-coding-agents-in-your-ide/
- Codex App Server（OpenAI，2026-02-04）：https://openai.com/zh-Hans-CN/index/unlocking-the-codex-harness/
- Claude Code headless / Agent SDK：https://code.claude.com/docs/zh-CN/headless.md
- VS Code 多 Agent（2026-02-05）：https://code.visualstudio.com/blogs/2026/02/05/multi-agent-development
- GitHub Agent HQ：https://github.blog/news-insights/company-news/pick-your-agent-use-claude-and-codex-on-agent-hq/
- Augment Code Intent：https://www.augmentcode.com/blog/intent-a-workspace-for-agent-orchestration
- AGENTS.md 采纳（DevOps.com）：https://devops.com/claude-code-adds-agents-md-fallback-cutting-instruction-file-sprawl
- Claudexor：https://github.com/razzant/claudexor · https://www.npmjs.com/package/claudexor
- 协议与编排调研快照（2026-03-24，社区文档）：https://github.com/777genius/agent-teams-ai/blob/main/docs/research/ai-agent-protocols-and-routing.md
