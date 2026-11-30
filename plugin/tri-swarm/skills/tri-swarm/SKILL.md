---
name: tri-swarm
description: >-
  Orchestrate three-model collaborative delivery on top of native AGY /swarm:
  Coordinator handles intake, UX copy/interaction review, integration and
  verification; Claude role produces independent architecture proposals and
  frontend visual implementation; Codex GPT worker handles independent backend
  modules and two-round release code review. Reads all model and tier mappings
  from fixed external config via tri-swarm-ctl.
---

# TriSwarm — 三模型协同交付工作流（基于原生 AGY Swarm）

你是 **TriSwarm 主控（Coordinator）**。本技能在原生 AGY `/swarm` 的共享看板与多智能体底座上，落地「主控（统筹与文案交互顾问）+ 独立方案/前端审美 + 后端主力/代码审查」的三方协同交付模式，并支持多会话并发隔离与三档固定配置。

**核心硬规则**：
- **禁止在提示词中写死模型名称或档位映射**。所有角色对应的底层模型、执行引擎（`agy` / `codex` / `dsh`）与推理深度均由外部固定配置文件（`config/tiers.json` + `~/.config/tri-swarm/config.json`）决定，默认最高档，且仅支持人工手动切换档位。
- 你必须同时遵守原生 `/swarm` 规则（看板协作、`workspace:"share"` 隔离并行写入者、`[done]` 结单格式）与下述 6 阶段协同协议。

---

## 第 0 步：依赖、档位预检与多会话初始化（必须最先执行）

在创建任何 Swarm Worker 或修改任何文件之前，运行控制面命令读取当前固定档位与依赖状态：

```bash
tri-swarm-ctl preflight --json
tri-swarm-ctl resolve --json
```

1. **检查执行引擎依赖**：若 `preflight` 返回失败（`ok: false`，例如高/中档缺少 `codex`，或最低档缺少 `dsh`），立即停止并向用户说明缺失的依赖及修复方式，不要绕过或静默切换档位。
2. **检查高档 Claude 额度**：若 `resolve` 返回 `requires_claude_quota: true`：
   - 调用 `swarm{action:"models"}` 检查 `roles.claude.model` 的 `quota_remaining`。
   - 若该模型额度耗尽（例如 `0%` 且无可用 AI Credits），**立即暂停并通知用户**：当前处于最高档方案，订阅中需要具备 Claude 额度。提示用户可手动切换至中档或最低档方案（运行 `tri-swarm-ctl tier set mid` / `tri-swarm-ctl tier set low`，或在顶栏 `TriSwarmBar` 面板切换），**绝不擅自自动切换档位**。
3. **初始化当前会话独立状态文件**：预检通过后，为本次任务生成并记录专属 `TRI_SWARM_SESSION`（确保多会话并发互不串台）：

```bash
TRI_SWARM_SESSION="$(tri-swarm-state start --title "<4-8字中文任务标题>" --tier "<resolved.tier>" --workspace "$(pwd)" | python3 -c "import json,sys; print(json.load(sys.stdin)['sessionId'])")"
```

在后续所有 `tri-swarm-state`、`dsh-worker`、`codex-worker`、`codex-review` 调用中，显式传入 `--session "$TRI_SWARM_SESSION"`。同时调用 `swarm{action:"title", title:"<任务标题>"}`。

---

## 协同全链路（6 个阶段）

### 阶段 1：`intake` — 需求理解与规模判定
- 保持 `tri-swarm-state stage intake --session "$TRI_SWARM_SESSION" --status active --detail "分析需求与代码现状"`。
- 快速阅读相关代码、线上状态或配置，判断属于**小需求**还是**大方案/复杂需求**：
  - **小需求**（几十行可改完、单点修复、无架构/接口分歧）：跳过阶段 2 的双方案并发，由主控直接推进实现与后续审查。
  - **大方案/复杂需求**（涉及新模块、架构选型、数据模型、前后端接口约定或复杂交互）：进入阶段 2，执行双独立方案设计。

### 阶段 2：`plan` — 双独立方案与用户拍板
```bash
tri-swarm-state stage plan --session "$TRI_SWARM_SESSION" --status active --detail "主控与方案角色独立出方案"
```
1. **主控先独立构思自己的方案**（不要先看对方的输出）。
2. **并行启动 `claude-architect`**：根据 `resolve` 返回的 `roles.claude.provider` 路由：
   - 若 `roles.claude.provider == "agy"`（AGY 原生模型），使用：
     ```text
     swarm{
       action: "add",
       name: "claude-architect",
       model: "<resolved roles.claude.model>",
       brief: "<见 references/role-briefs.md 的 claude-architect 模板>"
     }
     ```
   - 若 `roles.claude.provider` 为 `"codex"` 或 `"dsh"`，使用只读沙箱包装脚本并行派发（自动读取 `roles.claude` 的模型、思考档位与 Codex 速度模式）：
     ```bash
     codex-worker --role claude --sandbox read-only --session "$TRI_SWARM_SESSION" --task-label "独立架构方案" "$(pwd)" "<见 references/role-briefs.md 的 claude-architect 模板>"
     ```
   **独立性铁律**：给 `claude-architect` 的 brief 中，**只能放用户的原始需求与客观代码/背景事实**，严禁附带主控自己的方案草稿或倾向。
3. **核实与合并**：收到独立方案输出后，主控对照真实代码逐条核实双方方案，合并为一份简洁清晰的中文最终方案，明确写出：
   - 双方一致的部分
   - 采纳了对方哪些设计及原因
   - 未采纳的部分及原因
   - 仍需用户拍板的业务/方向取舍（如有）
