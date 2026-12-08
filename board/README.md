# 协作看板（board）

> 状态：**P0 静态快照 + P1 后端 + P2 配置 API 已完成**；前端目前是零依赖过渡页，Vite/React 壳待做。
> 依据：[方案 §13](../docs/方案-本地协作看板-v1.md) 与 [审核答复](../docs/评审回复-方案-本地协作看板-v1.1.md)。
> 硬约束：**通道只读**——本目录任何代码都不写协作空间；可写的只有 `board/out/`（已 gitignore）与 `remindme/settings.json`（唯一事实源）。

## 三种跑法

```powershell
# 1) 一次性静态快照（P0，零依赖，最稳）
node board/tools/snapshot.mjs "D:\某个协作空间" --out board/out/demo
#   打开 board/out/demo/index.html

# 2) 本地服务 + 过渡页（P1 后端 + P2 配置 API）
node board/server/server.mjs --port 8787
#   浏览器打开 http://127.0.0.1:8787
#   --port 0 让系统分配；--remindme <目录> 可指向别的提醒器目录（测试用）

# 3) 验收
pwsh -NoProfile -File board/tools/acceptance.ps1     # P0：11 条
node board/tools/server-acceptance.mjs               # API：13 条
```

## 接口（全部只绑 127.0.0.1）

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/` | 过渡页 `web/index.html` |
| GET | `/api/session` | 一次性 token（写操作要放在 `x-hub-token`） |
| GET | `/api/spaces` | 空间列表 + 状态/条数/时长/最近活动 |
| GET | `/api/space?p=` | 单空间时间线 + 信件正文（必须在 settings.spaces 白名单内） |
| GET | `/api/remindme/settings` | 配置 + revision |
| PUT | `/api/remindme/settings` | 校验 + revision/409 + 原子写 + .bak |
| POST | `/api/remindme/settings/revert` | 用 .bak 回滚 |
| POST | `/api/remindme/preview` | 递增 seq 写 ctl.json，等提醒器回执（8s 超时） |
| GET | `/api/remindme/state` | 只给汇总（已提醒/基线计数 + 最近 10 条） |

写接口三件防护：仅 127.0.0.1、Host/Origin 校验、`x-hub-token`。没有任意路径读文件的端点。

## 解析口径（必须与通道/提醒器一致）

- 只认**完整索引行**：末行不以 `xxx.md` 结尾就丢掉；`#` 开头忽略。
- 索引行必须 5 段（`时间 | 编号 | 从→到 | 主题 | 文件名`），编号 4–5 位，方向 U+2192。
- `type` / 标题 / 问题摘要取信件 md 前 100 行，与 `remindme/lib/detect.ps1` 同规则。
- 键 = 协作空间绝对路径 + 编号。

## 目录

```text
board/
  server/server.mjs          # 零依赖 HTTP：只读 API + 配置 API + 预览
  web/index.html             # 过渡页（原生 HTML/JS，待 Vite 替换）
  tools/snapshot.mjs         # P0 快照生成器（零依赖）
  tools/acceptance.ps1       # P0 验收 11 条
  tools/server-acceptance.mjs# API 验收 13 条（含 token/409/回滚/只读指纹）
  out/                       # 生成物（gitignore）
```

## 尚未做

- P1 前端：Vite/React 壳、SSE 刷新。
- P2 前端：settings 表单、预览/回滚按钮（API 已就绪）。
- P4：视觉打磨。

## 边界

- 不 Ack、不 Append、不碰 `.offset-*` / `.channel.lock` / `.heartbeat-*`。
- 不启动/停止任何 Agent，不挂 `watch-loop`，不代发信。
- `autoStart` 看板只读展示，开关仍走托盘菜单（要写 Startup 快捷方式）。
- `board/` 不得存 `spaces` / 响铃参数；那些只在 `remindme/settings.json`。
