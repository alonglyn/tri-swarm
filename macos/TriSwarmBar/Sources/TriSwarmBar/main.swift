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
        "state_status": store.state.status.rawValue,
        "state_path": store.stateFileURL.path,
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
