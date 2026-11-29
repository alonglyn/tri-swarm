import SwiftUI

struct GeminiSparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let cx = rect.midX
        let cy = rect.midY
        var path = Path()
        path.move(to: CGPoint(x: cx, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: cy),
            control: CGPoint(x: cx + w * 0.08, y: cy - h * 0.08)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: rect.maxY),
            control: CGPoint(x: cx + w * 0.08, y: cy + h * 0.08)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: cy),
            control: CGPoint(x: cx - w * 0.08, y: cy + h * 0.08)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: rect.minY),
            control: CGPoint(x: cx - w * 0.08, y: cy - h * 0.08)
        )
        path.closeSubpath()
        return path
    }
}

struct ClaudeStarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let outer = min(rect.width, rect.height) * 0.48
        let inner = outer * 0.24
        let rays = 10
        var path = Path()
        for idx in 0..<(rays * 2) {
            let angle = (Double(idx) * .pi / Double(rays)) - (.pi / 2.0)
            let radius = (idx % 2 == 0) ? outer : inner
            let pt = CGPoint(
                x: cx + CGFloat(cos(angle)) * radius,
                y: cy + CGFloat(sin(angle)) * radius
            )
            if idx == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }
}

struct GPTHexKnotShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.42
        var path = Path()
        for i in 0..<6 {
            let angle = Double(i) * (.pi / 3.0) - (.pi / 6.0)
            let pt = CGPoint(x: cx + CGFloat(cos(angle)) * r, y: cy + CGFloat(sin(angle)) * r)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        let innerR = r * 0.44
        for i in 0..<6 {
            let angle = Double(i) * (.pi / 3.0) - (.pi / 6.0)
            let outerPt = CGPoint(x: cx + CGFloat(cos(angle)) * r, y: cy + CGFloat(sin(angle)) * r)
            let nextAngle = Double((i + 1) % 6) * (.pi / 3.0) - (.pi / 6.0)
            let innerPt = CGPoint(x: cx + CGFloat(cos(nextAngle)) * innerR, y: cy + CGFloat(sin(nextAngle)) * innerR)
            path.move(to: outerPt)
            path.addLine(to: innerPt)
        }
        return path
    }
}

struct DeepSeekWaveShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        // Whale/crest fin silhouette inspired by DeepSeek emblem
        path.move(to: CGPoint(x: rect.minX + w * 0.14, y: rect.minY + h * 0.60))
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.72, y: rect.minY + h * 0.18),
            control1: CGPoint(x: rect.minX + w * 0.16, y: rect.minY + h * 0.24),
            control2: CGPoint(x: rect.minX + w * 0.46, y: rect.minY + h * 0.14)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.88, y: rect.minY + h * 0.56),
            control1: CGPoint(x: rect.minX + w * 0.88, y: rect.minY + h * 0.22),
            control2: CGPoint(x: rect.minX + w * 0.92, y: rect.minY + h * 0.40)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.40, y: rect.minY + h * 0.84),
            control1: CGPoint(x: rect.minX + w * 0.82, y: rect.minY + h * 0.78),
            control2: CGPoint(x: rect.minX + w * 0.58, y: rect.minY + h * 0.88)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + w * 0.14, y: rect.minY + h * 0.60),
            control: CGPoint(x: rect.minX + w * 0.20, y: rect.minY + h * 0.78)
        )
        path.closeSubpath()
        return path
    }
}

extension ModelBrand {
    var accentColor: Color {
        switch self {
        case .gemini: return Color(red: 0.35, green: 0.62, blue: 1.0)
        case .claude: return Color(red: 0.94, green: 0.56, blue: 0.30)
        case .gpt: return Color(red: 0.16, green: 0.80, blue: 0.56)
        }
    }

    func accentColor(for tier: Tier) -> Color {
        if tier == .low && self != .gemini {
            return Color(red: 0.30, green: 0.42, blue: 1.0)
        }
        return accentColor
    }

    var gradient: LinearGradient {
        switch self {
        case .gemini:
            return LinearGradient(
                colors: [Color(red: 0.30, green: 0.56, blue: 1.0), Color(red: 0.60, green: 0.40, blue: 0.98)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .claude:
            return LinearGradient(
                colors: [Color(red: 0.98, green: 0.67, blue: 0.30), Color(red: 0.87, green: 0.44, blue: 0.29)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .gpt:
            return LinearGradient(
                colors: [Color(red: 0.12, green: 0.82, blue: 0.56), Color(red: 0.08, green: 0.72, blue: 0.82)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    func gradient(for tier: Tier) -> LinearGradient {
        if tier == .low && self != .gemini {
            return LinearGradient(
                colors: [Color(red: 0.30, green: 0.42, blue: 1.0), Color(red: 0.22, green: 0.74, blue: 0.97)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return gradient
    }
}

struct BrandGlyphView: View {
    let brand: ModelBrand
    let isLit: Bool
    var tier: Tier = .max
    var size: CGFloat = 15

    var body: some View {
        Group {
            if tier == .low && brand != .gemini {
                DeepSeekWaveShape()
                    .fill(isLit ? AnyShapeStyle(brand.gradient(for: tier)) : AnyShapeStyle(Color.white.opacity(0.45)))
            } else {
                switch brand {
                case .gemini:
                    GeminiSparkleShape()
                        .fill(isLit ? AnyShapeStyle(brand.gradient) : AnyShapeStyle(Color.white.opacity(0.45)))
                case .claude:
                    ClaudeStarburstShape()
                        .fill(isLit ? AnyShapeStyle(brand.gradient) : AnyShapeStyle(Color.white.opacity(0.45)))
                case .gpt:
                    GPTHexKnotShape()
                        .stroke(
                            isLit ? AnyShapeStyle(brand.gradient) : AnyShapeStyle(Color.white.opacity(0.45)),
                            style: StrokeStyle(lineWidth: max(1.4, size * 0.12), lineCap: .round, lineJoin: .round)
                        )
                }
            }
        }
        .frame(width: size, height: size)
    }
}

struct CompactModelPill: View {
    let brand: ModelBrand
    let activity: WorkerActivityState
    var tier: Tier = .max
    let compactPulse: Bool

    private var isWorking: Bool { activity == .working }
    private var isWaiting: Bool { activity == .waiting }
    private var tint: Color { brand.accentColor(for: tier) }

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                if isWorking {
                    Circle()
                        .fill(tint.opacity(compactPulse ? 0.35 : 0.16))
                        .frame(width: 22, height: 22)
                }
                BrandGlyphView(brand: brand, isLit: isWorking || isWaiting, tier: tier, size: 13)
            }
            .frame(width: 20, height: 20)

            Text(brand.compactLabel(for: tier))
                .font(.system(size: 10.5, weight: isWorking ? .semibold : .medium))
                .foregroundStyle(isWorking ? Color.white : Color.white.opacity(isWaiting ? 0.72 : 0.42))
                .lineLimit(1)

            if isWorking {
                Circle()
                    .fill(tint)
                    .frame(width: 5, height: 5)
                    .shadow(color: tint.opacity(0.9), radius: 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .padding(.horizontal, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isWorking ? tint.opacity(0.18) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isWorking ? tint.opacity(0.75) : Color.white.opacity(0.08),
                    lineWidth: isWorking ? 1.1 : 0.7
                )
        )
        .shadow(color: isWorking ? tint.opacity(0.32) : .clear, radius: 7, y: 1)
        .animation(.easeInOut(duration: 0.25), value: activity)
    }
}
