import AppKit
import SwiftUI

private struct MiddleHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

struct PopoverPanelView: View {
    @ObservedObject var store: StateStore
    let onSnapHUD: () -> Void
    let onQuit: () -> Void

    @State private var editingBrand: ModelBrand? = nil
    @State private var middleHeight: CGFloat = 460

    private var session: SwarmState {
        store.displayedSession
    }

    private var statusColor: Color {
        switch session.status {
        case .idle: return .secondary
        case .running: return Color(red: 0.16, green: 0.80, blue: 0.56)
        case .waitingApproval: return Color(red: 0.96, green: 0.68, blue: 0.22)
        case .blocked: return Color(red: 0.95, green: 0.35, blue: 0.35)
        case .completed: return Color(red: 0.32, green: 0.68, blue: 1.0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(session.status == .idle ? "TriSwarm 三模型协同" : session.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)

                        Text(session.status.badgeLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(statusColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(statusColor.opacity(0.15)))

                        if store.activeSessionCount > 1 {
                            Text("\(store.activeSessionCount) 会话并发")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color(red: 0.25, green: 0.72, blue: 1.0))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color(red: 0.25, green: 0.72, blue: 1.0).opacity(0.14)))
                        }
                    }

                    ElapsedDurationText(
                        startedAt: session.startedAt,
                        updatedAt: session.updatedAt,
                        status: session.status,
                        tierLabel: store.activeTier.label,
                        isPopoverVisible: store.isPopoverVisible,
                        refreshSeconds: store.refreshInterval.rawValue
                    )
                }

                Spacer()

                if !store.sessions.isEmpty {
                    Button(action: { store.openInAGY(session) }) {
                        Label("跳转", systemImage: "arrow.up.forward.app")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("跳转到当前选中会话对应的 AGY 对话")
                }

                Button(action: { store.toggleDemoMode() }) {
                    Label(store.isDemoRunning ? "停止" : "演示", systemImage: store.isDemoRunning ? "stop.fill" : "play.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(store.isDemoRunning ? "停止演示预览" : "演示多会话协同效果")
            }

            if let hint = store.navigationHint {
                HStack(spacing: 8) {
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.orange)
                    Spacer(minLength: 4)
                    if store.needsAccessibilityPermission {
                        Button("去授权") {
                            store.openAccessibilitySettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.orange.opacity(0.12)))
            }

            // Single-pass measured scrollable middle sections when screen height is constrained
            let maxMiddleHeight = max(200, store.maxPopoverHeight - 118)
            ScrollView(.vertical, showsIndicators: middleHeight > maxMiddleHeight) {
                middleSections
                    .padding(.trailing, middleHeight > maxMiddleHeight ? 4 : 0)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: MiddleHeightKey.self, value: geo.size.height)
                        }
                    )
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(middleHeight, 120), maxMiddleHeight))
            .onPreferenceChange(MiddleHeightKey.self) { measured in
                if abs(measured - middleHeight) > 1 {
                    middleHeight = measured
                }
            }

            Divider()

            // Footer actions
            HStack {
                Button("悬浮窗归位", action: onSnapHUD)
                    .buttonStyle(.link)
                    .font(.system(size: 11))

                Spacer()

                Button("清空全部") { store.resetState() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button("退出", action: onQuit)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 390)
        .frame(maxHeight: store.maxPopoverHeight)
    }

    @ViewBuilder
    private var middleSections: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Multi-session switcher list with archive filter & keyword search
            if !store.sessions.isEmpty {
                let visibleList = store.filteredSessions
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Picker("会话过滤", selection: $store.sessionFilter) {
                            Text("未归档 (\(store.unarchivedSessions.count))").tag(SessionFilter.unarchived)
                            Text("仅看归档 (\(store.archivedSessions.count))").tag(SessionFilter.archivedOnly)
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.mini)
                        .frame(maxWidth: 190)

                        Spacer()

                        if store.selectedSessionId != nil {
                            Button("自动跟随") {
                                store.selectSession(nil)
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                        }

                        if store.hasCompletedSessions {
                            Button("清理已完成") {
                                store.pruneCompletedSessions()
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                        }
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField("搜索会话关键词（标题 / 工作区 / 阶段）", text: $store.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                        if !store.searchQuery.isEmpty {
                            Button {
                                store.searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))

                    if visibleList.isEmpty {
                        Text(
                            store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? (store.sessionFilter == .archivedOnly ? "暂无已归档会话" : "暂无未归档会话，可切换「仅看归档」查看")
                                : "未找到匹配「\(store.searchQuery)」的会话"
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 10)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(visibleList) { item in
                                    SessionRowView(
                                        item: item,
                                        isSelected: item.sessionId == session.sessionId,
                                        isPinned: store.selectedSessionId == item.sessionId,
                                        onSelect: { store.selectSession(item.sessionId) },
                                        onJump: { store.openInAGY(item) },
                                        onToggleArchive: { store.setArchived(item.sessionId, archived: !item.isArchived) },
                                        onDelete: { store.deleteSession(item.sessionId) }
                                    )
                                }
                            }
                        }
                        .frame(maxHeight: visibleList.count > 4 ? 132 : CGFloat(visibleList.count) * 34)
                    }
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            }

            // Tier selector (manual switching between fixed Max & Mid tiers)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("协同档位（固定配置 · 手动切换）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("精简悬浮窗", isOn: $store.isFloatingVisible)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.system(size: 11))
                }

                Picker("档位", selection: Binding(
                    get: { store.activeTier },
                    set: { store.setTier($0) }
                )) {
                    ForEach(Tier.allCases) { tier in
                        Text("\(tier.label) (\(tier.shortLabel))").tag(tier)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Text("Codex 速度")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Codex 速度", selection: Binding(
                        get: { store.codexSpeed },
                        set: { store.setCodexSpeed($0) }
                    )) {
                        ForEach(CodexSpeed.allCases) { spd in
                            Text(spd.label).tag(spd)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                }

                HStack(spacing: 8) {
                    Text("刷新频率")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("刷新频率", selection: Binding(
                        get: { store.refreshInterval },
                        set: { store.setRefreshInterval($0) }
                    )) {
                        ForEach(RefreshInterval.allCases) { interval in
                            Text(interval.label).tag(interval)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                }

                Text(store.activeTier.summaryText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

            // 6-stage Workflow Progress
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("工作流进度")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !session.workspaceName.isEmpty {
                        Text(session.workspaceName)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }

                ForEach(WorkflowStage.allCases) { stage in
                    let info = session.stageInfo(for: stage)
                    StageRowView(stage: stage, info: info)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

            // 3 Model Workers
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("模型协同状态")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("· 点击卡片改模型/思考/速度")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if !store.roleOverrides.isEmpty {
                        Button("恢复默认") {
                            store.resetRoleOverrides(nil)
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 10))
                    }
                }

                HStack(spacing: 8) {
                    let effectiveTier = session.status == .idle ? store.activeTier : session.tier
                    ForEach(ModelBrand.allCases) { brand in
                        let wInfo = session.workerInfo(for: brand)
                        let primaryRole: LogicalRole = brand == .gemini ? .coordinator : (brand == .claude ? .claude : .backend)
                        let roleCfg = store.effectiveRoleConfig(for: primaryRole, tier: effectiveTier)
                        let secondarySummary: String? = brand == .gpt
                            ? "审: \(store.effectiveRoleConfig(for: .reviewer, tier: effectiveTier).compactModelName)"
                            : nil
                        let cardTier: Tier = (brand == .gpt && roleCfg.provider == .dsh) ? .low : (effectiveTier == .low && brand == .gpt && roleCfg.provider == .codex ? .max : effectiveTier)
                        ModelCardView(
                            brand: brand,
                            info: wInfo,
                            tier: cardTier,
                            modelSummary: roleCfg.badgeSummary,
                            secondarySummary: secondarySummary,
                            isEditing: editingBrand == brand,
                            onTap: {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    editingBrand = (editingBrand == brand) ? nil : brand
                                }
                            }
                        )
                    }
                }

                if let selectedBrand = editingBrand {
                    RoleConfigEditorView(store: store, brand: selectedBrand) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            editingBrand = nil
                        }
                    }
                }
            }

            // Recent Events
            if !session.events.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("最近动态")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(session.events.suffix(3).reversed())) { event in
                        HStack(alignment: .top, spacing: 6) {
                            Text(Self.formatTime(event.timestamp))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Text(event.message)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.primary.opacity(0.85))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static func formatTime(_ ts: Double) -> String {
        guard ts > 0 else { return "--:--:--" }
        return timeFormatter.string(from: Date(timeIntervalSince1970: ts))
    }
}

