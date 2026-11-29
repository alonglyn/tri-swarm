import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = StateStore()

    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hudPanel: NSPanel!
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        store.startMonitoring()

        setupStatusItem()
        setupPopover()
        setupFloatingHUD()
        bindState()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stopMonitoring()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusButton()
        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.toolTip = "TriSwarm · 点击展开多会话协同面板"
        }
    }

    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        button.image = Self.makeMenuBarIcon(active: store.anySessionWorkerActive)
        let activeCount = store.activeSessionCount
        if activeCount > 1 {
            button.title = " \(activeCount)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: PopoverPanelView(
                store: store,
                onSnapHUD: { [weak self] in
                    self?.store.isFloatingVisible = true
                    self?.positionFloatingHUD()
                    self?.hudPanel.orderFront(nil)
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        )
    }

    private func setupFloatingHUD() {
        let hosting = NSHostingView(
            rootView: FloatingHUDView(
                store: store,
                onExpand: { [weak self] in
                    self?.showPopoverFromStatusBar()
                },
                onHide: { [weak self] in
                    self?.store.isFloatingVisible = false
                }
            )
        )
        let fittingSize = hosting.fittingSize
        let panelRect = NSRect(x: 0, y: 0, width: max(318, fittingSize.width), height: max(122, fittingSize.height))

        hudPanel = NSPanel(
            contentRect: panelRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.level = .floating
        hudPanel.isFloatingPanel = true
        hudPanel.hidesOnDeactivate = false
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = false
        hudPanel.isMovableByWindowBackground = true
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hudPanel.contentView = hosting

        positionFloatingHUD()
        if store.isFloatingVisible {
            hudPanel.orderFront(nil)
        }
    }

    private func positionFloatingHUD() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let size = hudPanel.frame.size
        let origin = NSPoint(
            x: vf.maxX - size.width - 16,
            y: vf.maxY - size.height - 14
        )
        hudPanel.setFrameOrigin(origin)
    }

    private func bindState() {
        store.$isFloatingVisible
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in
                guard let self else { return }
                if visible {
                    self.hudPanel.orderFront(nil)
                } else {
                    self.hudPanel.orderOut(nil)
                }
            }
            .store(in: &cancellables)

        store.$sessions
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusButton()
            }
            .store(in: &cancellables)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopoverFromStatusBar()
        }
    }

    private func showPopoverFromStatusBar() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    nonisolated private static func makeMenuBarIcon(active: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let top = NSPoint(x: 9, y: 14.2)
            let left = NSPoint(x: 4.0, y: 4.6)
            let right = NSPoint(x: 14.0, y: 4.6)

            let strokeColor = NSColor.labelColor
            strokeColor.withAlphaComponent(active ? 0.95 : 0.78).setStroke()
            let edges = NSBezierPath()
            edges.lineWidth = 1.35
            edges.lineJoinStyle = .round
            edges.move(to: top)
            edges.line(to: left)
            edges.line(to: right)
            edges.close()
            edges.stroke()

            strokeColor.setFill()
            for pt in [top, left, right] {
                let r: CGFloat = active ? 2.2 : 1.85
                let dot = NSBezierPath(ovalIn: NSRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                dot.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
