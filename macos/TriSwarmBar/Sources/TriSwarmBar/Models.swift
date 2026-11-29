import Foundation

enum Tier: String, Codable, CaseIterable, Identifiable, Sendable {
    case max
    case mid
    case low

    var id: String { rawValue }

    var label: String {
        switch self {
        case .max: return "最高档"
        case .mid: return "中档"
        case .low: return "最低档"
        }
    }

    var shortLabel: String {
        switch self {
        case .max: return "MAX"
        case .mid: return "MID"
        case .low: return "LOW"
        }
    }

    var summaryText: String {
        switch self {
        case .max:
            return "Gemini 4 Neon 主控 · Claude Opus 5.5 方案/前端 · GPT-6.2 Astra 后端 · GPT-6.2 Sol 审查"
        case .mid:
            return "Gemini 4 Neon 主控 · Claude（4 Carbon 驱动）方案/前端 · GPT-6.2 Sol 后端与审查"
        case .low:
            return "Gemini 4 Neon 主控 · DeepSeek V4.1 Flash (DSH) 负责方案、前端、后端与审查"
        }
    }
}

enum ModelBrand: String, Codable, CaseIterable, Identifiable, Sendable {
    case gemini
    case claude
    case gpt

    var id: String { rawValue }

    // Always display "Claude" in max/mid; display "DeepSeek" for claude/gpt slots in low tier.
    var displayName: String {
        switch self {
        case .gemini: return "Gemini"
        case .claude: return "Claude"
        case .gpt: return "GPT"
        }
    }

    func displayName(for tier: Tier) -> String {
        if tier == .low && self != .gemini {
            return "DeepSeek"
        }
        return displayName
    }

    func compactLabel(for tier: Tier) -> String {
        if tier == .low {
            switch self {
            case .gemini: return "Gemini"
            case .claude: return "DSH·方案"
            case .gpt: return "DSH·开发"
            }
        }
        return displayName
    }

    var defaultRole: String {
        switch self {
        case .gemini: return "主控与顾问"
        case .claude: return "方案与前端"
        case .gpt: return "后端与审查"
        }
    }
}

enum WorkerActivityState: String, Codable, Sendable {
    case idle
    case working
    case waiting

    var label: String {
        switch self {
        case .idle: return "空闲"
        case .working: return "工作中"
        case .waiting: return "等待"
        }
    }
}

enum StageStatus: String, Codable, Sendable {
    case pending
    case active
    case done
    case blocked
}

enum WorkflowStage: String, Codable, CaseIterable, Identifiable, Sendable {
    case intake
    case plan
    case design
    case dev
    case review
    case verify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .intake: return "需求理解"
        case .plan: return "方案设计"
        case .design: return "前端设计"
        case .dev: return "开发实现"
        case .review: return "代码审查"
        case .verify: return "交付验收"
        }
    }
}

enum CompactStageNode: String, CaseIterable, Identifiable, Sendable {
    case plan
    case design
    case dev
    case review
    case verify

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .plan: return "方案"
        case .design: return "设计"
        case .dev: return "开发"
        case .review: return "审查"
        case .verify: return "交付"
        }
    }
}

enum SwarmRunStatus: String, Codable, Sendable {
    case idle
    case running
    case waitingApproval = "waiting_approval"
    case blocked
    case completed

    var badgeLabel: String {
        switch self {
        case .idle: return "待命"
        case .running: return "协同中"
        case .waitingApproval: return "待拍板"
        case .blocked: return "需介入"
        case .completed: return "已完成"
        }
    }
}

struct StageInfo: Codable, Equatable, Sendable {
    var status: StageStatus
    var detail: String
    var updatedAt: Double
    var round: Int?
    var maxRounds: Int?

    static func empty(isReview: Bool = false) -> StageInfo {
        StageInfo(
            status: .pending,
            detail: "",
            updatedAt: 0,
            round: isReview ? 0 : nil,
            maxRounds: isReview ? 2 : nil
        )
    }
}