private struct ElapsedDurationText: View {
    let startedAt: Double
    let updatedAt: Double
    let status: SwarmRunStatus
    let tierLabel: String
    let isPopoverVisible: Bool
    let refreshSeconds: Int

    var body: some View {
        if isPopoverVisible && startedAt > 0 && status != .idle && status != .completed {
            TimelineView(.periodic(from: .now, by: TimeInterval(max(1, refreshSeconds)))) { context in
                Text("运行时长：\(formatted(now: context.date.timeIntervalSince1970)) · 默认新会话档位：\(tierLabel)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("运行时长：\(formatted(now: Date().timeIntervalSince1970)) · 默认新会话档位：\(tierLabel)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func formatted(now: TimeInterval) -> String {
        guard startedAt > 0, status != .idle else {
            return "未启动"
        }
        let end = (status == .completed && updatedAt > startedAt) ? updatedAt : now
        let secs = max(0, Int(end - startedAt))
        return String(format: "%02d:%02d", secs / 60, secs % 60)
    }
}

private struct SessionRowView: View {
    let item: SwarmState
    let isSelected: Bool
    let isPinned: Bool
    let onSelect: () -> Void
    let onJump: () -> Void
    let onToggleArchive: () -> Void
    let onDelete: () -> Void

    private var statusColor: Color {
        switch item.status {
        case .idle: return .secondary
        case .running: return Color(red: 0.16, green: 0.80, blue: 0.56)
        case .waitingApproval: return Color(red: 0.96, green: 0.68, blue: 0.22)
        case .blocked: return Color(red: 0.95, green: 0.35, blue: 0.35)
        case .completed: return Color(red: 0.32, green: 0.68, blue: 1.0)
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(statusColor)
                .frame(width: 6.5, height: 6.5)

            Text(item.title.isEmpty ? item.sessionId : item.title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)

            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                ForEach(ModelBrand.allCases) { brand in
                    if item.workerInfo(for: brand).state == .working {
                        Circle()
                            .fill(brand.accentColor)
                            .frame(width: 5.5, height: 5.5)
                    }
                }
            }

            Text(item.currentStage.title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            Text(item.tier.shortLabel)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.08)))

            Button(action: onJump) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("跳转到此 AGY 会话")

            Button(action: onToggleArchive) {
                Image(systemName: item.isArchived ? "tray.and.arrow.up" : "archivebox")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(item.isArchived ? "取消归档" : "归档会话")

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 0.8)
        )
        .onTapGesture(perform: onSelect)
    }
}

private struct StageRowView: View {
    let stage: WorkflowStage
    let info: StageInfo

