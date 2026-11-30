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
            return "Gemini 4 Neon 主控 · Claude（4 Neon 驱动）方案/前端 · DeepSeek V4.1 Flash (DSH) 后端与审查"
        }
    }
}

enum ModelBrand: String, Codable, CaseIterable, Identifiable, Sendable {
    case gemini
    case claude
    case gpt

    var id: String { rawValue }

    // Always display "Claude" across all tiers; display "DeepSeek" for GPT/Codex slot in low tier.
    var displayName: String {
        switch self {
        case .gemini: return "Gemini"
        case .claude: return "Claude"
        case .gpt: return "GPT"
        }
    }

    func displayName(for tier: Tier) -> String {
        if tier == .low && self == .gpt {
            return "DeepSeek"
        }
        return displayName
    }

    func compactLabel(for tier: Tier) -> String {
        displayName(for: tier)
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

enum RefreshInterval: Int, Codable, CaseIterable, Identifiable, Sendable {
    case twoSeconds = 2
    case fiveSeconds = 5
    case tenSeconds = 10
    case thirtySeconds = 30

    var id: Int { rawValue }

    var label: String { "\(rawValue)s" }

    static func from(seconds: Int?) -> RefreshInterval {
        guard let seconds, let match = RefreshInterval(rawValue: seconds) else {
            return .fiveSeconds
        }
        return match
    }
}

enum CodexSpeed: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard = "default"
    case fast = "fast"
    case ultrafast = "ultrafast"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "标准"
        case .fast: return "Fast"
        case .ultrafast: return "Ultra Fast"
        }
    }

    var shortLabel: String {
        switch self {
        case .standard: return "Std"
        case .fast: return "Fast"
        case .ultrafast: return "Ultra"
        }
    }
}

enum RoleProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case agy
    case codex
    case dsh

    var id: String { rawValue }

    var label: String {
        switch self {
        case .agy: return "AGY 原生"
        case .codex: return "Codex"
        case .dsh: return "DSH"
        }
    }
}

enum ReasoningEffort: String, Codable, CaseIterable, Identifiable, Sendable {
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    var id: String { rawValue }

    var label: String { rawValue }

    var shortLabel: String {
        switch self {
        case .low: return "L"
        case .medium: return "M"
        case .high: return "H"
        case .xhigh: return "XH"
        case .max: return "Max"
        case .ultra: return "Ult"
        }
    }
}

enum LogicalRole: String, CaseIterable, Identifiable, Sendable {
    case coordinator
    case claude
    case backend
    case reviewer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .coordinator: return "Gemini 主控"
        case .claude: return "Claude (方案与前端)"
        case .backend: return "GPT 后端主力"
        case .reviewer: return "GPT 代码审查"
        }
    }
}

struct RoleOverride: Codable, Equatable, Sendable {
    var provider: String?
    var model: String?
    var reasoningEffort: String?
    var speedTier: String?

    enum CodingKeys: String, CodingKey {
        case provider
        case model
        case reasoningEffort = "reasoning_effort"
        case speedTier = "speed_tier"
    }
}

struct RoleConfig: Equatable, Sendable {
    var role: LogicalRole
    var provider: RoleProvider
    var model: String
    var effort: ReasoningEffort
    var speed: CodexSpeed

    var compactModelName: String {
        switch model {
        case "gemini-4-neon-high", "gemini-4-neon": return "4 Neon"
        case "gemini-4-carbon-high", "gemini-4-carbon": return "4 Carbon"
        case "gemini-4-hydrogen-high", "gemini-4-hydrogen-medium", "gemini-4-hydrogen": return "4 Hydrogen"
        case "claude-opus-5-5-high", "claude-opus-5-5": return "Opus 5.5"
        case "claude-sonnet-4-5": return "Sonnet 4.5"
        case "gpt-6.2-astra": return "GPT-6.2 Astra"
        case "gpt-6.2-sol": return "GPT-6.2 Sol"
        case "gpt-6.1-sol": return "GPT-6.1 Sol"
        case "gpt-6.1-terra": return "GPT-6.1 Terra"
        case "deepseek-v4.1-flash": return "DeepSeek V4.1"
        default: return model
        }
    }

    var badgeSummary: String {
        if provider == .codex {
            return "\(compactModelName) · \(effort.label) · \(speed.shortLabel)"
        }
        if provider == .dsh {
            return "\(compactModelName) · DSH"
        }
        return "\(compactModelName) · \(effort.label)"
    }