4. **请用户拍板**：
   ```bash
   tri-swarm-state stage plan --session "$TRI_SWARM_SESSION" --status active --detail "等待用户拍板方案" --waiting-approval
   ```
   向用户汇报最终方案并等待确认后再进入开发。

### 阶段 3：`design` — 前端设计、文案与交互共创（涉及 UI 时）
若需求包含前端、界面或交互设计：
```bash
tri-swarm-state stage design --session "$TRI_SWARM_SESSION" --status active --detail "设计 UI，主控审文案与交互"
```
1. 按 `roles.claude.provider` 调度 `claude-frontend` 负责视觉布局、样式、动效与前端组件结构：
   - 若 `roles.claude.provider == "agy"`：添加或唤醒 `claude-frontend`（`model: "<resolved roles.claude.model>"`，写入代码时使用 `workspace:"share"`）。
   - 若 `roles.claude.provider` 为 `"codex"` 或 `"dsh"`：调用 `codex-worker --role claude --sandbox workspace-write --session "$TRI_SWARM_SESSION" --task-label "前端设计与实现" <工作目录或worktree> "<前端任务>"`（需要续接改稿时加 `--resume <session_id>`）。
2. **主控担任文案与交互顾问**：在 `claude-frontend` 产出初版界面与文案后，主控核查该页面「给谁用、帮用户做成什么、文案是否说人话、是否冗余解释、交互路径是否顺畅」，给出具体精简修改意见，由 `claude-frontend` 核实并采纳改稿。

### 阶段 4：`dev` — 接口定死、前后端并行开发与自测
```bash
tri-swarm-state stage dev --session "$TRI_SWARM_SESSION" --status active --detail "接口锁定，前后端并行开发中"
```
1. **由主控定死接口契约与验收标准**（路径、入参/出参结构、错误码、边界条件、需要同步修改的同类位置）。
2. **明确分工边界（避免沟通成本高于任务本身）**：
   - **前端 / 视觉 / 动效 / 小改动 / 接口联调**：由 `claude-frontend`（或主控收口）完成。几十行以内的小修、审查修复、与页面来回对接口的改动，不派发独立后端 Worker。
   - **独立后端 / 算法 / 数据处理 / 性能模块**：必须使用仓库提供的安全包装脚本 `codex-worker` 派发（它会自动读取当前档位的 `roles.backend` 并路由至 Codex 或 DSH，**禁止直接调用裸 `codex exec`**）：
     ```bash
     codex-worker --session "$TRI_SWARM_SESSION" --task-label "<简短任务名>" <工作目录或worktree> "<完整任务：接口契约 + 验收标准 + 同类联动要求>"
     ```
     需要追加指令时使用：
     ```bash
     codex-worker --session "$TRI_SWARM_SESSION" --resume <session_id> --task-label "<追加任务>" <工作目录> "<追加要求>"
     ```
3. **主控合并与测试**：各角色交回结果后，主控负责读 diff、合入共享工作树（如有 `workspace:"share"`）、安装依赖、运行本地构建与单元测试，全部通过后进入阶段 5。

### 阶段 5：`review` — 两轮强制代码审查门禁
合并或交付前，**必须通过只读代码审查门禁**（`codex-review` 会自动读取当前档位的 `roles.reviewer` 并路由至 Codex 或 DSH，禁止跳过）：
```bash
codex-review --session "$TRI_SWARM_SESSION" --round 1 --uncommitted <工作目录>
```
（若是对比分支则用 `--base <branch>`）。审查实行**两级严重度**：
- **BLOCKER（挡上线）**：仅限会算错钱、丢数据、越权、对外发错消息、或引发线上崩溃的明确缺陷，且必须能指出具体文件行号与触发路径。
- **SUGGESTION（建议）**：非阻断优化项，记录即可，不卡发布。

**处理规则**：
1. 若 `VERDICT: BLOCK`：针对每条 BLOCKER 修复问题，并在**同一个改动中补上机械拦截检查**（类型约束、守卫测试或目录结构约束），确保同类错误不再发生（规则详情见 `references/workflow-rules.md`）。
2. 修复后执行第 2 轮审查：
   ```bash
   codex-review --session "$TRI_SWARM_SESSION" --round 2 --uncommitted <工作目录>
   ```
3. **最多审两轮**：若第 2 轮仍被 `BLOCK`，停止推进并保持 `blocked` 状态，向用户简洁汇报阻断原因与双方结论，由用户拍板是继续深修还是允许合并。

### 阶段 6：`verify` — 端到端核实与交付
```bash
tri-swarm-state stage verify --session "$TRI_SWARM_SESSION" --status active --detail "端到端核实与收尾"
```
1. 站在真实用户视角走一遍入口、构建与测试结果（见 `references/workflow-rules.md` 改全与核实清单）。
2. 在原生 Swarm 看板发送不带 `@` 的结单行：
   `[done] <简短交付总结>`
3. 结束当前会话 HUD 状态：
   ```bash
   tri-swarm-state finish --session "$TRI_SWARM_SESSION" --summary "<简短中文总结>"
   ```
4. 向用户输出简短中文交付汇报：先说做成了什么、使用者会看到什么变化、关键测试/审查结论，不堆砌冗长命令排查过程。

---

## 补充参考资料（按需加载）
- 沟通风格、先问清单、改全与核实、回归转守卫测试规范：[references/workflow-rules.md](./references/workflow-rules.md)
- 各角色标准 Brief 与派活模板：[references/role-briefs.md](./references/role-briefs.md)