    private var iconName: String {
        switch info.status {
        case .pending: return "circle"
        case .active: return "record.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .blocked: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch info.status {
        case .pending: return .secondary.opacity(0.45)
        case .active: return Color(red: 0.25, green: 0.72, blue: 1.0)
        case .done: return Color(red: 0.16, green: 0.80, blue: 0.56)
        case .blocked: return Color(red: 0.96, green: 0.56, blue: 0.20)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 12))
                .foregroundStyle(color)
                .frame(width: 16)

            Text(stage.title)
                .font(.system(size: 11.5, weight: info.status == .active ? .semibold : .regular))
                .foregroundStyle(info.status == .pending ? .secondary : .primary)

            if stage == .review, let round = info.round, round > 0 {
                Text("第\(round)/\(info.maxRounds ?? 2)轮")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(color.opacity(0.14)))
            }

            Spacer()

            if !info.detail.isEmpty {
                Text(info.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 185, alignment: .trailing)
            }
        }
    }
}

private struct ModelCardView: View {
    let brand: ModelBrand
    let info: WorkerInfo
    let tier: Tier
    let modelSummary: String
    let secondarySummary: String?
    let isEditing: Bool
    let onTap: () -> Void

    private var isWorking: Bool { info.state == .working }
    private var tint: Color { brand.accentColor(for: tier) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                BrandGlyphView(brand: brand, isLit: isWorking || info.state == .waiting, tier: tier, size: 13)
                Text(brand.displayName(for: tier))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Image(systemName: isEditing ? "chevron.up" : "slider.horizontal.3")
                    .font(.system(size: 9))
                    .foregroundStyle(isEditing ? Color.accentColor : .secondary.opacity(0.65))
                Circle()
                    .fill(isWorking ? tint : Color.secondary.opacity(0.3))
                    .frame(width: 6, height: 6)
            }

