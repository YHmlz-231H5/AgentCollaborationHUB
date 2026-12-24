# 多 Agent 协作机制

操作员 `operator` 写代码、出证据、发信。审核员 `reviewer` 独立复跑、发 verdict。用户回答业务问题、批准不可逆操作。

两人没有共享上下文，不能互相调用，只共用 `agents connection` 这个目录。

## 0. 角色与主线

| 角色 | 通道名 | 做什么 | 不做什么 |
|---|---|---|---|
| 操作员 | `operator` | 写代码、跑命令、出证据、commit/push、发交付 | 自己批自己；业务不确定时靠猜 |
| 审核员 | `reviewer` | 独立复跑、审代码与方案、发 verdict | 改产品代码；替操作员补证据 |
| 用户 | 无 | 回答 `ask`、拍板业务、批准不可逆操作 | 不手写通道文件 |

- **两边都挂 `watch-loop.ps1`**，每人同一时刻只开一个。挂上后用 `channel-ready.ps1` 自检，`READY` 才算就绪。
- 命中即退出：处理完必须重新挂，否则从此静默（这是最常见的「信到了没人动」原因）。
- 同一单只有一个 `owner`（通常是操作员）。方案两边都可以提，改产品代码的只有 owner。

主线：

```text
操作员接单/提案 → (业务不确定? 立刻 ask 人) → 执行 → 证据
   → commit（本地） → review（附 hash） → 审核员独立复跑
   → fail：操作员改，新 commit，再 review
   → pass：操作员 push → 发 progress（state=done, ahead=0） → 任务结束
```

## 1. 六条铁律

1. **列出来不算已读**：`Unread` / `Watch` 只显示最老的一封发给我的信，**不写游标**；处理并 `Append` 成功后，用 `Ack -Id <编号>` 显式消费。
2. **一个循环**：干活 → 等通道 → 处理 → 再等。操作员和审核员都挂 `watch-loop.ps1`，各只挂一个。命中后处理、回信、Ack，然后重挂。
3. **索引只追加**：写 `CHANNEL.log` 只走 `channel.ps1 -Mode Append`；游标不手写；不自造 watcher。
4. **结论带证据**：命令输出 / 测试汇总行 / HTTP 状态码 / SQL 结果。收到必回，极简 `ack`（`# ` 标题行 + 元信息行，两行）也算；终态必须显式写。
5. **拿不准就停**：业务口径不清在发现时就 `ask`，不先用 proposal 谈满两轮；技术方案分歧走 proposal，最多两轮，第 3 轮升级给人。
6. **交付要落库**：产品代码批规则不变（pass 前可本地 `commit`、pass 后 push）。运维/文档批 closing 前须把本批结论文档（或可复跑探针）提交到批所属仓库，或在 closing 写明「无入库」及理由。通道与运行态不为留档义务而提交。细则见 §16.1。

## 2. 目录

```text
agents connection/
├── AGENTS.txt              # 参与者名单
├── CHANNEL.log             # 索引：一行一条（UTF-8 无 BOM）
├── channel.ps1             # Unread / Watch / Append / Status / All / Init / Ack
├── watch-loop.ps1          # 常驻监听
├── channel-health.ps1      # 体检（游标、pending、心跳）
├── channel-ready.ps1       # 开工自检：监听是否真挂着、对方是否也在听
├── 多Agent协作机制.md
├── _templates/信件模板.md
├── .offset-<agent>         # 游标（本地，不入库）
├── .channel.lock           # 发信锁（本地，不入库）
├── .watch-<agent>.lock     # watcher 单实例锁（本地，不入库）
└── .heartbeat-<agent>      # 心跳（本地，不入库）
```

- 每个人只写自己的 `.offset-<自己>`。
- 游标不入库。新机器先 `Unread`。确认历史已处理过，再用数字游标上的 `Init -Force` 跳到末尾，或逐封 `Ack`。不要复制别人的游标。
- 正文和索引随 git 走。

## 3. 消息格式

