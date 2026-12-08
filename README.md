# Agent Collaboration Hub

本机多 Agent 协作工具集：双会话通道模板、拍板全屏提醒；后续计划做只读协作看板。

## 目录

| 路径 | 作用 |
|---|---|
| `collab-template\` | **协作模板目录**（原 `result`）。只读范本：提示词 + `agents connection`。复制通道到真实协作空间后使用。 |
| `remindme\` | 工作机全屏提醒。协作空间出现 `ask` / `blocked` 时打断；不写通道、不 Ack。 |
| `docs\` | 宏观方案（产品设想级）。不含实施记录 / 评审往返。 |

## 怎么开工（最短）

1. 按 `collab-template\提示词-用户.md` 开头的「你先做」启动提醒器并添加协作空间。  
2. 把同文件里「发给操作员 / 审核员」两段贴进两个会话（把协作模板目录改成本机的 `collab-template` 绝对路径）。  
3. 操作员从 `collab-template\agents connection` 复制出本次协作空间并挂监听。

## 文档

- 通道与角色规则：`collab-template\agents connection\多Agent协作机制.md`
- 提醒器规格：`remindme\方案-v2-工作机全屏提醒.md`
- 本地看板设想：`docs\方案-本地协作看板-v1.md`

## 边界

- 不要往 `collab-template` 里写信或挂监听。  
- `remindme` 与未来看板都是本机个人工具，不随协作空间复制。  
- 实施细则、评审往返、实操副本不进本仓。
