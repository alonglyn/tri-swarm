# TriSwarm — AGY 三模型协同交付工作流与 macOS 顶栏插件

基于 **Antigravity (AGY) 原生 `/swarm`** 构建的三模型协同交付仓库，将「**Gemini 主控与文案顾问 + 独立方案与前端审美 + 后端主力与双轮代码审查**」的协作模式封装为可直接安装的 AGY 插件与 macOS 原生顶栏状态面板，并支持**多会话并发隔离**与**三档固定配置**。

## 固定三档方案（默认最高档，需手动切换）

所有模型、引擎与推理深度均由 `config/tiers.json` 与 `~/.config/tri-swarm/config.json` 固定管理，**绝不写死在提示词中**：

| 档位 | 主控 (Coordinator) | 独立方案与前端 | 后端主力 | 代码审查门禁 | 前置要求 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **最高档 (`max`，默认)** | `gemini-4-neon-high` | `claude-opus-5-5-high` (UI: `Claude`) | `gpt-6.2-astra` (`xhigh`) | `gpt-6.2-sol` (`xhigh`) | 本机 Codex CLI + AGY Claude 额度 |
| **中档 (`mid`)** | `gemini-4-neon-high` | `gemini-4-carbon-high` (UI: `Claude`) | `gpt-6.2-sol` (`xhigh`) | `gpt-6.2-sol` (`xhigh`) | 本机 Codex CLI |
| **最低档 (`low`)** | `gemini-4-neon-high` | `gemini-4-neon-high` (UI: `Claude`) | `deepseek-v4.1-flash` (`DSH`) | `deepseek-v4.1-flash` (`DSH`) | 本机 DSH (`DeepSeek Harness`) |

> 当处于最高档且 AGY 订阅中的 Claude 额度耗尽时，`/tri-swarm` 会暂停提示，由你手动切换至中档或最低档，不会擅自静默降级。

---

## 协同全链路

```text
[1. 需求理解] ──▶ [2. 双独立方案 & 拍板]
                        │
                        ▼
[3. 前端设计与文案交互打磨]
                        │
                        ▼
[4. 接口定死 · 前后端并行开发 (codex-worker / dsh-worker)]
                        │
                        ▼
[5. 强制只读代码审查 (codex-review 两级严重度 · 最多 2 轮)]
                        │
                        ▼
[6. 端到端核实与交付]
```

---

## 多会话并发隔离机制

- 每个 `/tri-swarm` 会话独立持久化在 `~/.tri-swarm/sessions/<sessionId>.json`（配合独立文件锁），彻底避免多会话互相覆盖进度或熄灭彼此的模型状态灯。
- AGY 生命周期 Hooks 按 `conversationId` 与工作目录精准路由到所属会话；CLI 通过 `--session <sessionId>`（或环境变量 `TRI_SWARM_SESSION`）绑定当前会话。
- 常用多会话管理命令：

```bash
tri-swarm-state list            # 查看所有活跃与近期会话
tri-swarm-state list --active-only
tri-swarm-state prune           # 清理已完成的会话（保留运行中会话）
tri-swarm-state delete <id>     # 删除指定会话
```

---

## 仓库结构

- `config/tiers.json`：最高档 / 中档 / 最低档固定模型配置
- `bin/`：
  - `tri-swarm-ctl`：档位查看/手动切换、Codex/DSH 依赖与额度预检、角色解析
  - `tri-swarm-state`：按会话隔离管理 `~/.tri-swarm/sessions/<id>.json` 工作流进度与状态
  - `codex-worker`：后端派活器（高/中档走 Codex `workspace-write`，最低档自动走 DSH `workspace-write`）
  - `codex-review`：两级严重度、两轮上限只读审查门禁（高/中档走 Codex，最低档自动走 DSH）
  - `dsh-worker`：DSH (`DeepSeek Harness`) 调度器（最低档底层后端/审查执行引擎）
- `plugin/tri-swarm/`：AGY 插件包（含 `/tri-swarm` Skill 与按会话路由的生命周期遥测 Hooks）
- `.agents/plugins.json`：在本仓库内打开 AGY 时自动发现 `plugin/tri-swarm`
- `macos/TriSwarmBar/`：原生 SwiftUI + AppKit 常驻顶栏插件与右上角精简悬浮面板（支持多会话切换与三档显示）
- `scripts/`：`build-macos.sh`、`install.sh`、`uninstall.sh`、`setup-local-codesign.sh`（可选本机自签名证书）、`test.sh`

---

## 快速安装与使用

### 1. 一键安装（插件 + CLI + macOS 顶栏应用）

```bash
bash scripts/install.sh
```

安装完成后启动常驻顶栏应用：

```bash
open ~/Applications/TriSwarmBar.app
```

> 请确保 `~/.local/bin` 在你的 `PATH` 中，以便主控可直接调用 `tri-swarm-ctl`、`tri-swarm-state`、`codex-worker`、`codex-review`、`dsh-worker`。
>
> **可选：固定本地代码签名（避免重编后反复重新授予「辅助功能」权限）**
> ```bash
> bash scripts/setup-local-codesign.sh   # 一次性在本机钥匙串生成自签名代码签名证书
> bash scripts/build-macos.sh && bash scripts/install.sh
> ```
> 若钥匙串已有 `Apple Development` / `Developer ID Application` 证书或设置了 `TRI_SWARM_CODESIGN_IDENTITY`，`build-macos.sh` 会自动优先使用；否则自动使用 `TriSwarm Local CodeSign` 或回退到 `--sign -`。

### 2. 手动切换档位

可通过顶栏 `TriSwarmBar` 面板直接点击 **最高档 / 中档 / 最低档**，或使用 CLI：

```bash
tri-swarm-ctl show           # 查看当前档位、模型映射与 Codex/DSH 状态
tri-swarm-ctl tier set mid   # 手动切换至中档
tri-swarm-ctl tier set low   # 手动切换至最低档 (DSH DeepSeek V4.1 Flash)
tri-swarm-ctl tier set max   # 手动切换回最高档
```

### 3. 在 AGY 中调用

在 Antigravity 中直接输入 `/tri-swarm <你的需求>` 启动协同交付。可同时在多个窗口或工作区中并发开启多个 `/tri-swarm` 会话。

### 4. macOS 顶栏插件（`TriSwarmBar`）

- **默认精简模式悬浮窗**：启动后默认悬浮于屏幕右上角，顶部实时点亮「方案 → 设计 → 开发 → 审查 → 交付」流程节点，下方实时点亮当前工作的模型图标（高/中档显示 **Gemini / Claude / GPT**；最低档显示 **Gemini / Claude / DeepSeek**）；多会话时顶部显示 `‹ 1/2 ›` 切换胶囊。
- **展开完整面板**：点击菜单栏图标可查看所有活跃与近期会话列表、切换或钉住目标会话、查看 6 阶段明细、三模型卡片、最近动态、手动切换三档，也可点击「演示预览」直观体验多会话并发点亮效果。

### 5. 运行测试套件

```bash
bash scripts/test.sh
```

---

## License

[MIT](./LICENSE) © 2026 alonglyn
