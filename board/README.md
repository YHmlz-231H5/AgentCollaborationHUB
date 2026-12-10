# 协作看板（board）

> 状态：**P0 快照 + P1 前端/后端 + P2 配置面 + P3 预览通道 已完成**。
> 依据：[方案 §13](../docs/方案-本地协作看板-v1.md) 与 [审核答复](../docs/评审回复-方案-本地协作看板-v1.1.md)。
> 硬约束：**通道只读**——本目录任何代码都不写协作空间；可写的只有 `board/out/`（gitignore）与 `remindme/settings.json`（唯一事实源）。

## 技术栈

- 后端：`node:http` 零依赖（`server/server.mjs`），只绑 127.0.0.1；变更用 SSE 推送，前端 60 秒轮询兜底
- 前端：Vite + React + TypeScript（`web/`），样式用 CSS 变量，不引 UI 框架
- 解析：`tools/snapshot.mjs` 一份实现，快照与服务共用

## 跑起来

```powershell
# 0) 首次：装依赖、构建前端
cd board
npm install
npm run build          # 产物进 board/web/dist（gitignore）

# 1) 起服务（前端 + API 同一个端口）
npm run serve          # = node server/server.mjs --port 8787
#   浏览器打开 http://127.0.0.1:8787

# 2) 前端开发（热更新；/api 由 vite 代理到 8787）
npm run dev            # http://127.0.0.1:5173

# 3) 一次性静态快照（零依赖，不依赖服务）
node tools/snapshot.mjs "D:\某个协作空间" --out out/demo

# 4) 验收
node tools/server-acceptance.mjs      # 16 条
pwsh -NoProfile -File tools/acceptance.ps1   # 11 条
```

> 没有 `dist/` 时服务会退回 `web/legacy.html`（原生过渡页），功能可用但没有 React 交互。

## 开一轮协作（M1）

顶栏「开一轮协作」一步做完：选/建协作空间 → 写任务 → 生成两段已填好的开场话 → 一键复制。

| 步骤 | 服务端 | 说明 |
|---|---|---|
| 探测模板目录 | `GET /api/kickoff/defaults` | 默认 `board/../collab-template`，也接受 `--template` 或请求里手填 |
| 建空间 + 脚手架 | `POST /api/kickoff/prepare` | 只复制脚本/AGENTS/CHANNEL/机制文档/_templates/.gitignore/.gitattributes；**不复制** `.offset-*` / `.watch-*` / `.heartbeat-*` / `.channel.lock` |
| 生成话术 | `POST /api/kickoff/render` | 模板在 `board/templates/kickoff-*.txt`，占位全部由 UI 填实，无残留 |
| 加入监听 | 复用 `PUT /api/remindme/settings` | 同一事实源；非法路径仍 400 |

守卫：空间不能是模板目录/其子目录、不能是 `remindme/`、不能在 `board/` 里、不能是盘根、必须是绝对路径。

基线语义（不弹历史）：先加入监听再让 Agent 发 `ask`；中途才加的空间，历史信不会弹——UI 上有一句话写清。
## 提醒器状态与一键启动

看板与提醒器是两个进程：看板负责看与配置，提醒器负责全屏打断。

- 提醒器每 5 秒写一次 `remindme/alive`（心跳），看板据此判断在不在跑（15 秒阈值）；
- 顶栏显示「提醒器运行中 / 未运行」，未运行时带一个 **启动** 按钮；
- 启动 = 服务端 spawn `pwsh -NoProfile -STA -WindowStyle Hidden -File remindme/remindme.ps1`，随后等 12 秒心跳；
- 已在跑（心跳新鲜）时不会重复启动，直接返回 `already:true`；
- 启动接口要 token，命令写死、不接受任何用户输入（只传固定脚本路径）。

