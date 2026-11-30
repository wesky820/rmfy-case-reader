#if os(macOS)
import SwiftUI
import AppKit
import Carbon

// MARK: - 菜单栏常驻与全局快捷检索（对齐 Case Viewer 菜单栏体验）
//
// 1. 顶部菜单栏图标（NSStatusItem）：左键呼出案例库速查浮窗（Popover），右键快捷菜单
// 2. 全局热键（默认 ⌥⌘K，无需辅助功能权限）：在 Word / 浏览器等任意应用中一键呼出 Spotlight 式案例检索面板
// 3. 两种驻留模式切换：
//    - 菜单栏 + 程序坞（关闭主窗口不退出，常驻菜单栏，随点随开）
//    - 纯菜单栏模式（隐藏程序坞图标，与 Case Viewer 完全一致）
// 4. 系统右键「服务」（NSServices）：在任意 App 选中文本 → 服务 → 在人民法院案例库中检索

enum GlobalShortcutPreset: String, CaseIterable, Identifiable {
    case optCmdK = "opt_cmd_k"         // ⌥⌘K（默认）
    case ctrlCmdL = "ctrl_cmd_l"       // ⌃⌘L
    case ctrlOptSpace = "ctrl_opt_sp"  // ⌃⌥Space
    case shiftCmdSpace = "shift_cmd_y" // ⇧⌘Y
    case disabled = "none"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .optCmdK: return "⌥⌘K（推荐）"
        case .ctrlCmdL: return "⌃⌘L"
        case .ctrlOptSpace: return "⌃⌥Space"
        case .shiftCmdSpace: return "⇧⌘Y"
        case .disabled: return "关闭全局快捷键"
        }
    }

    var shortBadge: String {
        switch self {
        case .optCmdK: return "⌥⌘K"
        case .ctrlCmdL: return "⌃⌘L"
        case .ctrlOptSpace: return "⌃⌥Space"
        case .shiftCmdSpace: return "⇧⌘Y"
        case .disabled: return ""
        }
    }

    var carbonParams: (keyCode: UInt32, modifiers: UInt32)? {
        switch self {
        case .optCmdK:
            return (UInt32(kVK_ANSI_K), UInt32(cmdKey | optionKey))
        case .ctrlCmdL:
            return (UInt32(kVK_ANSI_L), UInt32(cmdKey | controlKey))
        case .ctrlOptSpace:
            return (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        case .shiftCmdSpace:
            return (UInt32(kVK_ANSI_Y), UInt32(cmdKey | shiftKey))
        case .disabled:
            return nil
        }
    }
}

// Carbon 全局热键 C 回调桥接
private func crHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    Task { @MainActor in
        MenuBarController.shared.toggleFloatingSearchPanel()
    }
    return noErr
}

@MainActor
final class MenuBarController: NSObject, ObservableObject, NSWindowDelegate {

    static let shared = MenuBarController()

