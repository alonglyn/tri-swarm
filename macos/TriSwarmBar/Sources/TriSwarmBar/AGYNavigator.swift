import AppKit
import ApplicationServices
import Foundation
import SQLite3

@MainActor
enum AGYNavigator {
    enum JumpResult: Equatable {
        case switched(title: String)
        case activatedAppOnly
        case needsAccessibility
        case appNotFound
    }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Resolve candidate AGY display titles for a session, preferring explicit AGY annotations and summaries.
    static func resolveCandidateTitles(for session: SwarmState) -> [String] {
        var titles: [String] = []
        var seen: Set<String> = []

        func appendTitle(_ raw: String?) {
            guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return }
            if seen.insert(t).inserted {
                titles.append(t)
            }
        }

        let agyHome = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity", isDirectory: true)
        let annotationsDir = agyHome.appendingPathComponent("annotations", isDirectory: true)
        let convIds = session.conversationIds ?? []

        for cid in convIds where !cid.isEmpty {
            let pbtxt = annotationsDir.appendingPathComponent("\(cid).pbtxt")
            if let text = try? String(contentsOf: pbtxt, encoding: .utf8),
               let parsed = extractPbtxtTitle(text) {
                appendTitle(parsed)
            }
        }

        if titles.isEmpty, !convIds.isEmpty {
            let dbURL = agyHome.appendingPathComponent("conversation_summaries.db")
            if FileManager.default.fileExists(atPath: dbURL.path) {
                for cid in convIds where !cid.isEmpty {
                    appendTitle(querySummaryTitle(dbPath: dbURL.path, conversationId: cid))
                }
            }
        }

