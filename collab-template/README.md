# 协作模板目录（collab-template）

把**本文件夹**的绝对路径当作「协作模板目录」发给两个新会话，并说明谁是操作员、谁是审核员，再加上各自的任务。不要把提示词全文再贴一遍。

本目录是只读范本。提醒器在仓库根的 `remindme\`（与本目录同级），不要到本目录里找。

| 文件 | 谁读 |
|---|---|
| `提示词-操作员.md` | 操作员 |
| `提示词-审核员.md` | 审核员 |
| `agents connection\多Agent协作机制.md` | 双方遵守的规则 |
| `agents connection\_templates\信件模板.md` | 写信时照抄结构 |
| `agents connection\channel.ps1` | 读信、发信、确认已读 |
| `agents connection\watch-loop.ps1` | 常驻监听（**双方都要挂**） |
| `agents connection\channel-ready.ps1` | 开工自检：监听是否真挂着、对方是否也在听 |
| `agents connection\channel-health.ps1` | 通道体检（游标、pending、心跳） |

`AGENTS.txt` 只有 `operator` 和 `reviewer`。操作员奇数编号，审核员偶数编号。一次只处理最老的一封。没有 `verdict=pass` 不 push。

## 就绪的判据

不是「回复准备就绪」，而是这一行：

```text
READY me=operator watcher=running hb=3s peer=reviewer peer_watcher=running peer_hb=2s pending=unknown offset=none total=0
```

判断就绪只看 `READY`、`watcher=running`、`peer_watcher=running`，不要拿 `pending` 数字做判据：还没 Ack 过时它是 `pending=unknown offset=none`。

拿到 `NOT_READY` 就按 `reasons=` 修：`watcher_not_running` **不要等**，立刻重挂；`peer_not_listening` **先别叫人**——每 15 秒重跑一次，最多 4 次，4 次后仍是 `peer_watcher=stopped` 再把整行贴给用户；`agent_not_in_AGENTS` 停。

## 常见的两个坑

1. **只挂一边**：另一边收不到，还得人传话。两份提示词都要求挂。
2. **命中后不重挂**：`watch-loop` 收到一封就退出。处理完必须再挂一次，否则从此静默。

## 怎么开工

发给两个会话的话写在 `提示词-用户.md`。本文件夹就是协作模板目录，只读。协作空间是另一个目录，由操作员按提示词建好通道。审核员不建第二套。

**用户侧的提醒器**（个人工具，建议协作时开着）在仓库的 `remindme\`，负责在出现 `ask`/`blocked` 时全屏叫人。协作前怎么启动、怎么加空间，见 `提示词-用户.md` 开头的「你先做」。

## 开一轮协作（推荐入口）

仓库根的 `board\` 起了服务后（`cd board; npm run serve` → http://127.0.0.1:8787），点「开一轮协作」：填/建协作空间、写任务，它会复制通道脚手架（按需）、把空间写进提醒器配置、并生成**已填好路径与任务**的两段开场话，一键复制贴进两个会话即可。

本目录仍是只读范本：看板只读它，不会往这里写信或挂监听。