    @Published var showInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showInMenuBar, forKey: "menubar.enabled")
            updateStatusItemVisibility()
            if !showInMenuBar && hideDockIcon {
                hideDockIcon = false
            }
        }
    }

    @Published var hideDockIcon: Bool {
        didSet {
            UserDefaults.standard.set(hideDockIcon, forKey: "menubar.hideDock")
            applyActivationPolicy()
        }
    }

    @Published var shortcutPreset: GlobalShortcutPreset {
        didSet {
            UserDefaults.standard.set(shortcutPreset.rawValue, forKey: "menubar.shortcut")
            registerGlobalHotKey()
        }
    }

    // 速查面板状态
    @Published var quickQuery: String = ""
    @Published var quickCategory: CaseCategoryFilter = .all
    @Published var quickResults: [CaseSearchResult] = []
    @Published var selectedDocID: String? = nil
    @Published var focusInputTrigger: Int = 0

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var floatingPanel: FloatingSearchPanel?
    weak var mainWindow: NSWindow?
    var allowTermination: Bool = false

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var debounceTask: Task<Void, Never>?

    private override init() {
        let enabled = UserDefaults.standard.object(forKey: "menubar.enabled") as? Bool ?? true
        let hideDock = UserDefaults.standard.bool(forKey: "menubar.hideDock")
        let presetRaw = UserDefaults.standard.string(forKey: "menubar.shortcut") ?? GlobalShortcutPreset.optCmdK.rawValue
        self.showInMenuBar = enabled
        self.hideDockIcon = enabled ? hideDock : false
        self.shortcutPreset = GlobalShortcutPreset(rawValue: presetRaw) ?? .optCmdK
        super.init()
    }

    func start() {
        setupPopover()
        updateStatusItemVisibility()
        applyActivationPolicy()
        installHotKeyEventHandler()
        registerGlobalHotKey()
        NSApp.servicesProvider = ServicesProvider.shared
        if let q = ProcessInfo.processInfo.environment["CR_QUICK_QUERY"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self.showFloatingSearchPanel(initialQuery: q)
            }
        }
    }

    // MARK: - 菜单栏图标与 Popover

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 680, height: 490)
        let host = NSHostingController(
            rootView: MenuBarQuickSearchView(mode: .popover)
                .environmentObject(AppState.shared)
                .environmentObject(self)
        )
        popover.contentViewController = host
    }

    private func updateStatusItemVisibility() {
        if showInMenuBar {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let btn = item.button {
                    let img = NSImage(systemSymbolName: "building.columns.fill", accessibilityDescription: "人民法院案例库")
                    img?.isTemplate = true
                    btn.image = img
                    btn.toolTip = "人民法院案例库阅读器（点击速查案例，右键更多选项）"
                    btn.target = self
                    btn.action = #selector(handleStatusBarClick(_:))
                    btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
                }
                statusItem = item
            }
        } else {
            if let item = statusItem {
                popover.performClose(nil)
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(for: sender)
        } else {
            togglePopover(sender)
        }
    }

    func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let btn = statusItem?.button {
            floatingPanel?.orderOut(nil)
            refreshDefaultSelectionIfNeeded()
            popover.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            focusInputTrigger += 1
        }
    }

    func closeQuickSurfaces() {
        if popover.isShown { popover.performClose(nil) }
        floatingPanel?.orderOut(nil)
    }

    private func showContextMenu(for button: NSStatusBarButton) {
        let menu = NSMenu()
        let searchItem = NSMenuItem(title: "打开全局速查浮窗", action: #selector(menuOpenFloatingSearch), keyEquivalent: "")
        searchItem.target = self
        menu.addItem(searchItem)

        let mainItem = NSMenuItem(title: "打开主阅读器窗口", action: #selector(menuOpenMainWindow), keyEquivalent: "")
        mainItem.target = self
        menu.addItem(mainItem)

        let pkuItem = NSMenuItem(title: "北大法宝 MCP 全文检索…", action: #selector(menuOpenPKULaw), keyEquivalent: "")
        pkuItem.target = self
        menu.addItem(pkuItem)

        menu.addItem(.separator())

        let dockItem = NSMenuItem(title: "纯菜单栏模式（隐藏程序坞图标）", action: #selector(menuToggleDockIcon), keyEquivalent: "")
        dockItem.state = hideDockIcon ? .on : .off
        dockItem.target = self
        menu.addItem(dockItem)

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出人民法院案例库阅读器", action: #selector(menuQuitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuOpenFloatingSearch() { showFloatingSearchPanel(initialQuery: nil) }
    @objc private func menuOpenMainWindow() { openMainReaderWindow() }
    @objc private func menuOpenPKULaw() {
        closeQuickSurfaces()
        openMainReaderWindow()
        AppState.shared.openPKUSheet(initialQuery: quickQuery)
    }
    @objc private func menuToggleDockIcon() { hideDockIcon.toggle() }
    @objc private func menuOpenSettings() {
        openMainReaderWindow()
        AppState.shared.showSettings = true
    }
    @objc func menuQuitApp() {
        allowTermination = true
        NSApp.terminate(nil)
    }

    // MARK: - Spotlight 式全局悬浮检索窗（SearchWindow）

    func toggleFloatingSearchPanel() {
        if let panel = floatingPanel, panel.isVisible {
            panel.orderOut(nil)
        } else {
            showFloatingSearchPanel(initialQuery: nil)
        }
    }

    func showFloatingSearchPanel(initialQuery: String?) {
        if popover.isShown { popover.performClose(nil) }
        if floatingPanel == nil {
            let panel = FloatingSearchPanel(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
                styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable],
                backing: .buffered,
                defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel.isMovableByWindowBackground = true
            panel.standardWindowButton(.closeButton)?.isHidden = true
            panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
            panel.standardWindowButton(.zoomButton)?.isHidden = true
            panel.backgroundColor = .clear
            panel.hasShadow = true

            let root = MenuBarQuickSearchView(mode: .floatingPanel)
                .environmentObject(AppState.shared)
                .environmentObject(self)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
            panel.contentView = NSHostingView(rootView: root)
            panel.center()
            floatingPanel = panel
        }

        if let q = initialQuery, !q.isEmpty {
            quickQuery = q
            runQuickSearch()
        } else {
            refreshDefaultSelectionIfNeeded()
        }

        guard let panel = floatingPanel else { return }
        if !panel.isVisible {
            panel.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        focusInputTrigger += 1
    }

    // MARK: - 主窗口管理与程序坞策略

    func attachMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        window.delegate = self
    }

    /// 当开启「菜单栏常驻」时，点击主窗口左上角红叉仅隐藏窗口，保留菜单栏随时秒开
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowTermination || !showInMenuBar {
            return true
        }
        sender.orderOut(nil)
        return false
    }

    func applyActivationPolicy() {
        let target: NSApplication.ActivationPolicy = (showInMenuBar && hideDockIcon) ? .accessory : .regular
        if NSApp.activationPolicy() != target {
            NSApp.setActivationPolicy(target)
            if target == .regular {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func openMainReaderWindow(docID: String? = nil, targetParaIdx: Int? = nil, highlightQuery: String? = nil) {
        closeQuickSurfaces()
        if let docID {
            AppState.shared.open(docID, targetParaIdx: targetParaIdx, highlightQuery: highlightQuery)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let win = mainWindow ?? NSApp.windows.first(where: { ($0.contentView?.bounds.width ?? 0) > 800 && !($0 is NSPanel) }) {
            mainWindow = win
            win.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - 速查检索逻辑

    var displayedDocs: [CaseDoc] {
        let q = quickQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            return quickResults.map(\.doc)
        }
        return Array(
            Library.shared.docs
                .filter { quickCategory.matches($0) }
                .prefix(40)
        )
    }

    var selectedDoc: CaseDoc? {
        if let id = selectedDocID, let d = Library.shared.doc(id: id) {
            return d
        }
        return displayedDocs.first
    }

    func refreshDefaultSelectionIfNeeded() {
        if selectedDocID == nil || !displayedDocs.contains(where: { $0.id == selectedDocID }) {
            selectedDocID = displayedDocs.first?.id
        }
    }

    func scheduleQuickSearch() {
        debounceTask?.cancel()
        let q = quickQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            quickResults = []
            selectedDocID = displayedDocs.first?.id
            return
        }
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            self.runQuickSearch()
        }
    }

    func runQuickSearch() {
        let q = quickQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            quickResults = []
            selectedDocID = displayedDocs.first?.id
            return
        }
        quickResults = Library.shared.searchCases(
            query: q,
            categoryFilter: quickCategory,
            scope: .all,
            sort: .relevance,
            limit: 60
        )
        if let first = quickResults.first {
            if selectedDocID == nil || !quickResults.contains(where: { $0.doc.id == selectedDocID }) {
                selectedDocID = first.doc.id
            }
        } else {
            selectedDocID = nil
        }
    }

    func moveSelection(delta: Int) {
        let list = displayedDocs
        guard !list.isEmpty else { return }
        if let cur = selectedDocID, let idx = list.firstIndex(where: { $0.id == cur }) {
            let next = max(0, min(list.count - 1, idx + delta))
            selectedDocID = list[next].id
        } else {
            selectedDocID = list.first?.id
        }
    }

    func openSelectedInReader() {
        guard let doc = selectedDoc else { return }
        let q = quickQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetIdx = quickResults.first(where: { $0.doc.id == doc.id })?.targetParaIdx
        openMainReaderWindow(docID: doc.id, targetParaIdx: targetIdx, highlightQuery: q.isEmpty ? nil : q)
    }

    func copySelectedHoldingCitation() {
        guard let doc = selectedDoc else { return }
        let body = doc.holding.isEmpty ? doc.title : doc.holding.replacingOccurrences(of: "\n", with: "")
        let cite: String
        if !doc.refNo.isEmpty {
            cite = "【裁判要旨】\(body)（参见人民法院案例库：《\(doc.title)》，入库编号：\(doc.refNo)\(doc.caseNo.isEmpty ? "" : "，\(doc.caseNo)")）"
        } else {
            cite = "“\(body)”（见\(doc.court)\(doc.caseNo)）"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cite, forType: .string)
    }

    // MARK: - Carbon 全局快捷键注册

    private func installHotKeyEventHandler() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), crHotKeyHandler, 1, &eventSpec, nil, &eventHandlerRef)
    }

    private func registerGlobalHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        guard let params = shortcutPreset.carbonParams else { return }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4352_434E), id: 1) // 'CRCN'
        RegisterEventHotKey(params.keyCode, params.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}

// MARK: - 支持键盘输入的浮动 NSPanel

final class FloatingSearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}