        appendTitle(session.title)
        return titles
    }

    /// Bring Antigravity to the foreground and select the conversation matching `session`.
    @discardableResult
    static func jumpToSession(_ session: SwarmState) -> JumpResult {
        guard let app = findOrLaunchAntigravity() else {
            return .appNotFound
        }

        // Check Accessibility permission BEFORE activating Antigravity so we don't hide prompts
        // or silently dump the user into Antigravity without switching conversations.
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else {
            return .needsAccessibility
        }

        let convIds = (session.conversationIds ?? []).filter { !$0.isEmpty }
        let candidates = resolveCandidateTitles(for: session)

        app.activate(options: [.activateAllWindows])

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let windows = winsRef as? [AXUIElement],
              !windows.isEmpty else {
            return .activatedAppOnly
        }

        // 1. If a window already displays this conversation, raise it immediately.
        for win in windows {
            if let winTitle = copyStringAttr(win, kAXTitleAttribute),
               let matched = bestMatchingCandidate(in: winTitle, candidates: candidates) {
                AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                return .switched(title: matched)
            }
        }

        // 2. Match sidebar AXLink by exact `/c/<conversationId>` URL or title.
        for win in windows {
            if tryPressConversation(in: win, convIds: convIds, candidates: candidates) {
                return .switched(title: candidates.first ?? session.title)
            }
        }

        // 3. If sidebar is collapsed (no sidebar links visible), toggle sidebar open and retry.
        for win in windows {
            if !hasVisibleSidebarLinks(in: win),
               let toggleBtn = findButton(in: win, matchingDescription: "Toggle Sidebar") {
                AXUIElementPerformAction(toggleBtn, kAXPressAction as CFString)
                RunLoop.current.run(until: Date().addingTimeInterval(0.18))
                if tryPressConversation(in: win, convIds: convIds, candidates: candidates) {
                    return .switched(title: candidates.first ?? session.title)
                }
            }
        }

        // 4. Fallback: use Antigravity's "Search Conversations" button if item is scrolled out of sidebar.
        if let searchTitle = candidates.first, !searchTitle.isEmpty {
            for win in windows {
                if trySearchAndOpenConversation(in: win, query: searchTitle, convIds: convIds, candidates: candidates) {
                    return .switched(title: searchTitle)
                }
            }
        }

        return .activatedAppOnly
    }

    private static func tryPressConversation(
        in win: AXUIElement,
        convIds: [String],
        candidates: [String]
    ) -> Bool {
        let winX = copyPosition(win)?.x ?? 0
        if let target = findConversationTarget(in: win, windowX: winX, convIds: convIds, candidates: candidates) {
            AXUIElementPerformAction(target.scrollTarget, "AXScrollToVisible" as CFString)
            if AXUIElementPerformAction(target.pressTarget, kAXPressAction as CFString) == .success {
                AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                return true
            }
            if clickElementCenter(target.pressTarget) {
                AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                return true
            }
        }
        return false
    }

    private static func trySearchAndOpenConversation(
        in win: AXUIElement,
        query: String,
        convIds: [String],
        candidates: [String]
    ) -> Bool {
        guard let searchBtn = findButton(in: win, matchingDescription: "Search Conversations") else {
            return false
        }
        AXUIElementPerformAction(searchBtn, kAXPressAction as CFString)
        RunLoop.current.run(until: Date().addingTimeInterval(0.22))

        if let textField = findFocusedOrSearchTextField(in: win) {
            AXUIElementSetAttributeValue(textField, kAXValueAttribute as CFString, query as CFTypeRef)
            RunLoop.current.run(until: Date().addingTimeInterval(0.28))
            if tryPressConversation(in: win, convIds: convIds, candidates: candidates) {
                return true
            }
        }
        return false
    }

    private static func findOrLaunchAntigravity() -> NSRunningApplication? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").first {
            return running
        }
        let appURL = URL(fileURLWithPath: "/Applications/Antigravity.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            return NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").first
        }
        return nil
    }

    private struct ConversationTarget {
        let scrollTarget: AXUIElement
        let pressTarget: AXUIElement
    }

    private static func hasVisibleSidebarLinks(in root: AXUIElement) -> Bool {
        var found = false
        func visit(_ el: AXUIElement, depth: Int) {
            if found || depth > 35 { return }
            let role = copyStringAttr(el, kAXRoleAttribute) ?? ""
            if role == "AXLink", let url = copyStringAttr(el, "AXURL"), url.contains("/c/") {
                found = true
                return
            }
            var chRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &chRef) == .success,
               let children = chRef as? [AXUIElement] {
                for child in children {
                    visit(child, depth: depth + 1)
                    if found { return }
                }
            }
        }
        visit(root, depth: 0)
        return found
    }

    private static func findButton(in root: AXUIElement, matchingDescription desc: String) -> AXUIElement? {
        var match: AXUIElement?
        func visit(_ el: AXUIElement, depth: Int) {
            if match != nil || depth > 25 { return }
            let role = copyStringAttr(el, kAXRoleAttribute) ?? ""
            let elDesc = copyStringAttr(el, kAXDescriptionAttribute) ?? ""
            if role == (kAXButtonRole as String) && elDesc == desc {
                match = el
                return
            }
            var chRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &chRef) == .success,
               let children = chRef as? [AXUIElement] {
                for child in children {
                    visit(child, depth: depth + 1)
                    if match != nil { return }
                }
            }
        }
        visit(root, depth: 0)
        return match
    }

    private static func findFocusedOrSearchTextField(in root: AXUIElement) -> AXUIElement? {
        var match: AXUIElement?
        func visit(_ el: AXUIElement, depth: Int) {
            if match != nil || depth > 35 { return }
            let role = copyStringAttr(el, kAXRoleAttribute) ?? ""
            if role == (kAXTextFieldRole as String) {
                let ph = copyStringAttr(el, kAXPlaceholderValueAttribute) ?? ""
                if ph.localizedCaseInsensitiveContains("search") || ph.contains("搜索") {
                    match = el
                    return
                }
                if match == nil {
                    match = el
                }
            }
            var chRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &chRef) == .success,
               let children = chRef as? [AXUIElement] {
                for child in children {
                    visit(child, depth: depth + 1)
                }
            }
        }
        visit(root, depth: 0)
        return match
    }

    private static func findConversationTarget(
        in root: AXUIElement,
        windowX: CGFloat,
        convIds: [String],
        candidates: [String]
    ) -> ConversationTarget? {
        var exactURLMatch: ConversationTarget?
        var exactSidebarTitleMatch: ConversationTarget?
        var fallbackMatch: ConversationTarget?

        func visit(_ el: AXUIElement, depth: Int) {
            if exactURLMatch != nil || depth > 50 { return }

            let role = copyStringAttr(el, kAXRoleAttribute) ?? ""
            if role == "AXLink" {
                if let urlStr = copyStringAttr(el, "AXURL"),
                   !convIds.isEmpty,
                   convIds.contains(where: { urlStr.hasSuffix("/c/\($0)") || urlStr.contains("/c/\($0)?") }) {
                    let target = findPressableTarget(startingAt: el) ?? el
                    exactURLMatch = ConversationTarget(scrollTarget: el, pressTarget: target)
                    return
                }

                let desc = nonEmpty(copyStringAttr(el, kAXDescriptionAttribute))
                    ?? nonEmpty(copyStringAttr(el, kAXTitleAttribute))
                    ?? ""
                if !desc.isEmpty, let matched = bestMatchingCandidate(in: desc, candidates: candidates) {
                    let target = findPressableTarget(startingAt: el) ?? el
                    let relX = (copyPosition(el)?.x ?? windowX) - windowX
                    let inSidebar = relX >= 0 && relX < 420
                    let item = ConversationTarget(scrollTarget: el, pressTarget: target)
                    if desc == matched && inSidebar && exactSidebarTitleMatch == nil {
                        exactSidebarTitleMatch = item
                    } else if fallbackMatch == nil {
                        fallbackMatch = item
                    }
                }
            } else if role == (kAXStaticTextRole as String) || role == (kAXButtonRole as String) {
                let text = nonEmpty(copyStringAttr(el, kAXValueAttribute))
                    ?? nonEmpty(copyStringAttr(el, kAXTitleAttribute))
                    ?? nonEmpty(copyStringAttr(el, kAXDescriptionAttribute))
                    ?? ""
                if !text.isEmpty, let matched = bestMatchingCandidate(in: text, candidates: candidates) {
                    if let pressable = findPressableTarget(startingAt: el) {
                        let relX = (copyPosition(el)?.x ?? windowX) - windowX
                        let inSidebar = relX >= 0 && relX < 420
                        let item = ConversationTarget(scrollTarget: el, pressTarget: pressable)
                        if text == matched && inSidebar && exactSidebarTitleMatch == nil {
                            exactSidebarTitleMatch = item
                        } else if fallbackMatch == nil && inSidebar {
                            fallbackMatch = item
                        }
                    }
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    visit(child, depth: depth + 1)
                    if exactURLMatch != nil { return }
                }
            }
        }

        visit(root, depth: 0)
        return exactURLMatch ?? exactSidebarTitleMatch ?? fallbackMatch
    }

    private static func findPressableTarget(startingAt el: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = el
        for _ in 0..<6 {
            guard let node = current else { break }
            var actionsRef: CFArray?
            if AXUIElementCopyActionNames(node, &actionsRef) == .success,
               let actions = actionsRef as? [String],
               actions.contains(kAXPressAction as String) {
                return node
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef else {
                break
            }
            current = (parent as! AXUIElement)
        }
        return nil
    }

    private static func clickElementCenter(_ el: AXUIElement) -> Bool {
        guard let pos = copyPosition(el), let size = copySize(el), size.width > 0, size.height > 0 else {
            return false
        }
        let center = CGPoint(x: pos.x + size.width / 2.0, y: pos.y + size.height / 2.0)
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left) else {
            return false
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func bestMatchingCandidate(in text: String, candidates: [String]) -> String? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for cand in candidates where normalized == cand {
            return cand
        }
        let stripped = normalized.hasSuffix("...") ? String(normalized.dropLast(3)) : normalized
        for cand in candidates where stripped.count >= 4 && (cand.hasPrefix(stripped) || normalized.hasPrefix(cand)) {
            return cand
        }
        return nil
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    private static func copyStringAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        if let url = ref as? URL { return url.absoluteString }
        return ref as? String
    }

    private static func copyPosition(_ el: AXUIElement) -> CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &ref) == .success,
              let value = ref else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func copySize(_ el: AXUIElement) -> CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &ref) == .success,
              let value = ref else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    private static func extractPbtxtTitle(_ text: String) -> String? {
        guard let range = text.range(of: "title:\"") else { return nil }
        var idx = range.upperBound
        var result = ""
        var escaped = false
        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                result.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                return result
            } else {
                result.append(ch)
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func querySummaryTitle(dbPath: String, conversationId: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT title FROM conversation_summaries WHERE conversation_id = ? LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (conversationId as NSString).utf8String, -1, nil)
        if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
            return String(cString: cStr)
        }
        return nil
    }
}
