import SwiftUI

struct FloatingHUDView: View {
    @ObservedObject var store: StateStore
    let onExpand: () -> Void
    let onHide: () -> Void

    @State private var pulse = false

    private var session: SwarmState {
        store.displayedSession
    }

    private var headerTitle: String {
        if session.status == .idle {
            return "TriSwarm · 待命"
        }
        return session.title.isEmpty ? "TriSwarm" : session.title
    }

    private var effectiveTier: Tier {
        session.status == .idle ? store.activeTier : session.tier
    }

    private var tierBadgeColor: Color {
        switch effectiveTier {
        case .max: return Color(red: 0.99, green: 0.78, blue: 0.36)
        case .mid: return Color(red: 0.45, green: 0.80, blue: 1.0)
        case .low: return Color(red: 0.48, green: 0.62, blue: 1.0)
        }
    }

    private var statusDotColor: Color {
        switch session.status {
        case .idle: return Color.white.opacity(0.35)
        case .running: return Color(red: 0.20, green: 0.85, blue: 0.65)
        case .waitingApproval: return Color(red: 0.98, green: 0.72, blue: 0.24)
        case .blocked: return Color(red: 0.96, green: 0.36, blue: 0.36)
        case .completed: return Color(red: 0.35, green: 0.75, blue: 1.0)
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // Top bar: status dot, title, optional multi-session switcher, tier pill, actions
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                    .shadow(color: session.status == .idle ? .clear : statusDotColor.opacity(0.85), radius: 4)

                Text(headerTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if store.sessions.count > 1, let idx = store.currentSessionIndex {
                    HStack(spacing: 2) {
                        Button(action: { store.selectPreviousSession() }) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.8))
                                .frame(width: 14, height: 16)
                        }
                        .buttonStyle(.plain)

                        Text("\(idx + 1)/\(store.sessions.count)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.9))

                        if store.otherActiveSessionCount > 0 {
                            Circle()
                                .fill(Color(red: 0.20, green: 0.85, blue: 0.65))
                                .frame(width: 4.5, height: 4.5)
                        }

                        Button(action: { store.selectNextSession() }) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.8))
                                .frame(width: 14, height: 16)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.white.opacity(0.11)))
                    .help("切换会话（当前共 \(store.sessions.count) 个会话，\(store.activeSessionCount) 个协同中）")
                }

                Text(effectiveTier.shortLabel)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(tierBadgeColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.10)))

                Button(action: onExpand) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .frame(width: 19, height: 19)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("展开完整工作流面板")

                Button(action: onHide) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.60))
                        .frame(width: 19, height: 19)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("隐藏精简悬浮窗（可从顶栏重新开启）")
            }

            // Middle strip: illuminated 5-node workflow pipeline
            HStack(spacing: 0) {
                let nodes = CompactStageNode.allCases
                ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                    let nodeStatus = session.compactStatus(for: node)
                    CompactStageNodeView(title: node.shortTitle, status: nodeStatus, pulse: pulse)

                    if index < nodes.count - 1 {
                        let litTrack = (nodeStatus == .done)
                        Rectangle()
                            .fill(
                                litTrack
                                    ? LinearGradient(
                                        colors: [Color(red: 0.18, green: 0.82, blue: 0.58), Color(red: 0.32, green: 0.72, blue: 1.0)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    : LinearGradient(
                                        colors: [Color.white.opacity(0.14), Color.white.opacity(0.14)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                            )
                            .frame(height: litTrack ? 2.0 : 1.2)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 14)
                    }
                }
            }
            .padding(.horizontal, 2)

            // Bottom strip: 3 model icons (Gemini / Claude|DSH / GPT|DSH)
            HStack(spacing: 7) {
                ForEach(ModelBrand.allCases) { brand in
                    CompactModelPill(
                        brand: brand,
                        activity: session.workerInfo(for: brand).state,
                        tier: effectiveTier,
                        compactPulse: pulse
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 318)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.84))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.38), radius: 16, y: 6)
        .preferredColorScheme(.dark)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

private struct CompactStageNodeView: View {
    let title: String
    let status: StageStatus
    let pulse: Bool

    private var nodeColor: Color {
        switch status {
        case .pending: return Color.white.opacity(0.22)
        case .active: return Color(red: 0.32, green: 0.76, blue: 1.0)
        case .done: return Color(red: 0.16, green: 0.84, blue: 0.58)
        case .blocked: return Color(red: 0.98, green: 0.62, blue: 0.22)
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                if status == .active || status == .blocked {
                    Circle()
                        .fill(nodeColor.opacity(pulse ? 0.38 : 0.14))
                        .frame(width: 22, height: 22)
                }

                Circle()
                    .fill(status == .pending ? Color.white.opacity(0.08) : nodeColor)
                    .frame(width: 14, height: 14)
                    .overlay(
                        Circle()
                            .stroke(status == .pending ? Color.white.opacity(0.22) : nodeColor.opacity(0.9), lineWidth: 1)
                    )

                if status == .done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.85))
                } else if status == .active {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 4.5, height: 4.5)
                } else if status == .blocked {
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.85))
                }
            }
            .frame(width: 22, height: 22)

            Text(title)
                .font(.system(size: 9.5, weight: status == .active ? .semibold : .medium))
                .foregroundStyle(
                    status == .pending ? Color.white.opacity(0.38) :
                    status == .active ? Color.white : Color.white.opacity(0.82)
                )
        }
        .frame(width: 34)
    }
}