// MARK: - 系统右键「服务」处理器（选中任意文本 → 在人民法院案例库中检索）

final class ServicesProvider: NSObject {
    static let shared = ServicesProvider()

    @objc func lookupInCaseReader(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let raw = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return }
        let query = String(raw.prefix(80))
        Task { @MainActor in
            MenuBarController.shared.showFloatingSearchPanel(initialQuery: query)
        }
    }
}

// MARK: - 捕获主 NSWindow 的透明辅助视图

struct MainWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            if let win = v.window {
                MenuBarController.shared.attachMainWindow(win)
            }
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let win = nsView.window {
                MenuBarController.shared.attachMainWindow(win)
            }
        }
    }
}

// MARK: - 菜单栏 Popover & 全局悬浮检索面板共用视图（左列表 + 右【裁判要旨】即时预览）

struct MenuBarQuickSearchView: View {
    enum Mode { case popover, floatingPanel }
    let mode: Mode

    @EnvironmentObject var app: AppState
    @EnvironmentObject var mb: MenuBarController
    @FocusState private var inputFocused: Bool
    @State private var copiedFeedback = false

    var body: some View {
        VStack(spacing: 0) {
            // 1. 顶部 Spotlight 级大搜索栏
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.accentColor)

                TextField("速查案例库：输入裁判要旨、罪名案由、法条（如 民法典第465条）或案号…", text: $mb.quickQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($inputFocused)
                    .onSubmit { mb.openSelectedInReader() }
                    .onChange(of: mb.quickQuery) { _, _ in mb.scheduleQuickSearch() }

                if !mb.quickQuery.isEmpty {
                    Button {
                        mb.quickQuery = ""
                        mb.quickResults = []
                        mb.refreshDefaultSelectionIfNeeded()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }

                if !mb.shortcutPreset.shortBadge.isEmpty {
                    Text(mb.shortcutPreset.shortBadge)
                        .font(.system(size: 10.5, weight: .medium).monospaced())
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            // 2. 快捷分类筛选条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach([CaseCategoryFilter.all, .criminal, .civil, .administrative, .execution, .stateCompensation, .guiding]) { f in
                        let sel = mb.quickCategory == f
                        Button {
                            mb.quickCategory = f
                            if mb.quickQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                                mb.refreshDefaultSelectionIfNeeded()
                            } else {
                                mb.runQuickSearch()
                            }
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: 11, weight: sel ? .semibold : .medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(sel ? Color.accentColor : Color.primary.opacity(0.06)))
                                .foregroundStyle(sel ? .white : .primary.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    let isSearching = !mb.quickQuery.trimmingCharacters(in: .whitespaces).isEmpty
                    Text(isSearching ? "\(mb.quickResults.count) 案命中" : "最近与精选案例")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
            }
            .padding(.bottom, 8)

            Divider()

            // 3. 双栏主体：左侧匹配案例列表 + 右侧【裁判要旨 & 关联法条】即时速览
            let docs = mb.displayedDocs
            if docs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("未找到匹配的入库案例")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("试试空格组合多个关键词，如「帮信罪 明知」或「公司法 加速到期」")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    // 左栏：紧凑案例列表
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 3) {
                                ForEach(docs) { doc in
                                    let isSel = mb.selectedDoc?.id == doc.id
                                    Button {
                                        mb.selectedDocID = doc.id
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3.5) {
                                            HStack(spacing: 5) {
                                                CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                                                if !doc.displayCause.isEmpty {
                                                    Text(doc.displayCause)
                                                        .font(.system(size: 10, weight: .medium))
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                                Spacer(minLength: 0)
                                            }
                                            Text(doc.title)
                                                .font(.system(size: 12, weight: isSel ? .semibold : .medium))
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                                .foregroundStyle(.primary)
                                            Text(doc.court.isEmpty ? doc.refNo : "\(doc.court) · \(doc.caseNo.isEmpty ? doc.refNo : doc.caseNo)")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7)
                                                .fill(isSel ? Color.accentColor.opacity(0.15) : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                                        mb.selectedDocID = doc.id
                                        mb.openSelectedInReader()
                                    })
                                    .id(doc.id)
                                }
                            }
                            .padding(7)
                        }
                        .onChange(of: mb.selectedDocID) { _, newID in
                            if let newID {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                    }
                    .frame(width: 286)

                    Divider()

                    // 右栏：选中案例的【裁判要旨】即时速览 + 一键复制引注 / 打开全文
                    if let doc = mb.selectedDoc {
                        QuickCasePreviewPane(
                            doc: doc,
                            copiedFeedback: $copiedFeedback,
                            onOpenReader: { mb.openSelectedInReader() },
                            onCopyHolding: {
                                mb.copySelectedHoldingCitation()
                                copiedFeedback = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                                    copiedFeedback = false
                                }
                            }
                        )
                    }
                }
            }

            Divider()

            // 4. 底部工具与驻留控制栏
            HStack(spacing: 12) {
                Button {
                    mb.openMainReaderWindow()
                } label: {
                    Label("主阅读器", systemImage: "macwindow")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Toggle("隐藏程序坞图标", isOn: $mb.hideDockIcon)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help("开启后像 Case Viewer 一样仅驻留在顶部菜单栏，不占程序坞位置")

                Spacer()

                Text("↑↓ 选择 · ↵ 打开阅读 · 双击直达")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)

                Button {
                    mb.menuQuitApp()
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("退出应用")
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7.5)
            .background(Color.primary.opacity(0.025))
        }
        .frame(width: mode == .popover ? 680 : 720, height: mode == .popover ? 490 : 500)
        .background(.regularMaterial)
        .onAppear {
            mb.refreshDefaultSelectionIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                inputFocused = true
            }
        }
        .onChange(of: mb.focusInputTrigger) { _, _ in
            inputFocused = true
        }
        .onKeyPress(.downArrow) {
            mb.moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            mb.moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.escape) {
            mb.closeQuickSurfaces()
            return .handled
        }
    }
}