### 3.1 标题行 + 元信息行（每封的最前两行）

```markdown
# 一句话标题（看板列表就取这一行——不能省）
> 回 0000 · task=T-001 · type=task · owner=operator · round=1 · verdict=pending
```

- 第一行必须是 `# ` 标题，第二行是元信息行。缺标题行，看板流水会显示「（无标题）」。

| 字段 | 取值 |
|---|---|
| `type` | `task / progress / review / verdict / proposal / ask / decision / ack / blocked` |
| `owner` | 这单唯一的操作员 |
| `round` | 方案/审核轮次，从 1 开始 |
| `state` | 仅 progress 用：`normal / probe / closing / done` |
| `verdict` | `pending / pass / fail / pass-with-notes`（非审核信写 `n-a`） |

- 类型只有这 9 个。不用 `closed`、`rejected`。
- `ack` 只有两行（`# ` 标题行 + 元信息行），没有七段。**标题行不能省**。对 `ack` 不回。
- `blocked` 写：卡在哪、已试过什么、需要谁给什么。
- `probe` / `closing` 是 `progress` 的 `state`。`done=1` 只用于 pass 后收尾。

### 3.2 正文七段（只强制 task / review / proposal / ask）

```markdown
# 一句话标题（要对方做什么 / 回答什么）
> 回 NNNN · task=... · type=... · owner=... · round=... · verdict=...

## 目标
## 现状
只写可验证事实（命令输出、文件:行号、SQL 结果、commit hash）。
## 任务
## 判据
可直接复制粘贴的命令 + 期望输出。
## 不要做
## 交付物
```

其余类型可以短，但结论后面必须有证据行。

### 3.3 文件名

```text
NNNN-<from>-to-<to>-<slug>.md
```

- `from/to` 用 `operator` 或 `reviewer`。`slug` 用小写字母、数字、连字符。
- 编号必须与文件名、`-Id`、`-Agent`、`-To` 一致，否则 Append 拒绝，日志不落行。
- 一封一主题。

## 4. 开工

开工顺序固定，**不挂监听不算开工**：

```powershell
cd "<通道目录绝对路径>"

# 1) 挂监听：放进平台托管后台作业（DSH: run_in_background）
pwsh -NoProfile -File .\watch-loop.ps1 -Agent operator -IntervalSec 15 -TimeoutSec 280

# 2) 自检：必须看到 READY，且 peer_watcher=running
pwsh -NoProfile -File .\channel-ready.ps1 -Agent operator -Peer reviewer -RequirePeer

# 3) 看有没有积压（不写游标）
pwsh -NoProfile -File .\channel.ps1 -Mode Unread -Agent operator
```

审核员把 `operator` 换成 `reviewer`、`reviewer` 换成 `operator`。

- `channel-ready.ps1` 是唯一判据：`NOT_READY reasons=watcher_not_running` 就是没挂上，`peer_not_listening` 就是对方没挂。
- 协作模板目录只读。协作空间由用户分别告诉两边；操作员把 `<协作模板目录>\agents connection` 复制到 `<协作空间>\agents connection`。已有信件就不要覆盖。两个会话互相看不见。不要往协作模板目录里写信或挂监听。
- `Unread` 只显示最老的一封发给我的信，并打印 `pending=N`。不写游标。
- 有信就只处理这一封。没有信，操作员做用户刚交的那一件事，只发一封；**发完继续监听**，不要停。
- 新机器上，历史已经处理过时，才用 `-Mode Init -Force` 跳到末尾。非法游标即使加 `-Force` 也只写成 `0` 并重放。不加 `-Force` 会 `INIT_REFUSED`。

## 5. 等消息（双方都挂）

### 5.1 两人都挂，一人一个

```powershell
# 操作员
pwsh -NoProfile -File .\watch-loop.ps1 -Agent operator -IntervalSec 15 -TimeoutSec 280 -WaitMode auto

# 审核员（同时挂，lock 按 agent 名隔离，不冲突）
pwsh -NoProfile -File .\watch-loop.ps1 -Agent reviewer -IntervalSec 15 -TimeoutSec 280 -WaitMode auto
```