> Windows 上 Node 的 `detached: true` 会让 pwsh 子进程起不来（实测四种组合只有不分离可用），所以这里不分离、只 `unref()`。
## 接口（全部只绑 127.0.0.1）

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/` | 构建产物（缺失时回退过渡页） |
| GET | `/assets/<文件名>` | 构建资源；只允许 `[A-Za-z0-9._-]`，禁止穿越 |
| GET | `/api/session` | 一次性 token（写操作放 `x-hub-token`） |
| GET | `/api/events` | **SSE**：CHANNEL.log / settings / state 一变就推 `dirty`；25 秒心跳 |
| GET | `/api/spaces` | 空间列表 + 状态/条数/时长/最近活动 |
| GET | `/api/space?p=` | 单空间时间线 + 信件正文（必须在 settings.spaces 白名单内） |
| GET | `/api/remindme/settings` | 配置 + revision |
| PUT | `/api/remindme/settings` | 校验 + revision/409 + 原子写 + .bak |
| POST | `/api/remindme/settings/revert` | 用 .bak 回滚 |
| POST | `/api/spaces/scan` | 在给定根目录下 4 层内找协作空间（与 remindme 同口径） |
| GET | `/api/kickoff/defaults` | 探测协作模板目录（缺 `提示词-操作员.md` 时 `valid=false`） |
| POST | `/api/kickoff/prepare` | 建空间目录 + 复制通道脚手架（跳过锁/游标/心跳；已有信件则 409） |
| POST | `/api/kickoff/render` | 生成两段开场话（填实模板目录/空间/任务/代码目录） |
| POST | `/api/remindme/preview` | 递增 seq 写 ctl.json，等提醒器回执（8s 超时） |
| GET | `/api/remindme/state` | 只给汇总（已提醒/基线计数 + 最近 10 条） |
| GET | `/api/remindme/health` | 提醒器心跳（`remindme/alive` 15 秒内算在跑） |
| POST | `/api/remindme/start` | 一键启动提醒器（已在跑则返回 `already:true`；要 token） |

写接口三件防护：仅 127.0.0.1、Host/Origin 校验、`x-hub-token`。没有任意路径读文件的端点。

## 解析口径（必须与通道/提醒器一致）

- 只认**完整索引行**：末行不以 `xxx.md` 结尾就丢掉；`#` 开头忽略。
- 索引行必须 5 段（`时间 | 编号 | 从→到 | 主题 | 文件名`），编号 4–5 位，方向 U+2192。
- `type` / 标题 / 问题摘要取信件 md 前 100 行，与 `remindme/lib/detect.ps1` 同规则。
- 键 = 协作空间绝对路径 + 编号。

## 目录

```text
board/
  package.json               # scripts: dev / build / serve / test:api
  vite.config.ts             # root=web，dev 代理 /api -> 8787
  tsconfig.json
  server/server.mjs          # 零依赖 HTTP：只读 API + 配置 API + 预览 + 托管 dist
  web/
    index.html               # Vite 入口
    src/App.tsx              # 三栏：空间 / 时间线 / 信件
    src/api.ts               # 带 token 的 fetch 封装
    src/components/SettingsPanel.tsx
    src/styles.css           # CSS 变量，深色默认
    legacy.html              # 未构建时的兜底过渡页
    dist/                    # 构建产物（gitignore）
  tools/snapshot.mjs         # 快照生成器（零依赖，服务复用其 buildSpace）
  tools/acceptance.ps1       # P0 验收 11 条
  tools/server-acceptance.mjs# API 验收 35 条
  out/                       # 快照与日志（gitignore）
```

## 尚未做

- 服务端弹目录选择器回填路径（现在靠粘贴 + 扫描；评审认为够用）。
- P4：视觉打磨。

## 边界

- 不 Ack、不 Append、不碰 `.offset-*` / `.channel.lock` / `.heartbeat-*`。
- 不启动/停止任何 Agent，不挂 `watch-loop`，不代发信。
- `autoStart` 看板只读展示，开关仍走托盘菜单（要写 Startup 快捷方式）。
- `board/` 不得存 `spaces` / 响铃参数；那些只在 `remindme/settings.json`。
