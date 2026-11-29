import Darwin
import Foundation

@MainActor
final class StateStore: ObservableObject {
    @Published var state: SwarmState
    @Published var activeTier: Tier
    @Published var isFloatingVisible: Bool = true
    @Published var isDemoRunning: Bool = false

    let stateFileURL: URL
    let configFileURL: URL

    private var dirWatchers: [DispatchSourceFileSystemObject] = []
    private var watcherFDs: [Int32] = []
    private var pollTimer: Timer?
    private var demoTask: Task<Void, Never>?
    private var lastStateModDate: Date?
    private var lastConfigModDate: Date?

    init() {
        let envStateDir = ProcessInfo.processInfo.environment["TRI_SWARM_STATE_DIR"]
        let stateDir = envStateDir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tri-swarm", isDirectory: true)
        self.stateFileURL = stateDir.appendingPathComponent("state.json")

        let envConfig = ProcessInfo.processInfo.environment["TRI_SWARM_CONFIG"]
        self.configFileURL = envConfig.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/tri-swarm/config.json")

        let loadedTier = Self.readConfig(from: configFileURL).activeTier
        self.activeTier = loadedTier
        self.state = Self.readState(from: stateFileURL, fallbackTier: loadedTier)
    }

    func startMonitoring() {
        reloadAll(force: true)
        setupDirectoryWatcher(for: stateFileURL.deletingLastPathComponent())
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

        let stateMod = Self.modificationDate(of: stateFileURL)
        if force || stateMod != lastStateModDate || hasDeadWorkerPID() {
            lastStateModDate = stateMod
            var nextState = Self.readState(from: stateFileURL, fallbackTier: activeTier)
            nextState = Self.sanitizeDeadPIDs(nextState)
            if nextState.status == .idle {
                nextState.tier = activeTier
            }
            state = nextState
        }
    }

    func setTier(_ tier: Tier) {
        activeTier = tier
        var cfg = Self.readConfig(from: configFileURL)
        cfg.activeTier = tier
        Self.atomicWriteJSON(cfg, to: configFileURL)

        var updated = state
        updated.tier = tier
        updated.updatedAt = Date().timeIntervalSince1970
        state = updated
        if FileManager.default.fileExists(atPath: stateFileURL.path) {
            Self.atomicWriteJSON(updated, to: stateFileURL)
        }
    }

    func resetState() {
        stopDemo()
        let fresh = SwarmState.idle(tier: activeTier)
        state = fresh
        Self.atomicWriteJSON(fresh, to: stateFileURL)
    }

    func toggleDemoMode() {
        if isDemoRunning {
            stopDemo()
            reloadAll(force: true)
            return
        }

        isDemoRunning = true
        let tier = activeTier
        demoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let steps: [(WorkflowStage, [ModelBrand: (WorkerActivityState, String)], String, Int?)] = [
                (.plan, [.gemini: (.working, "起草架构方案"), .claude: (.working, "独立设计方案")], "双独立方案并行设计", nil),
                (.design, [.claude: (.working, "视觉与前端设计"), .gemini: (.working, "审阅文案与交互")], "前端视觉与交互打磨", nil),
                (.dev, [.claude: (.working, "前端组件开发"), .gpt: (.working, "后端模块实现")], "前后端并行开发", nil),
                (.review, [.gpt: (.working, "第 1/2 轮代码审查")], "Codex 门禁审查中", 1),
                (.verify, [.gemini: (.working, "端到端验收与交付")], "交付验收与核实", 1)
            ]

            while !Task.isCancelled && self.isDemoRunning {
                var current = SwarmState.idle(tier: tier)
                current.title = "协同演示工作流"
                current.status = .running
                current.startedAt = Date().timeIntervalSince1970

                for (idx, step) in steps.enumerated() {
                    if Task.isCancelled || !self.isDemoRunning { break }
                    let (stage, activeMap, detail, roundNum) = step
                    for sIdx in 0..<WorkflowStage.allCases.count {
                        let s = WorkflowStage.allCases[sIdx]
                        var info = current.stageInfo(for: s)
                        if sIdx <= WorkflowStage.allCases.firstIndex(of: stage)! {
                            info.status = (s == stage) ? .active : .done
                        } else {
                            info.status = .pending
                        }
                        if s == stage { info.detail = detail }
                        if s == .review, let r = roundNum { info.round = r }
                        current.stages[s.rawValue] = info
                    }
                    current.currentStage = stage

                    for brand in ModelBrand.allCases {
                        var w = WorkerInfo.empty(role: brand.defaultRole)
                        if let pair = activeMap[brand] {
                            w.state = pair.0
                            w.task = pair.1
                        }
                        current.workers[brand.rawValue] = w
                    }
                    current.events.append(
                        SwarmEvent(
                            timestamp: Date().timeIntervalSince1970,
                            brand: activeMap.keys.first?.rawValue ?? "gemini",
                            stage: stage.rawValue,
                            message: detail
                        )
                    )
                    self.state = current
                    try? await Task.sleep(for: .seconds(idx == 2 ? 2.6 : 2.0))
                }

                if Task.isCancelled || !self.isDemoRunning { break }
                for s in WorkflowStage.allCases {
                    var info = current.stageInfo(for: s)
                    info.status = .done
                    current.stages[s.rawValue] = info
                }
                for brand in ModelBrand.allCases {
                    current.workers[brand.rawValue] = WorkerInfo.empty(role: brand.defaultRole)
                }
                current.status = .completed
                self.state = current
                try? await Task.sleep(for: .seconds(2.2))
            }
        }
    }

    func stopDemo() {
        demoTask?.cancel()
        demoTask = nil
        isDemoRunning = false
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

    private func hasDeadWorkerPID() -> Bool {
        for brand in ModelBrand.allCases {
            let info = state.workerInfo(for: brand)
            if info.state == .working, let pid = info.pid, pid > 0 {
                if kill(pid_t(pid), 0) != 0 && errno == ESRCH {
                    return true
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

    nonisolated static func readConfig(from url: URL) -> UserConfig {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(UserConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    nonisolated static func readState(from url: URL, fallbackTier: Tier) -> SwarmState {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(SwarmState.self, from: data) else {
            return .idle(tier: fallbackTier)
        }
        return decoded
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
