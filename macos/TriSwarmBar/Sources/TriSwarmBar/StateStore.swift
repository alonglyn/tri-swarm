import Darwin
import Foundation

@MainActor
final class StateStore: ObservableObject {
    @Published var sessions: [SwarmState] = []
    @Published var selectedSessionId: String? = nil
    @Published var activeTier: Tier
    @Published var isFloatingVisible: Bool = true
    @Published var isDemoRunning: Bool = false

    let stateRootURL: URL
    let sessionsDirURL: URL
    let legacyStateFileURL: URL
    let configFileURL: URL

    private var dirWatchers: [DispatchSourceFileSystemObject] = []
    private var watcherFDs: [Int32] = []
    private var pollTimer: Timer?
    private var demoTask: Task<Void, Never>?
    private var lastSessionsSignature: String = ""
    private var lastConfigModDate: Date?

    var displayedSession: SwarmState {
        if let selected = selectedSessionId,
           let match = sessions.first(where: { $0.sessionId == selected }) {
            return match
        }
        return sessions.first ?? SwarmState.idle(tier: activeTier)
    }

    var currentSessionIndex: Int? {
        guard !sessions.isEmpty else { return nil }
        let currentId = displayedSession.sessionId
        return sessions.firstIndex(where: { $0.sessionId == currentId })
    }

    var activeSessionCount: Int {
        sessions.filter { $0.isActive }.count
    }

    var otherActiveSessionCount: Int {
        let totalActive = activeSessionCount
        return displayedSession.isActive ? max(0, totalActive - 1) : totalActive
    }

    var anySessionWorkerActive: Bool {
        sessions.contains { $0.anyWorkerActive }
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

        let envConfig = ProcessInfo.processInfo.environment["TRI_SWARM_CONFIG"]
        self.configFileURL = envConfig.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/tri-swarm/config.json")

        let loadedTier = Self.readConfig(from: configFileURL).activeTier
        self.activeTier = loadedTier
        self.sessions = Self.readAllSessions(
            sessionsDir: sessionsDirURL,
            legacyFile: legacyStateFileURL,
            fallbackTier: loadedTier
        )
    }

    func startMonitoring() {
        reloadAll(force: true)
        setupDirectoryWatcher(for: sessionsDirURL)
        setupDirectoryWatcher(for: stateRootURL)
        setupDirectoryWatcher(for: configFileURL.deletingLastPathComponent())

        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadAll(force: false)
            }
        }
    }

    func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
        demoTask?.cancel()
        demoTask = nil
        for source in dirWatchers {
            source.cancel()
        }
        dirWatchers.removeAll()
        for fd in watcherFDs where fd >= 0 {
            close(fd)
        }
        watcherFDs.removeAll()
    }

    func reloadAll(force: Bool = false) {
        if isDemoRunning { return }

        let cfgMod = Self.modificationDate(of: configFileURL)
        if force || cfgMod != lastConfigModDate {
            lastConfigModDate = cfgMod
            activeTier = Self.readConfig(from: configFileURL).activeTier
        }

        let signature = Self.sessionsSignature(sessionsDir: sessionsDirURL, legacyFile: legacyStateFileURL)
        if force || signature != lastSessionsSignature || hasAnyDeadWorkerPID() {
            lastSessionsSignature = signature
            let loaded = Self.readAllSessions(
                sessionsDir: sessionsDirURL,
                legacyFile: legacyStateFileURL,
                fallbackTier: activeTier
            )
            sessions = loaded
            if let pinned = selectedSessionId,
               !loaded.contains(where: { $0.sessionId == pinned }) {
                selectedSessionId = nil
            }
        }
    }

    func setTier(_ tier: Tier) {
        activeTier = tier
        var cfg = Self.readConfig(from: configFileURL)
        cfg.activeTier = tier
        Self.atomicWriteJSON(cfg, to: configFileURL)
    }

    func selectSession(_ id: String?) {
        selectedSessionId = id
    }

    func selectNextSession() {
        guard sessions.count > 1, let idx = currentSessionIndex else { return }
        let next = (idx + 1) % sessions.count
        selectedSessionId = sessions[next].sessionId
    }

    func selectPreviousSession() {
        guard sessions.count > 1, let idx = currentSessionIndex else { return }
        let prev = (idx - 1 + sessions.count) % sessions.count
        selectedSessionId = sessions[prev].sessionId
    }

    func deleteSession(_ sessionId: String) {
        if isDemoRunning {
            sessions.removeAll { $0.sessionId == sessionId }
            if selectedSessionId == sessionId { selectedSessionId = nil }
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
        watcherFDs.append(fd)

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadAll(force: true)
            }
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

    nonisolated private static func sessionsSignature(sessionsDir: URL, legacyFile: URL) -> String {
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
        fallbackTier: Tier
    ) -> [SwarmState] {
        var list: [SwarmState] = []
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
                    list.append(sanitizeDeadPIDs(decoded))
                }
            }
        }

        if list.isEmpty,
           let data = try? Data(contentsOf: legacyFile),
           var legacy = try? JSONDecoder().decode(SwarmState.self, from: data),
           legacy.status != .idle {
            if legacy.sessionId.isEmpty { legacy.sessionId = "legacy" }
            list.append(sanitizeDeadPIDs(legacy))
        }

        list.sort { a, b in
            if a.isActive != b.isActive {
                return a.isActive && !b.isActive
            }
            return a.updatedAt > b.updatedAt
        }
        return list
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
}