            Text(info.role.isEmpty ? brand.defaultRole : info.role)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(modelSummary)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.tail)

            if let secondarySummary, !secondarySummary.isEmpty {
                Text(secondarySummary)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text(isWorking && !info.task.isEmpty ? info.task : info.state.label)
                    .font(.system(size: 9.5))
                    .foregroundStyle(isWorking ? tint : .secondary.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isEditing ? Color.accentColor.opacity(0.12) : (isWorking ? tint.opacity(0.14) : Color.primary.opacity(0.05)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isEditing ? Color.accentColor.opacity(0.7) : (isWorking ? tint.opacity(0.6) : Color.clear), lineWidth: 1)
        )
        .onTapGesture(perform: onTap)
    }
}

private struct RoleConfigEditorView: View {
    @ObservedObject var store: StateStore
    let brand: ModelBrand
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(brand.displayName) 模型与档位设置")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Button("收起", action: onClose)
                    .buttonStyle(.link)
                    .font(.system(size: 10.5))
            }

            switch brand {
            case .gemini:
                let cfg = store.effectiveRoleConfig(for: .coordinator)
                let baseModel = RoleCatalog.agyBaseModel(from: cfg.model)
                HStack {
                    Text("模型")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 54, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { baseModel },
                        set: { newBase in
                            let m = RoleCatalog.agyModelID(base: newBase, effort: cfg.effort)
                            store.updateRole(.coordinator, provider: .agy, model: m, effort: cfg.effort, speed: nil)
                        }
                    )) {
                        ForEach(RoleCatalog.geminiModels, id: \.base) { item in
                            Text(item.label).tag(item.base)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                HStack {
                    Text("思考档位")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 54, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { cfg.effort == .high ? ReasoningEffort.high : ReasoningEffort.medium },
                        set: { newEff in
                            let m = RoleCatalog.agyModelID(base: baseModel, effort: newEff)
                            store.updateRole(.coordinator, provider: .agy, model: m, effort: newEff, speed: nil)
                        }
                    )) {
                        Text("Medium").tag(ReasoningEffort.medium)
                        Text("High").tag(ReasoningEffort.high)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                }

            case .claude:
                let cfg = store.effectiveRoleConfig(for: .claude)
                HStack {
                    Text("底层引擎")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 54, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { cfg.provider },
                        set: { newProv in
                            switch newProv {
                            case .agy:
                                store.updateRole(.claude, provider: .agy, model: "claude-opus-5-5-high", effort: .high, speed: nil)
                            case .codex:
                                store.updateRole(.claude, provider: .codex, model: "gpt-6.2-astra", effort: .xhigh, speed: store.codexSpeed)
                            case .dsh:
                                store.updateRole(.claude, provider: .dsh, model: "deepseek-v4.1-flash", effort: .medium, speed: nil)
                            }
                        }
                    )) {
                        ForEach(RoleProvider.allCases) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                }

                if cfg.provider == .agy {
                    HStack {
                        Text("模型")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 54, alignment: .leading)
                        Picker("", selection: Binding(
                            get: { cfg.model },
                            set: { newModel in
                                let eff = RoleCatalog.claudeAGYModels.first(where: { $0.model == newModel })?.effort ?? .high
                                store.updateRole(.claude, provider: .agy, model: newModel, effort: eff, speed: nil)
                            }
                        )) {
                            ForEach(RoleCatalog.claudeAGYModels, id: \.model) { item in
                                Text(item.label).tag(item.model)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }
                } else if cfg.provider == .codex {
                    codexRoleControls(for: .claude, cfg: cfg)
                } else {
                    Text("当前由 DSH (deepseek-v4.1-flash) 执行")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

            case .gpt:
                VStack(alignment: .leading, spacing: 8) {
                    let backendCfg = store.effectiveRoleConfig(for: .backend)
                    Text("后端主力 (backend)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    gptSubRoleControls(role: .backend, cfg: backendCfg)

                    Divider()

                    let reviewCfg = store.effectiveRoleConfig(for: .reviewer)
                    Text("代码审查 (reviewer)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    gptSubRoleControls(role: .reviewer, cfg: reviewCfg)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.accentColor.opacity(0.28), lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private func codexRoleControls(for role: LogicalRole, cfg: RoleConfig) -> some View {
        HStack {
            Text("模型")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            Picker("", selection: Binding(
                get: { cfg.model },
                set: { newModel in
                    store.updateRole(role, provider: .codex, model: newModel, effort: cfg.effort, speed: cfg.speed)
                }
            )) {
                ForEach(RoleCatalog.codexModels, id: \.model) { item in
                    Text(item.label).tag(item.model)
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }

        HStack {
            Text("思考档位")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            Picker("", selection: Binding(
                get: { cfg.effort },
                set: { newEff in
                    store.updateRole(role, provider: .codex, model: cfg.model, effort: newEff, speed: cfg.speed)
                }
            )) {
                ForEach(ReasoningEffort.allCases) { eff in
                    Text(eff.label).tag(eff)
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }

        HStack {
            Text("速度模式")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            Picker("", selection: Binding(
                get: { cfg.speed },
                set: { newSpeed in
                    store.updateRole(role, provider: .codex, model: cfg.model, effort: cfg.effort, speed: newSpeed)
                }
            )) {
                ForEach(CodexSpeed.allCases) { spd in
                    Text(spd.label).tag(spd)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.mini)
        }
    }

    @ViewBuilder
    private func gptSubRoleControls(role: LogicalRole, cfg: RoleConfig) -> some View {
        HStack {
            Text("模式")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            Picker("", selection: Binding(
                get: { cfg.provider == .dsh ? RoleProvider.dsh : RoleProvider.codex },
                set: { newProv in
                    if newProv == .dsh {
                        store.updateRole(role, provider: .dsh, model: "deepseek-v4.1-flash", effort: nil, speed: nil)
                    } else {
                        let defModel = role == .backend ? "gpt-6.2-astra" : "gpt-6.2-sol"
                        store.updateRole(role, provider: .codex, model: defModel, effort: .xhigh, speed: store.codexSpeed)
                    }
                }
            )) {
                Text("Codex").tag(RoleProvider.codex)
                Text("DSH").tag(RoleProvider.dsh)
            }
            .pickerStyle(.segmented)
            .controlSize(.mini)
        }

        if cfg.provider == .codex {
            codexRoleControls(for: role, cfg: cfg)
        } else {
            Text("DSH · deepseek-v4.1-flash")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
}