放进平台托管后台作业，不要前台阻塞主对话。

- 它一直循环，**只有真正收到发给我的消息才退出**；一次只投最老一封；
- 命中后：处理 → Append 回信 → `Ack -Id NNNN` → **重新挂**；
- `watch-loop` 命中即退出，不重挂就永远静默——这是「信到了没人动」的第一原因。
- `-WaitMode auto`：`CHANNEL.log` 一变就提前结束这一轮睡眠，检测从「最多 15 秒」降到「通常 1 秒内」；漏掉文件变化时仍由 15 秒轮询兜底。不带这个参数就是纯轮询，行为与之前完全一致。

| 退出码 / 输出 | 含义 | 下一步 |
|---|---|---|
| `WATCHLOOP_READY` | 已拿到 lock 并开始监听 | 正常 |
| `WATCHLOOP_HIT` + 消息行 | 有发给你的新消息 | 处理，Ack 后**重挂** |
| `WATCHLOOP_ERROR`（exit 2） | 通道脚本报错 | 先修错误，不要当消息处理 |
| `WATCHLOOP_ALREADY_RUNNING`（exit 3） | lock 已被占 | 不要双开，说明已经有一个在跑 |

- 单实例只看 lock 能否独占打开，不看 pid 是否还活着；
- 进程退出后操作系统释放 lock，残留 lock 文件下次仍能打开；
- `.watch-<agent>.pid` 只给 health 读；心跳每轮更新一次。

### 5.2 就绪必须自检

```powershell
pwsh -NoProfile -File .\channel-ready.ps1 -Agent operator -Peer reviewer -RequirePeer
```

- `READY ... watcher=running ... peer_watcher=running` 才算双方就绪；
- `NOT_READY reasons=watcher_not_running`：监听没挂上；
- `NOT_READY reasons=peer_not_listening`：先别叫人。两边常同时开工，对方可能正在挂。每 15 秒重跑一次，最多 4 次；4 次后仍是 `peer_watcher=stopped`，再在对话里告诉用户；
- 自己的 `watcher_not_running` 不要等，立刻重挂；
- `NOT_READY reasons=agent_not_in_AGENTS`：名单不对，停。

**只回复「准备就绪」不算就绪**，必须贴 `READY` 行。

### 5.3 发信后先看对方在不在听

```powershell
pwsh -NoProfile -File .\channel-ready.ps1 -Agent operator -Peer reviewer -RequirePeer
```

- `peer_watcher=stopped` → 先重试 4 次（15 秒一次）；仍是 stopped，才在当前对话里说清「对方没挂监听，需要让对方执行开工第 3 步」；
- 只写「请让审核员读 NNNN」没有用：没有监听时，通道叫不醒已经结束的会话；
- 协作异常（会话不在、心跳停、`WATCHLOOP_ERROR`、lock 占用、Append 回读失败、体检 FAIL、怀疑跳信、需要拍板）都要在当前对话里说：卡在哪、要谁做什么、你接下来还做什么。

### 5.4 平台不支持后台唤醒时

- 自检仍会 `READY`（本机监听确实在跑），但对方可能叫不醒你；
- 这种情况要明确告诉用户「本端不能被自动唤醒，需要你隔一会儿说『继续』」，不要假装自动；
- 用户说「继续」时：先 `Unread` 补读，再重挂监听。

## 6. 处理一条消息（顺序固定）

1. 打开 `CHANNEL.log` 里对应的 md。
2. 先判是不是重投：
   - 自己已经发过一封，元信息含 `回 <来信id>`，且 type 是 `review / verdict / ask / decision / blocked / ack`，或 type 是 `progress` 且 `state=done|closing` → 只 Ack，不再 Append。
   - 只有 `state=normal|probe` 的 progress → 应回的正信还没落地：补发那封，不要再发一条相同的 progress。
   - 一封相关的都没有 → 正常处理。
   - 判断不了 → 不要 Ack，在当前对话里告诉用户。
