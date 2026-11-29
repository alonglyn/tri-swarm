import AppKit
import Foundation

@MainActor
private func runSelfCheck() -> Int32 {
    let store = StateStore()
    let diagnostics: [String: Any] = [
        "ok": true,
        "app": "TriSwarmBar",
        "active_tier": store.activeTier.rawValue,
        "active_tier_label": store.activeTier.label,
        "floating_visible_default": store.isFloatingVisible,
        "session_count": store.sessions.count,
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

if CommandLine.arguments.contains("--check") {
    let code = MainActor.assumeIsolated { runSelfCheck() }
    exit(code)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
