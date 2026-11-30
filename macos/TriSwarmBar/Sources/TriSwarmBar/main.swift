import AppKit
import Foundation

@MainActor
private func runSelfCheck() -> Int32 {
    let store = StateStore()
    let diagnostics: [String: Any] = [
        "ok": true,
        "app": "TriSwarmBar",
        "accessibility_trusted": AGYNavigator.isAccessibilityTrusted,
        "active_tier": store.activeTier.rawValue,
        "active_tier_label": store.activeTier.label,
        "codex_speed": store.codexSpeed.rawValue,
        "refresh_interval_seconds": store.refreshInterval.rawValue,
        "floating_visible_default": store.isFloatingVisible,
        "session_count": store.sessions.count,
        "unarchived_session_count": store.unarchivedSessions.count,
        "archived_session_count": store.archivedSessions.count,
        "active_session_count": store.activeSessionCount,
        "displayed_session_id": store.displayedSession.sessionId,
        "state_status": store.displayedSession.status.rawValue,
        "sessions_dir": store.sessionsDirURL.path,
        "config_path": store.configFileURL.path,
        "brands": ModelBrand.allCases.map { $0.displayName }
    ]
    if let data = try? JSONSerialization.data(withJSONObject: diagnostics, options: [.prettyPrinted, .sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
        return 0
    }
    return 1
}

@MainActor
private func runWatchRegressionTest() -> Int32 {
    let store = StateStore()
    store.startMonitoring()
    defer { store.stopMonitoring() }

    for target in [Tier.max, Tier.mid, Tier.low, Tier.max] {
        store.setTier(target)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let persisted = StateStore.readConfig(from: store.configFileURL).activeTier
        if store.activeTier != target || persisted != target {
            fputs("Watch regression failed for tier \(target.rawValue)\n", stderr)
            return 2
        }
    }

    // Verify archive filtering, keyword search, and 1-day stale auto-archive sweep
    if store.unarchivedSessions.count >= 2, let firstId = store.unarchivedSessions.first?.sessionId {
        store.setArchived(firstId, archived: true)
        if !store.archivedSessions.contains(where: { $0.sessionId == firstId })
            || store.unarchivedSessions.contains(where: { $0.sessionId == firstId }) {
            fputs("Archive toggle failed\n", stderr)
            return 3
        }
        store.sessionFilter = .archivedOnly
        store.searchQuery = store.archivedSessions.first?.title ?? ""
        if store.filteredSessions.isEmpty {
            fputs("Archive filter/search failed\n", stderr)
            return 4
        }
        store.setArchived(firstId, archived: false)
        store.sessionFilter = .unarchived
        store.searchQuery = ""
    }

    // Simulate > 1 day elapsed for stale auto-archive sweep (on sessions not manually unarchived)
    let secondId = store.unarchivedSessions.last?.sessionId
    let futureNow = Date().timeIntervalSince1970 + StateStore.staleArchiveThreshold + 60
    store.runAutoArchiveSweep(now: futureNow)
    if let secondId, !store.archivedSessions.contains(where: { $0.sessionId == secondId }) {
        fputs("Stale auto-archive sweep failed\n", stderr)
        return 5
    }

    let result: [String: Any] = [
        "ok": true,
        "watch_test": "passed",
        "final_tier": store.activeTier.rawValue
    ]
    if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
        return 0
    }
    return 1
}

if CommandLine.arguments.contains("--check") {
    let code = MainActor.assumeIsolated { runSelfCheck() }
    exit(code)
}

if CommandLine.arguments.contains("--check-watch") {
    let code = MainActor.assumeIsolated { runWatchRegressionTest() }
    exit(code)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
