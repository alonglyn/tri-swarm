import Darwin
import Foundation

enum SessionFilter: String, CaseIterable, Identifiable, Sendable {
    case unarchived
    case archivedOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unarchived: return "未归档"
        case .archivedOnly: return "仅看归档"
        }
    }
}

@MainActor
final class StateStore: ObservableObject {
    @Published var sessions: [SwarmState] = []
    @Published var selectedSessionId: String? = nil
    @Published var sessionFilter: SessionFilter = .unarchived
    @Published var searchQuery: String = ""
    @Published var activeTier: Tier
    @Published var codexSpeed: CodexSpeed
    @Published var roleOverrides: [String: RoleOverride]
    @Published var refreshInterval: RefreshInterval = .fiveSeconds
    @Published var isFloatingVisible: Bool = true
    @Published var isDemoRunning: Bool = false
    @Published var maxPopoverHeight: CGFloat = 680
    @Published var navigationHint: String? = nil
    @Published var needsAccessibilityPermission: Bool = false
    @Published var isPopoverVisible: Bool = false

    static let staleArchiveThreshold: TimeInterval = 24 * 60 * 60
    static let autoArchiveCheckInterval: TimeInterval = 60 * 60

    let stateRootURL: URL
    let sessionsDirURL: URL
    let legacyStateFileURL: URL
    let configFileURL: URL
    let brainDirURL: URL?

    private let loader = SessionLoader()
    private let persistArchivePrefs: Bool
    private var dirWatchers: [DispatchSourceFileSystemObject] = []
    private var pollTimer: Timer?
    private var autoArchiveTimer: Timer?
    private var demoTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?
    private var watcherDebounceTask: Task<Void, Never>?
    private var reloadQueued: Bool = false
    private var reloadQueuedForce: Bool = false
    private var lastConfigModDate: Date?
    private var dismissedTrinityTimestamps: [String: Double] = [:]
    private var trinityArchiveOverrides: [String: Bool] = [:]
    private var manualUnarchiveTimestamps: [String: Double] = [:]

    private static let trinityArchiveDefaultsKey = "TriSwarmBar.trinityArchiveOverrides"
    private static let manualUnarchiveDefaultsKey = "TriSwarmBar.manualUnarchiveTimestamps"

    var unarchivedSessions: [SwarmState] {
        sessions.filter { !$0.isArchived }
    }

    var archivedSessions: [SwarmState] {
        sessions.filter { $0.isArchived }
    }

    var filteredSessions: [SwarmState] {
        let base = (sessionFilter == .archivedOnly) ? archivedSessions : unarchivedSessions
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter { item in
            item.title.localizedCaseInsensitiveContains(q)
                || item.sessionId.localizedCaseInsensitiveContains(q)
                || (item.workspacePath?.localizedCaseInsensitiveContains(q) ?? false)
                || item.currentStage.title.localizedCaseInsensitiveContains(q)
                || item.status.badgeLabel.localizedCaseInsensitiveContains(q)
        }
    }

    var hudSessions: [SwarmState] {
        unarchivedSessions
    }

    var displayedSession: SwarmState {
        if let selected = selectedSessionId,
           let match = sessions.first(where: { $0.sessionId == selected }) {
            return match
        }
        return unarchivedSessions.first ?? SwarmState.idle(tier: activeTier)
    }

    var currentSessionIndex: Int? {
        guard !hudSessions.isEmpty else { return nil }
        let currentId = displayedSession.sessionId
        return hudSessions.firstIndex(where: { $0.sessionId == currentId })
    }

    var activeSessionCount: Int {
        unarchivedSessions.filter { $0.isActive }.count
    }

    var otherActiveSessionCount: Int {
        let totalActive = activeSessionCount
        return (displayedSession.isActive && !displayedSession.isArchived) ? max(0, totalActive - 1) : totalActive
    }

    var anySessionWorkerActive: Bool {
        unarchivedSessions.contains { $0.anyWorkerActive }
    }

    var hasCompletedSessions: Bool {
        sessions.contains { !$0.isActive }
    }

    init() {
        let envStateDir = ProcessInfo.processInfo.environment["TRI_SWARM_STATE_DIR"]
        self.stateRootURL = envStateDir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tri-swarm", isDirectory: true)
        self.sessionsDirURL = stateRootURL.appendingPathComponent("sessions", isDirectory: true)
        self.legacyStateFileURL = stateRootURL.appendingPathComponent("state.json")
        self.brainDirURL = envStateDir == nil
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
            : nil
        self.persistArchivePrefs = (envStateDir == nil)
        if envStateDir == nil {
            if let saved = UserDefaults.standard.dictionary(forKey: Self.trinityArchiveDefaultsKey) as? [String: Bool] {
                self.trinityArchiveOverrides = saved
            }
            if let savedUnarch = UserDefaults.standard.dictionary(forKey: Self.manualUnarchiveDefaultsKey) as? [String: Double] {
                self.manualUnarchiveTimestamps = savedUnarch
            }
        }

        let envConfig = ProcessInfo.processInfo.environment["TRI_SWARM_CONFIG"]
        self.configFileURL = envConfig.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/tri-swarm/config.json")

        let loadedCfg = Self.readConfig(from: configFileURL)
        self.activeTier = loadedCfg.activeTier
        self.codexSpeed = loadedCfg.codexSpeed ?? .fast
        self.roleOverrides = loadedCfg.roleOverrides ?? [:]
        self.refreshInterval = RefreshInterval.from(seconds: loadedCfg.refreshIntervalSeconds)
        let rawSessions = Self.readAllSessions(
            sessionsDir: sessionsDirURL,
            legacyFile: legacyStateFileURL,
            brainDir: brainDirURL,
            fallbackTier: loadedCfg.activeTier
        )
        self.sessions = applyArchivePolicy(rawSessions)
    }