struct WorkerInfo: Codable, Equatable, Sendable {
    var state: WorkerActivityState
    var role: String
    var task: String
    var workerName: String
    var pid: Int?
    var updatedAt: Double

    static func empty(role: String) -> WorkerInfo {
        WorkerInfo(state: .idle, role: role, task: "", workerName: "", pid: nil, updatedAt: 0)
    }
}

struct SwarmEvent: Codable, Equatable, Identifiable, Sendable {
    var timestamp: Double
    var brand: String
    var stage: String
    var message: String

    var id: String { "\(timestamp)-\(brand)-\(message)" }
}

struct UserConfig: Codable, Equatable, Sendable {
    var activeTier: Tier
    var codexBin: String
    var dshBin: String?
    var dshProvider: String?

    enum CodingKeys: String, CodingKey {
        case activeTier = "active_tier"
        case codexBin = "codex_bin"
        case dshBin = "dsh_bin"
        case dshProvider = "dsh_provider"
    }

    static let `default` = UserConfig(activeTier: .max, codexBin: "", dshBin: "", dshProvider: "")
}

struct SwarmState: Codable, Equatable, Identifiable, Sendable {
    var version: Int
    var sessionId: String
    var title: String
    var status: SwarmRunStatus
    var tier: Tier
    var workspacePath: String?
    var conversationIds: [String]?
    var currentStage: WorkflowStage
    var stages: [String: StageInfo]
    var workers: [String: WorkerInfo]
    var events: [SwarmEvent]
    var startedAt: Double
    var updatedAt: Double

    var id: String { sessionId.isEmpty ? "idle" : sessionId }

    var isActive: Bool {
        status == .running || status == .waitingApproval || status == .blocked
    }

    static func idle(tier: Tier = .max, sessionId: String = "") -> SwarmState {
        var stageMap: [String: StageInfo] = [:]
        for stage in WorkflowStage.allCases {
            stageMap[stage.rawValue] = StageInfo.empty(isReview: stage == .review)
        }
        var workerMap: [String: WorkerInfo] = [:]
        for brand in ModelBrand.allCases {
            workerMap[brand.rawValue] = WorkerInfo.empty(role: brand.defaultRole)
        }
        return SwarmState(
            version: 1,
            sessionId: sessionId,
            title: "TriSwarm",
            status: .idle,
            tier: tier,
            workspacePath: nil,
            conversationIds: [],
            currentStage: .intake,
            stages: stageMap,
            workers: workerMap,
            events: [],
            startedAt: 0,
            updatedAt: 0
        )
    }

    func stageInfo(for stage: WorkflowStage) -> StageInfo {
        stages[stage.rawValue] ?? StageInfo.empty(isReview: stage == .review)
    }

    func workerInfo(for brand: ModelBrand) -> WorkerInfo {
        workers[brand.rawValue] ?? WorkerInfo.empty(role: brand.defaultRole)
    }

    func compactStatus(for node: CompactStageNode) -> StageStatus {
        switch node {
        case .plan:
            let intake = stageInfo(for: .intake).status
            let plan = stageInfo(for: .plan).status
            if intake == .blocked || plan == .blocked { return .blocked }
            if intake == .active || plan == .active { return .active }
            if plan == .done { return .done }
            if intake == .done { return .active }
            return .pending
        case .design:
            return stageInfo(for: .design).status
        case .dev:
            return stageInfo(for: .dev).status
        case .review:
            return stageInfo(for: .review).status
        case .verify:
            return stageInfo(for: .verify).status
        }
    }

    var anyWorkerActive: Bool {
        ModelBrand.allCases.contains { workerInfo(for: $0).state == .working }
    }

    var workspaceName: String {
        guard let ws = workspacePath, !ws.isEmpty else { return "" }
        return URL(fileURLWithPath: ws).lastPathComponent
    }
}
