import AppKit
import Combine

/// The four looks of the menu bar icon. All are template images, so macOS tints them.
enum StatusIcon: CaseIterable {
    case off, on, working, attention

    @MainActor init(_ model: AppModel) {
        if model.signed && (model.needsAttention || (model.helperChecked && !model.helperConnected)) { self = .attention }
        else if model.busy { self = .working }
        else { self = model.status.coreRunning ? .on : .off }
    }
    var label: String {
        switch self {
        case .off: "ClairRoute：未开启"
        case .on: "ClairRoute：代理运行中"
        case .working: "ClairRoute：正在切换"
        case .attention: "ClairRoute：需要处理"
        }
    }
    /// A 16 pt tile like the system's input-source icon: outlined while off, filled with the app
    /// icon's ring and node cut out while on. Switching fades the node; a problem shows "!".
    var image: NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // Cutting out must only affect this icon, never the menu bar behind it.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { context.endTransparencyLayer() }
            NSColor.black.set()
            let tile = NSRect(x: 1, y: 1, width: 16, height: 16)
            if self == .off {
                let outline = NSBezierPath(roundedRect: tile.insetBy(dx: 0.65, dy: 0.65), xRadius: 3.9, yRadius: 3.9)
                outline.lineWidth = 1.3
                outline.stroke()
            } else {
                NSBezierPath(roundedRect: tile, xRadius: 4.4, yRadius: 4.4).fill()
                context.setBlendMode(.destinationOut)
            }
            if self == .attention {
                NSBezierPath(roundedRect: NSRect(x: 7.9, y: 7.6, width: 2.2, height: 6.2), xRadius: 1.1, yRadius: 1.1).fill()
                NSBezierPath(ovalIn: NSRect(x: 7.75, y: 4.2, width: 2.5, height: 2.5)).fill()
                return true
            }
            let ring = NSBezierPath()
            // The node completes the circle from the ring's opening, 8% outside it so that it does not
            // look sunk in. Same proportions as the app icon (Scripts/render-icon.swift).
            let center = NSPoint(x: 8.9, y: 8.93), reach: CGFloat = 4.2, axis: CGFloat = 35, opening: CGFloat = 114
            ring.appendArc(withCenter: center, radius: reach, startAngle: axis + opening / 2, endAngle: axis - opening / 2, clockwise: false)
            ring.lineWidth = self == .off ? 1.6 : 2.1
            ring.lineCapStyle = .round
            ring.stroke()
            // A faint node keeps the glyph in place while switching.
            if self == .working { NSColor.black.withAlphaComponent(0.45).set() }
            let radius: CGFloat = self == .off ? 1.3 : 1.5
            let node = NSPoint(x: center.x + reach * 1.08 * cos(axis * .pi / 180), y: center.y + reach * 1.08 * sin(axis * .pi / 180))
            NSBezierPath(ovalIn: NSRect(x: node.x - radius, y: node.y - radius, width: 2 * radius, height: 2 * radius)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}

/// Builds the menu from the model each time it opens. It owns no state of its own.
@MainActor final class StatusMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private let model: AppModel
    private let showWindow: @MainActor () -> Void

    init(model: AppModel, showWindow: @escaping @MainActor () -> Void) {
        self.model = model; self.showWindow = showWindow
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }
    func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }

    func rebuild() {
        menu.removeAllItems()
        let library = model.library
        let locked = !model.signed || model.busy || library.migrationRequired
        let running = model.status.coreRunning
        // The state is the switch's own second line, so it lines up with every other item.
        let toggle: NSMenuItem
        if model.needsAttention {
            toggle = add("恢复网络并关闭代理", enabled: model.signed && !model.busy) { _ = await $0.stopAndRestore() }
            toggle.subtitle = model.phaseLabel
        } else {
            toggle = add(running ? "关闭代理" : "开启代理", enabled: !locked && model.helperConnected) { await $0.setProxyRunning(!running) }
            toggle.subtitle = model.signed && model.helperChecked && !model.helperConnected
                ? model.phaseLabel : (running ? "已连接 · " + takeover : "未连接")
        }
        if let problem = library.error ?? model.error {
            let item = add(problem.count > 36 ? problem.prefix(36) + "…" : problem, enabled: true) { [showWindow] _ in showWindow() }
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "错误")
            item.toolTip = problem
        }
        menu.addItem(.separator())

        for (title, mode) in [("规则", OutboundMode.rule), ("全局", .global), ("直连", .direct)] {
            add(title, enabled: !locked, on: model.mode == mode) { await $0.changeMode(mode) }
        }
        menu.addItem(.separator())

        let nodes = NSMenu(); nodes.autoenablesItems = false
        let automatic = library.autoSelect.enabled
        let auto = add("自动选择", to: nodes, enabled: !locked && !library.nodes.isEmpty, on: automatic) {
            var settings = $0.library.autoSelect; settings.enabled.toggle()
            await $0.setAutoSelect(settings)
        }
        // Names the node automatic selection is using, instead of a second mark in the list.
        if automatic, running, let chosen = model.autoSelectedNode { auto.subtitle = chosen }
        nodes.addItem(.separator())
        for node in library.nodes where model.nodeIsEnabled(node) {
            let item = add(node.name, to: nodes, enabled: !locked, on: !automatic && library.selectedNode == node.name) { await $0.chooseNode(node.name) }
            if let delay = model.delays[node.name] { item.badge = NSMenuItemBadge(string: delay) }
        }
        let nodesItem = NSMenuItem(title: "节点", action: nil, keyEquivalent: "")
        nodesItem.submenu = nodes; nodesItem.isEnabled = !library.nodes.isEmpty
        menu.addItem(nodesItem)
        let sources = library.subscriptions.filter(\.enabled).map(\.id)
        add(library.refreshing.isEmpty ? "刷新订阅" : "正在刷新订阅…", enabled: !sources.isEmpty && library.refreshing.isEmpty) {
            for id in sources { await $0.refreshSubscription(id) }
        }
        menu.addItem(.separator())

        add("打开 ClairRoute", enabled: true) { [showWindow] _ in showWindow() }
        let quit = NSMenuItem(title: "退出 ClairRoute", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    private var takeover: String {
        [model.status.tunEnabled ? "TUN" : nil, model.status.systemProxyEnabled ? "系统代理" : nil]
            .compactMap { $0 }.joined(separator: " + ")
    }
    @discardableResult
    private func add(_ title: some StringProtocol, to target: NSMenu? = nil, enabled: Bool, on: Bool = false,
                     action: @escaping @MainActor (AppModel) async -> Void) -> NSMenuItem {
        let item = ActionItem(title: String(title)) { [model] in Task { await action(model) } }
        item.isEnabled = enabled; item.state = on ? .on : .off
        (target ?? menu).addItem(item)
        return item
    }
}

@MainActor private final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func chosen() { run() }
}

/// The menu bar item itself. It lives as long as the process, so quitting removes it.
@MainActor final class StatusItemController {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let content: StatusMenu
    private var observation: AnyCancellable?
    private var shown: StatusIcon?

    init(model: AppModel, showWindow: @escaping @MainActor () -> Void) {
        content = StatusMenu(model: model, showWindow: showWindow)
        item.menu = content.menu
        update(model)
        // objectWillChange fires before the change; read the model on the next main-queue turn.
        observation = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self, weak model] _ in
            MainActor.assumeIsolated { if let model { self?.update(model) } }
        }
    }
    private func update(_ model: AppModel) {
        let icon = StatusIcon(model)
        guard icon != shown else { return }
        shown = icon
        item.button?.image = icon.image
        item.button?.setAccessibilityLabel(icon.label)
    }
}