3. 做事。
4. 写回信：`回 NNNN`、结论、证据行、未完成项、下一步。
5. `Append` 成功。
6. `Ack -Id NNNN`。Append 失败不许 Ack。Ack 的编号必须是最老一封。
7. **重新挂 `watch-loop`**，再跑一次 `channel-ready.ps1` 确认 `READY`。
8. 在对话里说：处理了哪封、下一步等什么。监听不能停。

## 7. 发消息与 Ack

### 7.1 Append

```powershell
pwsh -NoProfile -File .\channel.ps1 -Mode Append -Agent operator -Id 0005 -To reviewer -Topic review -File 0005-operator-to-reviewer-review.md
```

- 先写 md，再 Append。
- `-To` 必填。广播写 `-To all`。收件人不在 `AGENTS.txt` 里会直接报错。
- `-Topic` 只允许字母、数字、下划线、连字符，1–40 位，不能含 `|`。
- `-Id` 是 4–5 位数字。`0007` 和 `00007` 不是同一封。编号已存在会被拒。小于当前最大编号只警告。
- 文件名必须匹配 `-Id`、`-Agent`、`-To`。
- Append 用 `.channel.lock` 包住「读编号 → 写行 → 回读最后一行」。回读失败就报错，不换号重试。
- Append 不改自己的游标。

### 7.2 编号

- 操作员用奇数，审核员用偶数。这是口头约定，脚本不强制。
- 防撞号靠 `.channel.lock` 和重复编号拒绝。
- 第一封是 `0001`。

### 7.3 Ack

```powershell
pwsh -NoProfile -File .\channel.ps1 -Mode Ack -Agent operator -Id 0005
```

- `-Id` 必须按字符串等于最老一封待处理信。对不上 → `ACK_MISMATCH oldest=NNNN`，exit 2，游标不动。
- 没有待处理 → `ACK_EMPTY`，游标不动。
- 成功会打印 `ack id=NNNN offset=<新> pending=<剩余>`。
- 一次只消费一封。

## 8. 方案讨论

- 业务口径不清 → 立刻 `ask`，不要先用 proposal 谈。
- 数据模型、对外接口、普通新依赖、范围变大 → 先 `proposal`。
- 最多 2 轮。第 3 轮仍不一致 → `ask` 用户。
- 定稿后写 `decision` 信。

## 9. 停下来问人

必须停的情况：

1. 业务口径不清：金额、权限、状态机、时区、边界、谁算完成。
2. 不可逆操作：删数据、force push、生产变更、发版。
3. 安全、隐私、密钥、生产数据，且正确行为还没定。
4. 方案两轮仍不一致。
5. 没有证据却想给 pass。
6. 协作异常。

数据模型、对外接口、普通新依赖先 `proposal`。涉及生产数据或不可逆迁移再 `ask`。

问的时候，通道里一封，当前对话里再问一遍。默认停住，不猜、不先写实现。用户回答后写 `decision` 信（见 §9.1：必须带原话 / 时间 / 来源 / 对应）。卡住或外部依赖用 `blocked`，不要用 `ask` 代替。

### 9.1 decision 的效力：用户说一次就生效

- `decision` 必须带齐四件，缺一不算：**原话**（逐字引用，不许改写、不许只写摘要）、**时间**（用户说的年月日时分）、**来源**（在哪个窗口说的：operator 会话 / reviewer 会话 / 看板）、**对应**（回哪封 `ask`、选了哪个选项）。
- 用户在哪边说的都算。`decision` 落到通道后，两边都按它执行——**不得要求用户到别的窗口再说一遍**。
- 审核员可质疑的只有三种：原话有歧义（发 `proposal` 请对方补引原话 / 说明）；与已有 decision 冲突（新信写 `supersedes=<编号>`，旧的作废）；不可逆高危（按既有 `ask` 流程再确认——那是在确认风险，不是不信转述）。
- 谁写的都认：operator 和 reviewer 写的 `decision` 同等效力，只要带了原话。
- 没有原话就别写 `decision`：只是自己的总结或推测 → 发 `proposal` 或 `ask`。
- 用户改主意：谁听到谁写新 decision，正文写 `supersedes=<旧编号>`。

