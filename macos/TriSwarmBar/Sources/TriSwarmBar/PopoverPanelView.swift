import AppKit
import SwiftUI

struct PopoverPanelView: View {
    @ObservedObject var store: StateStore
    let onSnapHUD: () -> Void
    let onQuit: () -> Void

    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var elapsedLabel: String {
        guard store.state.startedAt > 0, store.state.status != .idle else {
            return "未启动"
        }
        let end = (store.state.status == .completed && store.state.updatedAt > store.state.startedAt)
            ? store.state.updatedAt
            : now.timeIntervalSince1970
        let secs = max(0, Int(end - store.state.startedAt))
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%02d:%02d", mins, rem)
    }

    private var statusColor: Color {
        switch store.state.status {
        case .idle: return .secondary
        case .running: return Color(red: 0.16, green: 0.80, blue: 0.56)
        case .waitingApproval: return Color(red: 0.96, green: 0.68, blue: 0.22)
        case .blocked: return Color(red: 0.95, green: 0.35, blue: 0.35)
        case .completed: return Color(red: 0.32, green: 0.68, blue: 1.0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(store.state.status == .idle ? "TriSwarm 三模型协同" : store.state.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)

                        Text(store.state.status.badgeLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(statusColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(statusColor.opacity(0.15)))
                    }

                    Text("运行时长：\(elapsedLabel) · 当前档位：\(store.activeTier.label)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(action: { store.toggleDemoMode() }) {
                    Label(store.isDemoRunning ? "停止演示" : "演示预览", systemImage: store.isDemoRunning ? "stop.fill" : "play.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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

                Text(store.activeTier.summaryText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

            // 6-stage Workflow Progress
            VStack(alignment: .leading, spacing: 7) {
                Text("工作流进度")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                ForEach(WorkflowStage.allCases) { stage in
                    let info = store.state.stageInfo(for: stage)
                    StageRowView(stage: stage, info: info)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

            // 3 Model Workers
            VStack(alignment: .leading, spacing: 7) {
                Text("模型协同状态")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    ForEach(ModelBrand.allCases) { brand in
                        let wInfo = store.state.workerInfo(for: brand)
                        ModelCardView(brand: brand, info: wInfo)
                    }
                }
            }

            // Recent Events
            if !store.state.events.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("最近动态")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(store.state.events.suffix(4).reversed())) { event in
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

            Divider()

            // Footer actions
            HStack {
                Button("悬浮窗归位", action: onSnapHUD)
                    .buttonStyle(.link)
                    .font(.system(size: 11))

                Spacer()

                Button("重置状态") { store.resetState() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button("退出", action: onQuit)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 376)
        .onReceive(tick) { date in
            now = date
        }
    }

    private static func formatTime(_ ts: Double) -> String {
        guard ts > 0 else { return "--:--:--" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: ts))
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
                    .frame(maxWidth: 180, alignment: .trailing)
            }
        }
    }
}

private struct ModelCardView: View {
    let brand: ModelBrand
    let info: WorkerInfo

    private var isWorking: Bool { info.state == .working }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                BrandGlyphView(brand: brand, isLit: isWorking || info.state == .waiting, size: 13)
                Text(brand.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Circle()
                    .fill(isWorking ? brand.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 6, height: 6)
            }

            Text(info.role.isEmpty ? brand.defaultRole : info.role)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(isWorking && !info.task.isEmpty ? info.task : info.state.label)
                .font(.system(size: 10))
                .foregroundStyle(isWorking ? brand.accentColor : .secondary.opacity(0.75))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isWorking ? brand.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isWorking ? brand.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
        )
    }
}
