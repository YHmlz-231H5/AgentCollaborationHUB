# Agent Collaboration Hub

本机多 Agent 协作工具集：双会话通道模板、拍板全屏提醒、只读协作看板（P0 静态快照已可用）。

## 目录

| 路径 | 作用 |
|---|---|
| `collab-template\` | **协作模板目录**（原 `result`）。只读范本：提示词 + `agents connection`。复制通道到真实协作空间后使用。 |
| `remindme\` | 工作机全屏提醒。协作空间出现 `ask` / `blocked` 时打断；不写通道、不 Ack。 |
| `board\` | 协作看板（只读观测台）。P0 为零依赖静态快照，P1 起上 Node/Vite。 |
| `docs\` | 宏观方案（产品设想级）。不含实施记录 / 评审往返。 |

## 怎么开工（最短）

1. 按 `collab-template\提示词-用户.md` 开头的「你先做」启动提醒器并添加协作空间。  
2. 把同文件里「发给操作员 / 审核员」两段贴进两个会话（把协作模板目录改成本机的 `collab-template` 绝对路径）。  
3. 操作员从 `collab-template\agents connection` 复制出本次协作空间并挂监听。

## 文档

- 通道与角色规则：`collab-template\agents connection\多Agent协作机制.md`
- 提醒器规格：`remindme\方案-v2-工作机全屏提醒.md`
- 本地看板（转 DeepSeek 讨论）：`docs\转DeepSeek-本地协作看板.md`
- 本地看板技术草案：`docs\方案-本地协作看板-v1.md`（含 §13 并入提醒器控制台）
- 本地看板审核答复：`docs\评审回复-方案-本地协作看板-v1.1.md`（六问 + 两条红线已定，P0 可开工）
- Harness 整合调研（v2，含同类成品核对）：`docs\调研-多harness第三方整合.md`
- 看板审核与并入建议：`docs\审核-本地协作看板-v1.md`
- 看板实施记录（P0 / P1 后端 / 预览通道）：`docs\实施记录-看板.md`
- 看板送审稿（给 Cursor 复核）：`docs\送审-看板P0-P1.md`（第一轮）、`docs\送审-看板-第二轮.md`（跟进 + 加空间）、`docs\送审-看板-第三轮.md`（SSE + P4）、`docs\送审-看板-开协作.md`（M1 + M2）

## 边界

- 不要往 `collab-template` 里写信或挂监听。  
- `remindme` 与未来看板都是本机个人工具，不随协作空间复制。  
- 实施细则、评审往返、实操副本不进本仓。