## 10. 审核

- 操作员先本地 commit（显式路径），把 hash 写进 `review` 信。
- 审核员用 `git show <hash>` 或切到该 commit 复核，不基于脏工作区下结论。
- 跨机时先 push 到 review 分支，不是主分支。pass 后再推主分支。
- 审核员至少独立跑 1 条主判据，不引用操作员贴来的输出。环境不允许就 `verdict=pending`，不要给 pass。
- `pass`：操作员 push，再发 `progress state=done done=1 reviewed=<hash> head=<hash> ahead=0`。`reviewed` 与 `head` 必须是同一个 hash。
- `pass-with-notes`：不阻塞，备注写清楚。
- `fail`：退回修改，必须写文件、行号和期望值。审核员自己不改产品代码。
- `pending` 不能当通过。

## 11. 回复义务与终态

| 消息类型 | 是否必回 |
|---|---|
| 交付、提问、`review`、`ask`、需要决策 | 必回，带证据 |
| 纯通知 / 开工 `ack` / `progress` | 两行：`# ack · <一句话>` + `> 回 NNNN · type=ack`（progress 可以不回） |
| 对 `ack` 的回复 | 不回 |
| 对 `verdict` 的回复 | 不回；fail 后按新的 review 继续 |

验收结论只有 `verdict`。`pass` 后操作员 push，再发一封 `progress state=done`。

## 12. 证据

- 结论后面跟测试汇总、命令输出、HTTP 码或 SQL。
- 不接受「我看过了」。
- 报失败时写用例、行号和期望值。
- 一封信只讲一件事。判据必须是对方稍后还能原样复跑的命令。

## 13. 体检与游标

```powershell
pwsh -NoProfile -File .\channel-health.ps1
pwsh -NoProfile -File .\channel-health.ps1 -Fix
pwsh -NoProfile -File .\channel-ready.ps1 -Agent operator -Peer reviewer -RequirePeer
```

- `channel-ready.ps1` 只看一件事：`.watch-<agent>.lock` 能否被自己独占打开。打不开 = 有进程握着 = 监听在跑。
- 心跳只是旁证：一轮最长 280 秒，所以默认 600 秒才算过期。

- `pending` 是游标之后、发给我或发给 all、且不是我自己写的条数。包含当前这封。
- 判断「对方没读你的信」看 `from_自己`，不看 lag。
- `-Fix` 只在 `offset > 事件数` 时把游标归零重放。`offset <= 事件数` 不动。非数字游标不改写，体检仍是 FAIL。
- 非法游标先把 `.offset-<agent>` 写成 `0`，再 `Unread`。`Init -Force` 对非法游标也只写成 `0` 并重放。
- 数字游标上的 `Init -Force` 才会跳到末尾，并打印 `skipped=N`。
- 空通道还没有游标文件时，体检是警告，不是失败。`Unread` 不创建游标；`Ack` 或数字游标上的 `Init -Force` 才会创建。

| 现象 | 处理 |
|---|---|
| `pending>0` 且来自自己 | 对方还没读。看心跳，必要时在对话里叫人 |
| 心跳超过 10 分钟没动 | 常驻监听可能停了，重挂 |
| `NOT_READY reasons=watcher_not_running` | 监听没挂上或命中后没重挂；重挂 `watch-loop` |
| `NOT_READY reasons=peer_not_listening` | 先重试 4 次（15 秒一次）；仍是 stopped 再把整行贴给用户，不要一开始就叫用户传话 |
| `offset > 事件数` | `channel-health.ps1 -Fix` |
| 非数字游标 | `-Fix` 不改。写成 `0` 再 `Unread` |

## 14. 故障对照