    var tinySummary: String {
        let shortName: String
        switch model {
        case "gemini-4-neon-high", "gemini-4-neon": shortName = "Neon"
        case "gemini-4-carbon-high", "gemini-4-carbon": shortName = "Carbon"
        case "gemini-4-hydrogen-high", "gemini-4-hydrogen-medium", "gemini-4-hydrogen": shortName = "H2"
        case "claude-opus-5-5-high", "claude-opus-5-5": shortName = "Opus"
        case "claude-sonnet-4-5": shortName = "Sonnet"
        case "gpt-6.2-astra": shortName = "Astra"
        case "gpt-6.2-sol": shortName = "Sol"
        case "gpt-6.1-sol": shortName = "6.1Sol"
        case "gpt-6.1-terra": shortName = "Terra"
        case "deepseek-v4.1-flash": shortName = "DS-V4.1"
        default: shortName = compactModelName
        }
        if provider == .codex {
            let speedIcon = speed == .standard ? "" : "⚡"
            return "\(shortName)·\(effort.shortLabel)\(speedIcon)"
        }
        if provider == .dsh {
            return "\(shortName)"
        }
        return "\(shortName)·\(effort.shortLabel)"
    }
}

enum RoleCatalog {
    static let geminiModels: [(label: String, base: String)] = [
        ("Gemini 4 Neon", "gemini-4-neon"),
        ("Gemini 4 Carbon", "gemini-4-carbon"),
        ("Gemini 4 Hydrogen", "gemini-4-hydrogen"),
    ]

    static let claudeAGYModels: [(label: String, model: String, effort: ReasoningEffort)] = [
        ("Claude Opus 5.5 (High)", "claude-opus-5-5-high", .high),
        ("Claude Opus 5.5", "claude-opus-5-5", .medium),
        ("Gemini 4 Carbon (High)", "gemini-4-carbon-high", .high),
        ("Gemini 4 Neon (High)", "gemini-4-neon-high", .high),
    ]

    static let codexModels: [(label: String, model: String)] = [
        ("GPT-6.2 Astra", "gpt-6.2-astra"),
        ("GPT-6.2 Sol", "gpt-6.2-sol"),
        ("GPT-6.1 Sol", "gpt-6.1-sol"),
        ("GPT-6.1 Terra", "gpt-6.1-terra"),
    ]

    static let dshModels: [(label: String, model: String)] = [
        ("DeepSeek V4.1 Flash", "deepseek-v4.1-flash"),
    ]

    static func agyModelID(base: String, effort: ReasoningEffort) -> String {
        switch (base, effort) {
        case ("gemini-4-neon", .high), ("gemini-4-neon", .xhigh), ("gemini-4-neon", .max), ("gemini-4-neon", .ultra):
            return "gemini-4-neon-high"
        case ("gemini-4-neon", _):
            return "gemini-4-neon"
        case ("gemini-4-carbon", .high), ("gemini-4-carbon", .xhigh), ("gemini-4-carbon", .max), ("gemini-4-carbon", .ultra):
            return "gemini-4-carbon-high"
        case ("gemini-4-carbon", _):
            return "gemini-4-carbon"
        case ("gemini-4-hydrogen", .high), ("gemini-4-hydrogen", .xhigh), ("gemini-4-hydrogen", .max), ("gemini-4-hydrogen", .ultra):
            return "gemini-4-hydrogen-high"
        case ("gemini-4-hydrogen", _):
            return "gemini-4-hydrogen-medium"
        default:
            return base
        }
    }

    static func agyBaseModel(from model: String) -> String {
        if model.hasPrefix("gemini-4-neon") { return "gemini-4-neon" }
        if model.hasPrefix("gemini-4-carbon") { return "gemini-4-carbon" }
        if model.hasPrefix("gemini-4-hydrogen") { return "gemini-4-hydrogen" }
        return model
    }