    func startMonitoring() {
        reloadAll(force: true)
        setupDirectoryWatcher(for: sessionsDirURL)
        setupDirectoryWatcher(for: stateRootURL)
        setupDirectoryWatcher(for: configFileURL.deletingLastPathComponent())
        reschedulePollTimer()
        startHourlyAutoArchiveTimer()
        runAutoArchiveSweep()
    }

    private func startHourlyAutoArchiveTimer() {
        autoArchiveTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.autoArchiveCheckInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runAutoArchiveSweep()
            }
        }
        timer.tolerance = 300
        autoArchiveTimer = timer
    }

    private func reschedulePollTimer() {
        pollTimer?.invalidate()
        let interval = TimeInterval(refreshInterval.rawValue)
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadAll(force: false)
            }
        }
        timer.tolerance = interval * 0.2
        pollTimer = timer
    }

    func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
        autoArchiveTimer?.invalidate()
        autoArchiveTimer = nil
        watcherDebounceTask?.cancel()
        watcherDebounceTask = nil
        reloadTask?.cancel()
        reloadTask = nil
        demoTask?.cancel()
        demoTask = nil
        for source in dirWatchers {
            source.cancel()
        }
        dirWatchers.removeAll()
    }

    private func scheduleWatcherReload() {
        watcherDebounceTask?.cancel()
        watcherDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.reloadAll(force: true)
        }
    }

    func reloadAll(force: Bool = false) {
        if isDemoRunning { return }

        if reloadTask != nil {
            reloadQueued = true
            if force { reloadQueuedForce = true }
            return
        }

        let sessionsDir = sessionsDirURL
        let legacyFile = legacyStateFileURL
        let brainDir = brainDirURL
        let configURL = configFileURL
        let prevCfgMod = lastConfigModDate
        let fallbackTier = activeTier
        let forcePID = force || hasAnyDeadWorkerPID()

        reloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await self.loader.loadIfNeeded(
                sessionsDir: sessionsDir,
                legacyFile: legacyFile,
                brainDir: brainDir,
                configURL: configURL,
                prevConfigModDate: prevCfgMod,
                fallbackTier: fallbackTier,
                force: forcePID
            )
            self.reloadTask = nil

            if !self.isDemoRunning {
                if let cfg = snapshot.config {
                    self.lastConfigModDate = snapshot.configModDate
                    if self.activeTier != cfg.activeTier {
                        self.activeTier = cfg.activeTier
                    }
                    let nextSpeed = cfg.codexSpeed ?? .fast
                    if self.codexSpeed != nextSpeed {
                        self.codexSpeed = nextSpeed
                    }
                    let nextOverrides = cfg.roleOverrides ?? [:]
                    if self.roleOverrides != nextOverrides {
                        self.roleOverrides = nextOverrides
                    }
                    let nextInterval = RefreshInterval.from(seconds: cfg.refreshIntervalSeconds)
                    if self.refreshInterval != nextInterval {
                        self.refreshInterval = nextInterval
                        self.reschedulePollTimer()
                    }
                }

                if let loaded = snapshot.sessions {
                    let visibleLoaded = loaded.filter { sess in
                        if let dismissedAt = self.dismissedTrinityTimestamps[sess.sessionId] {
                            return sess.updatedAt > dismissedAt
                        }
                        return true
                    }
                    let withArchive = self.applyArchivePolicy(visibleLoaded)
                    if self.sessions != withArchive {
                        self.sessions = withArchive
                    }
                    if let pinned = self.selectedSessionId,
                       !withArchive.contains(where: { $0.sessionId == pinned }) {
                        self.selectedSessionId = nil
                    }
                }
            }

            if self.reloadQueued {
                let nextForce = self.reloadQueuedForce
                self.reloadQueued = false
                self.reloadQueuedForce = false
                self.reloadAll(force: nextForce)
            }
        }
    }

    func setRefreshInterval(_ interval: RefreshInterval) {
        refreshInterval = interval
        reschedulePollTimer()
        var cfg = Self.readConfig(from: configFileURL)
        cfg.refreshIntervalSeconds = interval.rawValue
        Self.atomicWriteJSON(cfg, to: configFileURL)
    }

    func setTier(_ tier: Tier) {
        activeTier = tier
        roleOverrides = [:]
        var cfg = Self.readConfig(from: configFileURL)
        cfg.activeTier = tier
        cfg.codexSpeed = codexSpeed
        cfg.roleOverrides = [:]
        Self.atomicWriteJSON(cfg, to: configFileURL)
    }

    func setCodexSpeed(_ speed: CodexSpeed) {
        codexSpeed = speed
        var nextOverrides = roleOverrides
        for key in Array(nextOverrides.keys) {
            nextOverrides[key]?.speedTier = nil
        }
        nextOverrides = nextOverrides.filter { _, v in
            v.provider != nil || v.model != nil || v.reasoningEffort != nil || v.speedTier != nil
        }
        roleOverrides = nextOverrides
        var cfg = Self.readConfig(from: configFileURL)
        cfg.codexSpeed = speed
        cfg.roleOverrides = nextOverrides
        Self.atomicWriteJSON(cfg, to: configFileURL)
    }

    func updateRole(
        _ role: LogicalRole,
        provider: RoleProvider,
        model: String,
        effort: ReasoningEffort?,
        speed: CodexSpeed?
    ) {
        var next = roleOverrides
        next[role.rawValue] = RoleOverride(
            provider: provider.rawValue,
            model: model,
            reasoningEffort: effort?.rawValue,
            speedTier: provider == .codex ? (speed ?? codexSpeed).rawValue : nil
        )
        roleOverrides = next
        var cfg = Self.readConfig(from: configFileURL)
        cfg.roleOverrides = next
        cfg.codexSpeed = codexSpeed
        Self.atomicWriteJSON(cfg, to: configFileURL)
    }

    func resetRoleOverrides(_ role: LogicalRole? = nil) {
        if let role {
            roleOverrides.removeValue(forKey: role.rawValue)
        } else {
            roleOverrides = [:]
        }
        var cfg = Self.readConfig(from: configFileURL)
        cfg.roleOverrides = roleOverrides
        Self.atomicWriteJSON(cfg, to: configFileURL)
    }

    func effectiveRoleConfig(for role: LogicalRole, tier: Tier? = nil) -> RoleConfig {
        let t = tier ?? activeTier
        return RoleCatalog.resolve(role: role, tier: t, globalSpeed: codexSpeed, overrides: roleOverrides)
    }

    var anyRoleUsesCodex: Bool {
        LogicalRole.allCases.contains { effectiveRoleConfig(for: $0).provider == .codex }
    }

    func selectSession(_ id: String?) {
        selectedSessionId = id
    }

    func selectNextSession() {
        let list = hudSessions
        guard list.count > 1, let idx = currentSessionIndex else { return }
        let next = (idx + 1) % list.count
        selectedSessionId = list[next].sessionId
    }

    func selectPreviousSession() {
        let list = hudSessions
        guard list.count > 1, let idx = currentSessionIndex else { return }
        let prev = (idx - 1 + list.count) % list.count
        selectedSessionId = list[prev].sessionId
    }

    func setArchived(_ sessionId: String, archived: Bool) {
        let now = Date().timeIntervalSince1970
        guard let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) else { return }

        var updated = sessions
        updated[idx].archived = archived
        updated[idx].archivedAt = archived ? now : nil

        if archived {
            manualUnarchiveTimestamps.removeValue(forKey: sessionId)
        } else {
            manualUnarchiveTimestamps[sessionId] = updated[idx].updatedAt
        }
        if persistArchivePrefs {
            UserDefaults.standard.set(manualUnarchiveTimestamps, forKey: Self.manualUnarchiveDefaultsKey)
        }

        if sessionId.hasPrefix("trinity-") {
            trinityArchiveOverrides[sessionId] = archived
            if persistArchivePrefs {
                UserDefaults.standard.set(trinityArchiveOverrides, forKey: Self.trinityArchiveDefaultsKey)
            }
        } else if !isDemoRunning {
            let fileURL = sessionsDirURL.appendingPathComponent("\(sessionId).json")
            Task { [loader] in
                await loader.setSessionArchived(at: fileURL, archived: archived, archivedAt: archived ? now : nil)
            }
        }

        sessions = updated
        if archived && selectedSessionId == sessionId && sessionFilter == .unarchived {
            selectedSessionId = nil
        }
    }

    func runAutoArchiveSweep(now: TimeInterval = Date().timeIntervalSince1970) {
        if isDemoRunning { return }
        var changed = false
        var updated = sessions
        var nativeIDsToPersist: [String] = []
        var trinityChanged = false

        for idx in updated.indices {
            let sess = updated[idx]
            if sess.isArchived { continue }
            if let unarchTs = manualUnarchiveTimestamps[sess.sessionId], unarchTs == sess.updatedAt {
                continue
            }
            let isCompleted = sess.status == .completed
            let isStale = sess.updatedAt > 0 && (now - sess.updatedAt) >= Self.staleArchiveThreshold
            guard isCompleted || isStale else { continue }

            updated[idx].archived = true
            updated[idx].archivedAt = now
            changed = true

            if sess.sessionId.hasPrefix("trinity-") {
                trinityArchiveOverrides[sess.sessionId] = true
                trinityChanged = true
            } else {
                nativeIDsToPersist.append(sess.sessionId)
            }
        }

        guard changed else { return }

        if trinityChanged && persistArchivePrefs {
            UserDefaults.standard.set(trinityArchiveOverrides, forKey: Self.trinityArchiveDefaultsKey)
        }
        if !nativeIDsToPersist.isEmpty {
            let dir = sessionsDirURL
            Task { [loader] in
                for sid in nativeIDsToPersist {
                    let url = dir.appendingPathComponent("\(sid).json")
                    await loader.setSessionArchived(at: url, archived: true, archivedAt: now)
                }
            }
        }

        sessions = updated
        if let selected = selectedSessionId,
           sessionFilter == .unarchived,
           updated.first(where: { $0.sessionId == selected })?.isArchived == true {
            selectedSessionId = nil
        }
    }

    private func applyArchivePolicy(_ list: [SwarmState], now: TimeInterval = Date().timeIntervalSince1970) -> [SwarmState] {
        return list.map { sess in
            var copy = sess
            let manuallyUnarchived = manualUnarchiveTimestamps[sess.sessionId] == sess.updatedAt

            if sess.sessionId.hasPrefix("trinity-") {
                if let override = trinityArchiveOverrides[sess.sessionId] {
                    if override == false && sess.status == .completed && !manuallyUnarchived {
                        copy.archived = true
                    } else {
                        copy.archived = override
                    }
                } else if !manuallyUnarchived && (sess.status == .completed || (sess.updatedAt > 0 && (now - sess.updatedAt) >= Self.staleArchiveThreshold)) {
                    copy.archived = true
                } else {
                    copy.archived = false
                }
            } else if copy.archived == nil {
                if copy.status == .completed && !manuallyUnarchived {
                    copy.archived = true
                } else {
                    copy.archived = false
                }
            } else if copy.status == .completed && copy.archived != true && !manuallyUnarchived {
                copy.archived = true
            }
            return copy
        }
    }

    func openAccessibilitySettings() {
        AGYNavigator.openAccessibilitySettings()
    }

    func openInAGY(_ session: SwarmState) {
        let result = AGYNavigator.jumpToSession(session)
        switch result {
        case .switched:
            needsAccessibilityPermission = false
            navigationHint = nil
        case .activatedAppOnly:
            needsAccessibilityPermission = false
            navigationHint = "已打开 Antigravity（侧栏或搜索中未找到该会话）"
        case .needsAccessibility:
            needsAccessibilityPermission = true
            navigationHint = "需授予「辅助功能」权限才可自动切换会话"
        case .appNotFound:
            needsAccessibilityPermission = false
            navigationHint = "未在 /Applications 中找到 Antigravity.app"
        }
        if navigationHint != nil {
            let dismissAfter: Int = (result == .needsAccessibility) ? 12 : 5
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(dismissAfter))
                self?.navigationHint = nil
                if AGYNavigator.isAccessibilityTrusted {
                    self?.needsAccessibilityPermission = false
                }
            }
        }
    }

    func deleteSession(_ sessionId: String) {
        if isDemoRunning {
            sessions.removeAll { $0.sessionId == sessionId }
            if selectedSessionId == sessionId { selectedSessionId = nil }
            return
        }
        if sessionId.hasPrefix("trinity-") {
            if let match = sessions.first(where: { $0.sessionId == sessionId }) {
                dismissedTrinityTimestamps[sessionId] = match.updatedAt
            }
            if selectedSessionId == sessionId {
                selectedSessionId = nil
            }
            reloadAll(force: true)
            return
        }
        let jsonURL = sessionsDirURL.appendingPathComponent("\(sessionId).json")
        let lockURL = sessionsDirURL.appendingPathComponent("\(sessionId).lock")
        try? FileManager.default.removeItem(at: jsonURL)
        try? FileManager.default.removeItem(at: lockURL)
        if selectedSessionId == sessionId {
            selectedSessionId = nil
        }
        reloadAll(force: true)
    }

    func pruneCompletedSessions() {
        if isDemoRunning {
            sessions.removeAll { !$0.isActive }
            return
        }
        for sess in sessions where !sess.isActive {
            if sess.sessionId.hasPrefix("trinity-") {
                dismissedTrinityTimestamps[sess.sessionId] = sess.updatedAt
                continue
            }
            let jsonURL = sessionsDirURL.appendingPathComponent("\(sess.sessionId).json")
            let lockURL = sessionsDirURL.appendingPathComponent("\(sess.sessionId).lock")
            try? FileManager.default.removeItem(at: jsonURL)
            try? FileManager.default.removeItem(at: lockURL)
        }
        if let pinned = selectedSessionId,
           !sessions.contains(where: { $0.sessionId == pinned && $0.isActive }) {
            selectedSessionId = nil
        }
        reloadAll(force: true)
    }

    func resetState() {
        stopDemo()
        for sess in sessions where sess.sessionId.hasPrefix("trinity-") {
            dismissedTrinityTimestamps[sess.sessionId] = sess.updatedAt
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: sessionsDirURL, includingPropertiesForKeys: nil) {
            for f in files {
                try? FileManager.default.removeItem(at: f)
            }
        }
        try? FileManager.default.removeItem(at: legacyStateFileURL)
        selectedSessionId = nil
        sessions = []
        reloadAll(force: true)
    }

    func toggleDemoMode() {
        if isDemoRunning {
            stopDemo()
            reloadAll(force: true)
            return
        }

        isDemoRunning = true
        selectedSessionId = nil
        let tier = activeTier
        demoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let timeline: [(
                (WorkflowStage, [ModelBrand: (WorkerActivityState, String)], String, Int?),
                (WorkflowStage, [ModelBrand: (WorkerActivityState, String)], String, Int?)
            )] = [
                (
                    (.plan, [.gemini: (.working, "拆解支付重构"), .claude: (.working, "独立方案设计")], "双独立方案并行", nil),
                    (.intake, [.gemini: (.working, "分析首页需求")], "评估改版范围", nil)
                ),
                (
                    (.dev, [.claude: (.working, "前端状态面板"), .gpt: (.working, "支付网关后端")], "前后端并行开发", nil),
                    (.plan, [.gemini: (.working, "起草交互方案"), .claude: (.working, "独立视觉方案")], "双独立方案并行", nil)
                ),
                (
                    (.review, [.gpt: (.working, "第 1/2 轮审查")], "Codex 门禁审查", 1),
                    (.design, [.claude: (.working, "首页主视觉设计"), .gemini: (.working, "文案与交互顾问")], "前端设计打磨", nil)
                ),
                (
                    (.verify, [.gemini: (.working, "核实并交付")], "端到端核实完成", 1),
                    (.dev, [.claude: (.working, "组件与动效实现"), .gpt: (.working, "CMS 缓存接口")], "前后端并行开发", nil)
                )
            ]

            while !Task.isCancelled && self.isDemoRunning {
                for pair in timeline {
                    if Task.isCancelled || !self.isDemoRunning { break }
                    let s1 = Self.buildDemoSession(
                        id: "demo-pay",
                        title: "支付网关重构",
                        tier: tier,
                        stage: pair.0.0,
                        workers: pair.0.1,
                        detail: pair.0.2,
                        round: pair.0.3
                    )
                    let s2 = Self.buildDemoSession(
                        id: "demo-home",
                        title: "首页改版设计",
                        tier: .mid,
                        stage: pair.1.0,
                        workers: pair.1.1,
                        detail: pair.1.2,
                        round: pair.1.3
                    )
                    self.sessions = [s1, s2]
                    try? await Task.sleep(for: .seconds(2.4))
                }
            }
        }
    }

    func stopDemo() {
        demoTask?.cancel()
        demoTask = nil
        isDemoRunning = false
    }

    private static func buildDemoSession(
        id: String,
        title: String,
        tier: Tier,
        stage: WorkflowStage,
        workers: [ModelBrand: (WorkerActivityState, String)],
        detail: String,
        round: Int?
    ) -> SwarmState {
        var st = SwarmState.idle(tier: tier, sessionId: id)
        st.title = title
        st.status = .running
        st.startedAt = Date().timeIntervalSince1970 - 95
        st.updatedAt = Date().timeIntervalSince1970
        st.currentStage = stage

        let targetIdx = WorkflowStage.allCases.firstIndex(of: stage) ?? 0
        for (idx, s) in WorkflowStage.allCases.enumerated() {
            var info = st.stageInfo(for: s)
            if idx < targetIdx {
                info.status = .done
            } else if idx == targetIdx {
                info.status = .active
                info.detail = detail
            }
            if s == .review, let r = round {
                info.round = r
            }
            st.stages[s.rawValue] = info
        }
        for brand in ModelBrand.allCases {
            var w = WorkerInfo.empty(role: brand.defaultRole)
            if let pair = workers[brand] {
                w.state = pair.0
                w.task = pair.1
            }
            st.workers[brand.rawValue] = w
        }
        st.events = [
            SwarmEvent(
                timestamp: Date().timeIntervalSince1970,
                brand: workers.keys.first?.rawValue ?? "gemini",
                stage: stage.rawValue,
                message: detail
            )
        ]
        return st
    }

    private func setupDirectoryWatcher(for dirURL: URL) {
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let fd = open(dirURL.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: DispatchQueue.main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleWatcherReload()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        dirWatchers.append(source)
    }

    private func hasAnyDeadWorkerPID() -> Bool {
        for sess in sessions {
            for brand in ModelBrand.allCases {
                let info = sess.workerInfo(for: brand)
                if info.state == .working, let pid = info.pid, pid > 0 {
                    if kill(pid_t(pid), 0) != 0 && errno == ESRCH {
                        return true
                    }
                }
            }
        }
        return false
    }

    nonisolated private static func sanitizeDeadPIDs(_ input: SwarmState) -> SwarmState {
        var copy = input
        for brand in ModelBrand.allCases {
            var info = copy.workerInfo(for: brand)
            if info.state == .working, let pid = info.pid, pid > 0 {
                if kill(pid_t(pid), 0) != 0 && errno == ESRCH {
                    info.state = .idle
                    info.task = ""
                    info.pid = nil
                    copy.workers[brand.rawValue] = info
                }
            }
        }
        return copy
    }

    nonisolated private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    nonisolated private static func sessionsSignature(sessionsDir: URL, legacyFile: URL, brainDir: URL? = nil) -> String {
        var parts: [String] = []
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in urls where url.pathExtension == "json" {
                let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let ts = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let sz = vals?.fileSize ?? 0
                parts.append("\(url.lastPathComponent):\(ts):\(sz)")
            }
        }
        if parts.isEmpty, let mod = modificationDate(of: legacyFile) {
            parts.append("legacy:\(mod.timeIntervalSince1970)")
        }
        if let brainDir,
           let dirs = try? FileManager.default.contentsOfDirectory(
               at: brainDir,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           ) {
            for dir in dirs {
                let wf = dir.appendingPathComponent("trinity_workflow.json")
                if let vals = try? wf.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                   let mod = vals.contentModificationDate {
                    let sz = vals.fileSize ?? 0
                    parts.append("trinity:\(dir.lastPathComponent):\(mod.timeIntervalSince1970):\(sz)")
                }
            }
        }
        return parts.sorted().joined(separator: "|")
    }

    nonisolated static func readConfig(from url: URL) -> UserConfig {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(UserConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    nonisolated static func readAllSessions(
        sessionsDir: URL,
        legacyFile: URL,
        brainDir: URL? = nil,
        fallbackTier: Tier
    ) -> [SwarmState] {
        var list: [SwarmState] = []
        var coveredConvIds: Set<String> = []
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for url in urls where url.pathExtension == "json" {
                if let data = try? Data(contentsOf: url),
                   var decoded = try? JSONDecoder().decode(SwarmState.self, from: data) {
                    if decoded.sessionId.isEmpty {
                        decoded.sessionId = url.deletingPathExtension().lastPathComponent
                    }
                    for cid in decoded.conversationIds ?? [] {
                        coveredConvIds.insert(cid)
                    }
                    list.append(sanitizeDeadPIDs(decoded))
                }
            }
        }

        if list.isEmpty,
           let data = try? Data(contentsOf: legacyFile),
           var legacy = try? JSONDecoder().decode(SwarmState.self, from: data),
           legacy.status != .idle {
            if legacy.sessionId.isEmpty { legacy.sessionId = "legacy" }
            for cid in legacy.conversationIds ?? [] {
                coveredConvIds.insert(cid)
            }
            list.append(sanitizeDeadPIDs(legacy))
        }

        if let brainDir {
            let trinityList = readTrinitySessions(brainDir: brainDir, excludingConversationIds: coveredConvIds)
            list.append(contentsOf: trinityList)
        }

        list.sort { a, b in
            if a.isActive != b.isActive {
                return a.isActive && !b.isActive
            }
            return a.updatedAt > b.updatedAt
        }
        return list
    }

    private struct TrinityNode: Decodable {
        let id: String
        let stage: Int
        let lane: String
        let title: String
        let status: String
        let summary: String?
        let updatedAt: String?

        enum CodingKeys: String, CodingKey {
            case id, stage, lane, title, status, summary
            case updatedAt = "updated_at"
        }
    }

    private struct TrinityWorkflowDoc: Decodable {
        let workflowType: String?
        let conversationId: String?
        let title: String?
        let createdAt: String?
        let updatedAt: String?
        let progressPercent: Int?
        let currentStage: Int?
        let currentStageLabel: String?
        let nodes: [TrinityNode]?

        enum CodingKeys: String, CodingKey {
            case workflowType = "workflow_type"
            case conversationId = "conversation_id"
            case title
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case progressPercent = "progress_percent"
            case currentStage = "current_stage"
            case currentStageLabel = "current_stage_label"
            case nodes
        }
    }

    nonisolated private static func parseISO8601(_ str: String?) -> Double {
        guard let str, !str.isEmpty else { return 0 }
        let fmtFrac = ISO8601DateFormatter()
        fmtFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmtFrac.date(from: str) { return d.timeIntervalSince1970 }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: str)?.timeIntervalSince1970 ?? 0
    }

    nonisolated private static func readTrinitySessions(
        brainDir: URL,
        excludingConversationIds: Set<String>
    ) -> [SwarmState] {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: brainDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var result: [SwarmState] = []
        let decoder = JSONDecoder()
        for dir in dirs {
            let wfURL = dir.appendingPathComponent("trinity_workflow.json")
            guard let data = try? Data(contentsOf: wfURL),
                  let doc = try? decoder.decode(TrinityWorkflowDoc.self, from: data) else {
                continue
            }
            let convId = (doc.conversationId?.isEmpty == false) ? doc.conversationId! : dir.lastPathComponent
            if excludingConversationIds.contains(convId) {
                continue
            }

            let nodes = doc.nodes ?? []
            let createdTs = parseISO8601(doc.createdAt)
            let updatedTs = max(parseISO8601(doc.updatedAt), modificationDate(of: wfURL)?.timeIntervalSince1970 ?? 0)

            var st = SwarmState.idle(tier: .max, sessionId: "trinity-\(convId)")
            st.title = (doc.title?.isEmpty == false) ? doc.title! : "Trinity Swarm"
            st.workspacePath = "trinity-swarm"
            st.conversationIds = [convId]
            st.startedAt = createdTs > 0 ? createdTs : updatedTs
            st.updatedAt = updatedTs

            let hasWaiting = nodes.contains { $0.status == "waiting_user" }
            let hasRunning = nodes.contains { $0.status == "running" || $0.status == "changes_requested" }
            let nonSkipped = nodes.filter { $0.status != "skipped" }
            let allDone = !nonSkipped.isEmpty && nonSkipped.allSatisfy { $0.status == "done" }

            if hasWaiting {
                st.status = .waitingApproval
            } else if allDone || (doc.progressPercent ?? 0) >= 100 {
                st.status = .completed
            } else if hasRunning || nodes.contains(where: { $0.status == "done" }) {
                st.status = .running
            } else {
                st.status = .idle
            }

            func stageStatus(forStageNumbers nums: [Int], fallbackCurrent: Int) -> StageStatus {
                let matching = nodes.filter { nums.contains($0.stage) }
                if matching.isEmpty { return .pending }
                if matching.contains(where: { $0.status == "running" || $0.status == "waiting_user" || $0.status == "changes_requested" }) {
                    return .active
                }
                let relevant = matching.filter { $0.status != "skipped" }
                if !relevant.isEmpty && relevant.allSatisfy({ $0.status == "done" }) {
                    return .done
                }
                if matching.allSatisfy({ $0.status == "skipped" }) && fallbackCurrent > (nums.max() ?? 0) {
                    return .done
                }
                return .pending
            }

            let curNum = doc.currentStage ?? 1
            let sIntake: StageStatus = (curNum > 1 || nodes.first(where: { $0.id == "coord-plan" })?.status == "done") ? .done : .active
            let sPlan = stageStatus(forStageNumbers: [1, 2], fallbackCurrent: curNum)
            let sDesign = stageStatus(forStageNumbers: [3], fallbackCurrent: curNum)
            let sDev = stageStatus(forStageNumbers: [4], fallbackCurrent: curNum)
            let sReview = stageStatus(forStageNumbers: [5], fallbackCurrent: curNum)
            let sVerify = stageStatus(forStageNumbers: [6], fallbackCurrent: curNum)

            let mappedStages: [(WorkflowStage, StageStatus)] = [
                (.intake, sIntake),
                (.plan, sPlan),
                (.design, sDesign),
                (.dev, sDev),
                (.review, sReview),
                (.verify, sVerify),
            ]
            for (wfStage, status) in mappedStages {
                var info = st.stageInfo(for: wfStage)
                info.status = status
                info.updatedAt = updatedTs
                st.stages[wfStage.rawValue] = info
            }
            if let activeStage = mappedStages.last(where: { $0.1 == .active })?.0 {
                st.currentStage = activeStage
            } else if let doneStage = mappedStages.last(where: { $0.1 == .done })?.0 {
                st.currentStage = doneStage
            } else {
                st.currentStage = .intake
            }

            if let runningCoord = nodes.first(where: { $0.lane == "coordinator" && $0.status == "running" }) {
                st.workers["gemini"]?.state = .working
                st.workers["gemini"]?.task = runningCoord.title
            }
            if let runningClaude = nodes.first(where: { $0.lane == "claude" && $0.status == "running" }) {
                st.workers["claude"]?.state = .working
                st.workers["claude"]?.task = runningClaude.title
            }
            if let runningGPT = nodes.first(where: { ($0.lane == "astra" || $0.lane == "sol") && $0.status == "running" }) {
                st.workers["gpt"]?.state = .working
                st.workers["gpt"]?.task = runningGPT.title
            }

            let evs = nodes.compactMap { node -> SwarmEvent? in
                let ts = parseISO8601(node.updatedAt)
                guard ts > 0 else { return nil }
                let msg = (node.summary?.isEmpty == false) ? node.summary! : node.title
                let brand: String
                switch node.lane {
                case "coordinator": brand = "gemini"
                case "claude": brand = "claude"
                case "astra", "sol": brand = "gpt"
                default: brand = "system"
                }
                return SwarmEvent(timestamp: ts, brand: brand, stage: "stage\(node.stage)", message: msg)
            }.sorted { $0.timestamp < $1.timestamp }
            st.events = Array(evs.suffix(6))

            result.append(st)
        }
        return result
    }

    nonisolated private static func atomicWriteJSON<T: Encodable>(_ value: T, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard var data = try? encoder.encode(value) else { return }
        data.append(0x0A)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    nonisolated static func parseTrinityWorkflow(
        at wfURL: URL,
        dirName: String,
        fallbackModDate: TimeInterval,
        decoder: JSONDecoder,
        fmtFrac: ISO8601DateFormatter,
        fmtPlain: ISO8601DateFormatter
    ) -> SwarmState? {
        guard let data = try? Data(contentsOf: wfURL),
              let doc = try? decoder.decode(TrinityWorkflowDoc.self, from: data) else {
            return nil
        }
        let convId = (doc.conversationId?.isEmpty == false) ? doc.conversationId! : dirName
        let nodes = doc.nodes ?? []

        func parseISO(_ str: String?) -> Double {
            guard let str, !str.isEmpty else { return 0 }
            if let d = fmtFrac.date(from: str) { return d.timeIntervalSince1970 }
            return fmtPlain.date(from: str)?.timeIntervalSince1970 ?? 0
        }

        let createdTs = parseISO(doc.createdAt)
        let updatedTs = max(parseISO(doc.updatedAt), fallbackModDate)

        var st = SwarmState.idle(tier: .max, sessionId: "trinity-\(convId)")
        st.title = (doc.title?.isEmpty == false) ? doc.title! : "Trinity Swarm"
        st.workspacePath = "trinity-swarm"
        st.conversationIds = [convId]
        st.startedAt = createdTs > 0 ? createdTs : updatedTs
        st.updatedAt = updatedTs

        let hasWaiting = nodes.contains { $0.status == "waiting_user" }
        let hasRunning = nodes.contains { $0.status == "running" || $0.status == "changes_requested" }
        let nonSkipped = nodes.filter { $0.status != "skipped" }
        let allDone = !nonSkipped.isEmpty && nonSkipped.allSatisfy { $0.status == "done" }

        if hasWaiting {
            st.status = .waitingApproval
        } else if allDone || (doc.progressPercent ?? 0) >= 100 {
            st.status = .completed
        } else if hasRunning || nodes.contains(where: { $0.status == "done" }) {
            st.status = .running
        } else {
            st.status = .idle
        }

        func stageStatus(forStageNumbers nums: [Int], fallbackCurrent: Int) -> StageStatus {
            let matching = nodes.filter { nums.contains($0.stage) }
            if matching.isEmpty { return .pending }
            if matching.contains(where: { $0.status == "running" || $0.status == "waiting_user" || $0.status == "changes_requested" }) {
                return .active
            }
            let relevant = matching.filter { $0.status != "skipped" }
            if !relevant.isEmpty && relevant.allSatisfy({ $0.status == "done" }) {
                return .done
            }
            if matching.allSatisfy({ $0.status == "skipped" }) && fallbackCurrent > (nums.max() ?? 0) {
                return .done
            }
            return .pending
        }

        let curNum = doc.currentStage ?? 1
        let sIntake: StageStatus = (curNum > 1 || nodes.first(where: { $0.id == "coord-plan" })?.status == "done") ? .done : .active
        let sPlan = stageStatus(forStageNumbers: [1, 2], fallbackCurrent: curNum)
        let sDesign = stageStatus(forStageNumbers: [3], fallbackCurrent: curNum)
        let sDev = stageStatus(forStageNumbers: [4], fallbackCurrent: curNum)
        let sReview = stageStatus(forStageNumbers: [5], fallbackCurrent: curNum)
        let sVerify = stageStatus(forStageNumbers: [6], fallbackCurrent: curNum)

        let mappedStages: [(WorkflowStage, StageStatus)] = [
            (.intake, sIntake),
            (.plan, sPlan),
            (.design, sDesign),
            (.dev, sDev),
            (.review, sReview),
            (.verify, sVerify),
        ]
        for (wfStage, status) in mappedStages {
            var info = st.stageInfo(for: wfStage)
            info.status = status
            info.updatedAt = updatedTs
            st.stages[wfStage.rawValue] = info
        }
        if let activeStage = mappedStages.last(where: { $0.1 == .active })?.0 {
            st.currentStage = activeStage
        } else if let doneStage = mappedStages.last(where: { $0.1 == .done })?.0 {
            st.currentStage = doneStage
        } else {
            st.currentStage = .intake
        }

        if let runningCoord = nodes.first(where: { $0.lane == "coordinator" && $0.status == "running" }) {
            st.workers["gemini"]?.state = .working
            st.workers["gemini"]?.task = runningCoord.title
        }
        if let runningClaude = nodes.first(where: { $0.lane == "claude" && $0.status == "running" }) {
            st.workers["claude"]?.state = .working
            st.workers["claude"]?.task = runningClaude.title
        }
        if let runningGPT = nodes.first(where: { ($0.lane == "astra" || $0.lane == "sol") && $0.status == "running" }) {
            st.workers["gpt"]?.state = .working
            st.workers["gpt"]?.task = runningGPT.title
        }

        let evs = nodes.compactMap { node -> SwarmEvent? in
            let ts = parseISO(node.updatedAt)
            guard ts > 0 else { return nil }
            let msg = (node.summary?.isEmpty == false) ? node.summary! : node.title
            let brand: String
            switch node.lane {
            case "coordinator": brand = "gemini"
            case "claude": brand = "claude"
            case "astra", "sol": brand = "gpt"
            default: brand = "system"
            }
            return SwarmEvent(timestamp: ts, brand: brand, stage: "stage\(node.stage)", message: msg)
        }.sorted { $0.timestamp < $1.timestamp }
        st.events = Array(evs.suffix(6))

        return st
    }
}