private struct QuickCasePreviewPane: View {
    let doc: CaseDoc
    @Binding var copiedFeedback: Bool
    let onOpenReader: () -> Void
    let onCopyHolding: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 6) {
                        CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                        if !doc.displayCause.isEmpty {
                            Text(doc.displayCause)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !doc.refNo.isEmpty {
                            Text(doc.refNo)
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Text(doc.title)
                        .font(.system(size: 14, weight: .bold))
                        .lineSpacing(2)
                        .textSelection(.enabled)

                    let meta = [doc.court, doc.caseNo, doc.instance, doc.judgeDate].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    if !doc.holding.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("裁判要旨")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color(red: 0.68, green: 0.42, blue: 0.14))
                            Text(doc.holding)
                                .font(.system(size: 12.5))
                                .lineSpacing(4)
                                .textSelection(.enabled)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.18)))
                    }

                    let kws = doc.keywordList
                    if !kws.isEmpty {
                        Text("关键词：" + kws.joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    let laws = doc.lawRefs
                    if !laws.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("关联法条")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                            ForEach(laws.prefix(5), id: \.self) { l in
                                Text(l)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(14)
            }

            Divider()

            HStack(spacing: 8) {
                Button(action: onCopyHolding) {
                    Label(copiedFeedback ? "已复制要旨与引注" : "复制要旨与规范引注",
                          systemImage: copiedFeedback ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)

                Spacer()

                Button(action: onOpenReader) {
                    Label("在阅读器打开全文", systemImage: "arrow.up.forward.app")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