    static func defaultRoleConfig(for role: LogicalRole, tier: Tier, globalSpeed: CodexSpeed) -> RoleConfig {
        switch (tier, role) {
        case (_, .coordinator):
            return RoleConfig(role: .coordinator, provider: .agy, model: "gemini-4-neon-high", effort: .high, speed: globalSpeed)
        case (.max, .claude):
            return RoleConfig(role: .claude, provider: .agy, model: "claude-opus-5-5-high", effort: .high, speed: globalSpeed)
        case (.mid, .claude):
            return RoleConfig(role: .claude, provider: .agy, model: "gemini-4-carbon-high", effort: .high, speed: globalSpeed)
        case (.low, .claude):
            return RoleConfig(role: .claude, provider: .agy, model: "gemini-4-neon-high", effort: .high, speed: globalSpeed)
        case (.max, .backend):
            return RoleConfig(role: .backend, provider: .codex, model: "gpt-6.2-astra", effort: .xhigh, speed: globalSpeed)
        case (.mid, .backend):
            return RoleConfig(role: .backend, provider: .codex, model: "gpt-6.2-sol", effort: .xhigh, speed: globalSpeed)
        case (.low, .backend):
            return RoleConfig(role: .backend, provider: .dsh, model: "deepseek-v4.1-flash", effort: .medium, speed: globalSpeed)
        case (.max, .reviewer), (.mid, .reviewer):
            return RoleConfig(role: .reviewer, provider: .codex, model: "gpt-6.2-sol", effort: .xhigh, speed: globalSpeed)
        case (.low, .reviewer):
            return RoleConfig(role: .reviewer, provider: .dsh, model: "deepseek-v4.1-flash", effort: .medium, speed: globalSpeed)
        }
    }

    static func resolve(
        role: LogicalRole,
        tier: Tier,
        globalSpeed: CodexSpeed,
        overrides: [String: RoleOverride]
    ) -> RoleConfig {
        var cfg = defaultRoleConfig(for: role, tier: tier, globalSpeed: globalSpeed)
        guard let ov = overrides[role.rawValue] else { return cfg }
        if let p = ov.provider, let parsed = RoleProvider(rawValue: p) {
            cfg.provider = parsed
        }
        if let m = ov.model, !m.isEmpty {
            cfg.model = m
        }
        if let e = ov.reasoningEffort, let parsed = ReasoningEffort(rawValue: e) {
            cfg.effort = parsed
        } else if cfg.model.hasSuffix("-medium") {
            cfg.effort = .medium
        } else if cfg.model.hasSuffix("-high") {
            cfg.effort = .high
        }
        if let s = ov.speedTier, let parsed = CodexSpeed(rawValue: s) {
            cfg.speed = parsed
        }
        return cfg
    }
}

struct UserConfig: Codable, Equatable, Sendable {
    var activeTier: Tier
    var codexBin: String
    var dshBin: String?
    var dshProvider: String?
    var codexSpeed: CodexSpeed?
    var roleOverrides: [String: RoleOverride]?
    var refreshIntervalSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case activeTier = "active_tier"
        case codexBin = "codex_bin"
        case dshBin = "dsh_bin"
        case dshProvider = "dsh_provider"
        case codexSpeed = "codex_speed"
        case roleOverrides = "role_overrides"
        case refreshIntervalSeconds = "refresh_interval_seconds"
    }

    init(
        activeTier: Tier,
        codexBin: String,
        dshBin: String? = "",
        dshProvider: String? = "",
        codexSpeed: CodexSpeed? = .fast,
        roleOverrides: [String: RoleOverride]? = [:],
        refreshIntervalSeconds: Int? = RefreshInterval.fiveSeconds.rawValue
    ) {
        self.activeTier = activeTier
        self.codexBin = codexBin
        self.dshBin = dshBin
        self.dshProvider = dshProvider
        self.codexSpeed = codexSpeed
        self.roleOverrides = roleOverrides
        self.refreshIntervalSeconds = refreshIntervalSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeTier = try c.decodeIfPresent(Tier.self, forKey: .activeTier) ?? .max
        self.codexBin = try c.decodeIfPresent(String.self, forKey: .codexBin) ?? ""
        self.dshBin = try c.decodeIfPresent(String.self, forKey: .dshBin) ?? ""
        self.dshProvider = try c.decodeIfPresent(String.self, forKey: .dshProvider) ?? ""
        self.codexSpeed = try c.decodeIfPresent(CodexSpeed.self, forKey: .codexSpeed) ?? .fast
        self.roleOverrides = try c.decodeIfPresent([String: RoleOverride].self, forKey: .roleOverrides) ?? [:]
        self.refreshIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshIntervalSeconds) ?? RefreshInterval.fiveSeconds.rawValue
    }

    static let `default` = UserConfig(
        activeTier: .max,
        codexBin: "",
        dshBin: "",
        dshProvider: "",
        codexSpeed: .fast,
        roleOverrides: [:],
        refreshIntervalSeconds: RefreshInterval.fiveSeconds.rawValue
    )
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
    var archived: Bool?
    var archivedAt: Double?

    var id: String { sessionId.isEmpty ? "idle" : sessionId }

    var isArchived: Bool {
        archived ?? false
    }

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
            updatedAt: 0,
            archived: false,
            archivedAt: nil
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