private struct ReloadSnapshot: Sendable {
    var config: UserConfig?
    var configModDate: Date?
    var sessions: [SwarmState]?
}

private actor SessionLoader {
    private struct CachedSession {
        let modTime: TimeInterval
        let fileSize: Int
        let state: SwarmState
    }

    private var nativeCache: [String: CachedSession] = [:]
    private var trinityCache: [String: CachedSession] = [:]
    private var knownTrinityDirs: [URL] = []
    private var lastBrainDirModDate: Date?
    private var lastFullBrainScanAt: TimeInterval = 0
    private var lastSignature: String = ""

    private let decoder = JSONDecoder()
    private let fmtFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let fmtPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    func loadIfNeeded(
        sessionsDir: URL,
        legacyFile: URL,
        brainDir: URL?,
        configURL: URL,
        prevConfigModDate: Date?,
        fallbackTier: Tier,
        force: Bool
    ) -> ReloadSnapshot {
        var snapshot = ReloadSnapshot()

        let cfgMod = (try? FileManager.default.attributesOfItem(atPath: configURL.path)[.modificationDate]) as? Date
        if force || cfgMod != prevConfigModDate {
            snapshot.configModDate = cfgMod
            snapshot.config = StateStore.readConfig(from: configURL)
        }

        let fm = FileManager.default
        var sigParts: [String] = []
        var nativeFiles: [(URL, TimeInterval, Int)] = []

        if let urls = try? fm.contentsOfDirectory(
            at: sessionsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in urls where url.pathExtension == "json" {
                let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let ts = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let sz = vals?.fileSize ?? 0
                nativeFiles.append((url, ts, sz))
                sigParts.append("\(url.lastPathComponent):\(ts):\(sz)")
            }
        }

        if nativeFiles.isEmpty,
           let mod = (try? fm.attributesOfItem(atPath: legacyFile.path)[.modificationDate]) as? Date {
            sigParts.append("legacy:\(mod.timeIntervalSince1970)")
        }

        var trinityFiles: [(URL, String, TimeInterval, Int)] = []
        if let brainDir {
            let now = Date().timeIntervalSince1970
            let brainMod = (try? fm.attributesOfItem(atPath: brainDir.path)[.modificationDate]) as? Date
            if force || lastBrainDirModDate == nil || brainMod != lastBrainDirModDate || (now - lastFullBrainScanAt) > 15 {
                lastBrainDirModDate = brainMod
                lastFullBrainScanAt = now
                if let dirs = try? fm.contentsOfDirectory(
                    at: brainDir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) {
                    var found: [URL] = []
                    for dir in dirs {
                        let wf = dir.appendingPathComponent("trinity_workflow.json")
                        if fm.fileExists(atPath: wf.path) {
                            found.append(dir)
                        }
                    }
                    knownTrinityDirs = found
                }
            }
            for dir in knownTrinityDirs {
                let wf = dir.appendingPathComponent("trinity_workflow.json")
                if let vals = try? wf.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                   let mod = vals.contentModificationDate {
                    let ts = mod.timeIntervalSince1970
                    let sz = vals.fileSize ?? 0
                    trinityFiles.append((wf, dir.lastPathComponent, ts, sz))
                    sigParts.append("trinity:\(dir.lastPathComponent):\(ts):\(sz)")
                }
            }
        }

        let signature = sigParts.sorted().joined(separator: "|")
        guard force || signature != lastSignature else {
            return snapshot
        }
        lastSignature = signature

        var list: [SwarmState] = []
        var coveredConvIds: Set<String> = []
        var seenNativeKeys: Set<String> = []

        for (url, ts, sz) in nativeFiles {
            let key = url.path
            seenNativeKeys.insert(key)
            let decodedState: SwarmState?
            if let cached = nativeCache[key], cached.modTime == ts, cached.fileSize == sz {
                decodedState = cached.state
            } else if let data = try? Data(contentsOf: url),
                      var decoded = try? decoder.decode(SwarmState.self, from: data) {
                if decoded.sessionId.isEmpty {
                    decoded.sessionId = url.deletingPathExtension().lastPathComponent
                }
                nativeCache[key] = CachedSession(modTime: ts, fileSize: sz, state: decoded)
                decodedState = decoded
            } else {
                decodedState = nil
            }
            if let st = decodedState {
                for cid in st.conversationIds ?? [] {
                    coveredConvIds.insert(cid)
                }
                list.append(Self.sanitizeDeadPIDs(st))
            }
        }
        nativeCache = nativeCache.filter { seenNativeKeys.contains($0.key) }

        if list.isEmpty,
           let data = try? Data(contentsOf: legacyFile),
           var legacy = try? decoder.decode(SwarmState.self, from: data),
           legacy.status != .idle {
            if legacy.sessionId.isEmpty { legacy.sessionId = "legacy" }
            for cid in legacy.conversationIds ?? [] {
                coveredConvIds.insert(cid)
            }
            list.append(Self.sanitizeDeadPIDs(legacy))
        }

        var seenTrinityKeys: Set<String> = []
        for (wf, dirName, ts, sz) in trinityFiles {
            let key = wf.path
            seenTrinityKeys.insert(key)
            let parsed: SwarmState?
            if let cached = trinityCache[key], cached.modTime == ts, cached.fileSize == sz {
                parsed = cached.state
            } else if let fresh = StateStore.parseTrinityWorkflow(
                at: wf,
                dirName: dirName,
                fallbackModDate: ts,
                decoder: decoder,
                fmtFrac: fmtFrac,
                fmtPlain: fmtPlain
            ) {
                trinityCache[key] = CachedSession(modTime: ts, fileSize: sz, state: fresh)
                parsed = fresh
            } else {
                parsed = nil
            }
            if let st = parsed {
                let isCovered = (st.conversationIds ?? []).contains(where: { coveredConvIds.contains($0) })
                if !isCovered {
                    list.append(st)
                }
            }
        }
        trinityCache = trinityCache.filter { seenTrinityKeys.contains($0.key) }

        list.sort { a, b in
            if a.isActive != b.isActive {
                return a.isActive && !b.isActive
            }
            return a.updatedAt > b.updatedAt
        }
        snapshot.sessions = list
        return snapshot
    }

    func setSessionArchived(at url: URL, archived: Bool, archivedAt: Double?) {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return
        }
        obj["archived"] = archived
        if let archivedAt {
            obj["archivedAt"] = archivedAt
        } else {
            obj.removeValue(forKey: "archivedAt")
        }
        guard var outData = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        outData.append(0x0A)
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try outData.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            nativeCache.removeValue(forKey: url.path)
            lastSignature = ""
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private static func sanitizeDeadPIDs(_ input: SwarmState) -> SwarmState {
        var copy = input
        for brand in ModelBrand.allCases {
            var info = copy.workerInfo(for: brand)
            if info.state == .working, let pid = info.pid, pid > 0 {
                if kill(pid_t(pid), 0) != 0 && errno == ESRCH {
                    info.state = .idle
                    info.task = ""
                    info.pid = nil
                    copy.workers[brand.rawValue] = info
                }
            }
        }
        return copy
    }
}