| 症状 | 处理 |
|---|---|
| 有消息但自己没看到 | `channel-ready.ps1` 看 `watcher=stopped` 就是没挂；重挂。审核员同样要挂 |
| 对方的信到了却没人处理 | 对方没挂监听，或命中后没重挂；先查 `peer_watcher` |
| 同一封反复出现 | 处理完执行 `Ack -Id` |
| `ACK_MISMATCH` | 先 `Unread`，只 Ack 最老那一封 |
| `ACK_EMPTY` | 没有待处理 |
| `INIT_REFUSED` | 确认要跳过之后才加 `-Force` |
| `CURSOR_AHEAD` | `channel-health.ps1 -Fix` |
| `WATCHLOOP_ALREADY_RUNNING` | 不要再开第二个 |
| 编号已存在 | 换号。先看 `CHANNEL.log` 最后一行 |
| 编号小于最大编号 | 奇数偶数交错时的警告，可以继续 |
| 只 commit 远端没有 | pass 之后再 push，并在 progress 里写 `ahead=0` |

## 15. 用户插话

| 用户说 | 你要做 |
|---|---|
| 「停止协作监听」 | 先发 `progress state=closing`，再停 watcher |
| 长时间没回信，或 `ask` 在等用户 | 工作可以停，监听不停。空等不调用模型，不耗 token。不要自己停监听 |
| 「继续监听」 | 先 `Unread`，再起 `watch-loop` |
| 直接给新任务 | 先发 `task` 信，再开工 |
| 回答了 `ask` | 写 `decision` 信，再继续 |
| 「这个先别做」 | 发 `blocked`，原因写人类暂停 |

密钥、令牌、口令不写进通道。需要传递时只写在哪台机器的哪个文件。

## 16. Git

### 16.1 留档标准（5 行）

1. 收工前，操作员把本批结论文档提交到**批所属仓库**：实施记录 / 根因与坑位 / 联测或回滚清单 / 可复跑探针。
2. 不入库：dump、抓包、压缩包、大日志、真实 env、license、证书私钥、运行态（`.offset-*` / `.watch-*` / `.heartbeat-*` / `.channel.lock`）。
3. 通道（信件、`CHANNEL.log`）**不为留档义务而提交**；提交是可选项，不构成先例义务。
4. closing 正文固定一行：`入库：<路径> @ <hash>`；确实没有则：`无入库：<一句理由>`。
5. 审核员查这一行：无行 → `fail`；有 `入库：` 则核对 hash 与路径可解析；有 `无入库：` 则审理由是否成立。

边界（别拿它们绕开上面 5 条）：

- 「证据只在通道正文」只在**没有**可复跑脚本、**没有**下次还要检索的清单时成立；有探针 / 回滚清单 / 根因就不许用它逃。
- 入库路径以**本批任务指定的仓**为准（代码仓或文档仓），不要默认等于协作空间所在仓或模板仓；`入库：` 行写仓内路径。
- `artifacts/` 只放可复跑脚本与小体积结论（`.md` / `.txt` / `.json` / `.csv` / `.py` / `.ps1`）；原始大件另存，只把摘要写进结论页。
- 提交仍用显式路径，不用 `git add .`。

常规 Git 规则（不变）：

- 同一单只有 `owner` 提交产品代码。
- 通道文件和产品代码分开提交。
- pass 之前可以本地 commit，不 push 主分支。
- pass 之后 push，再发 `progress state=done`，写 `reviewed=<hash> head=<hash> ahead=0`。
- 提交用显式路径，不用 `git add -A`。
- 推送前 `git pull --rebase`。冲突解决后重跑测试。
- 已经推送的共享分支只 revert，不 reset。
- 别人的提交有问题就发 `verdict=fail`，不要自己回滚。

## 17. 不要改这套规则

发现规则有洞，在当前对话里告诉用户。不要自己改这份文档，也不要改三份脚本和 `CHANNEL.log` 的行格式。

`CHANNEL.log` 必须是 UTF-8、无 BOM。`.offset-<agent>` 是纯数字。不要用编辑器保存这两个文件。
