#if os(iOS)
import SwiftUI
import UIKit
import WebKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - iOS & iPadOS 自适应根视图（iPad 三栏 NavigationSplitView · iPhone 平滑 NavigationStack）

struct IOSRootView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                IOSPadSplitLayout()
            } else {
                IOSPhoneStackLayout()
            }
        }
        .onAppear {
            app.updateSystemAppearance(isDark: colorScheme == .dark)
        }
        .onChange(of: colorScheme) { _, newScheme in
            app.updateSystemAppearance(isDark: newScheme == .dark)
        }
        .sheet(item: $app.noteDraft) { draft in
            IOSNoteSheet(draft: draft)
                .environmentObject(app)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $app.showSettings) {
            IOSSettingsSheet()
                .environmentObject(app)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $app.showPKUSheet) {
            IOSPKULawSheet()
                .environmentObject(app)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $app.showFileImporter,
            allowedContentTypes: IOSImportTypes.allowed,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                app.importSecurityScopedURLs(urls)
            case .failure(let error):
                app.toast = "选择文书失败：\(error.localizedDescription)"
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                    .padding(.bottom, 24)
                    .transition(.opacity)
                    .task(id: toast) {
                        try? await Task.sleep(nanoseconds: 2_400_000_000)
                        withAnimation { app.toast = nil }
                    }
            }
        }
    }
}

// MARK: - iPadOS (regular) 三栏工作台布局

private struct IOSPadSplitLayout: View {
    @EnvironmentObject var app: AppState
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showTypographyPopover = false
    @State private var showInspectorSheet = false
    @State private var showCompareSheet = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            IOSCaseLibraryBrowser { docID, targetParaIdx, highlightQuery in
                app.open(docID, targetParaIdx: targetParaIdx, highlightQuery: highlightQuery)
            }
            .navigationTitle("人民法院案例库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            app.pickFiles()
                        } label: {
                            Label("导入文书 (PDF/DOCX/TXT/MD)…", systemImage: "doc.badge.plus")
                        }
                        Button {
                            app.openPKUSheet(initialQuery: app.caseQuery)
                        } label: {
                            Label("北大法宝 MCP 全文检索…", systemImage: "building.columns.circle")
                        }
                        Divider()
                        Button {
                            app.showSettings = true
                        } label: {
                            Label("设置…", systemImage: "gearshape")
                        }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 360)
        } detail: {
            GeometryReader { geo in
                let canDockInspector = geo.size.width >= 680
                let canSplitCompare = geo.size.width >= 620

                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        IOSPadReaderToolbar(
                            showTypographyPopover: $showTypographyPopover,
                            onToggleInspector: {
                                if canDockInspector {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        app.showPanel.toggle()
                                    }
                                } else {
                                    showInspectorSheet = true
                                }
                            },
                            onToggleCompare: {
                                if canSplitCompare {
                                    app.showCompare.toggle()
                                    if app.showCompare {
                                        app.autoPickCompare()
                                    } else {
                                        app.compare.rightDocID = nil
                                    }
                                } else {
                                    app.showCompare = true
                                    app.autoPickCompare()
                                    showCompareSheet = true
                                }
                            }
                        )
                        Divider()

                        HStack(spacing: 0) {
                            IOSReaderSurface()
                            if app.showCompare && canSplitCompare {
                                Divider()
                                IOSComparePane(compare: app.compare)
                            }
                        }
                    }

                    if app.showPanel && canDockInspector {
                        Divider()
                        IOSInspectorPanel(onDismissForJump: nil)
                            .frame(width: 320)
                    }
                }
                .sheet(isPresented: $showInspectorSheet) {
                    NavigationStack {
                        IOSInspectorPanel(onDismissForJump: { showInspectorSheet = false })
                            .navigationTitle("案例研读")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("完成") { showInspectorSheet = false }
                                }
                            }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                .sheet(isPresented: $showCompareSheet) {
                    IOSCompareSheet()
                        .environmentObject(app)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .navigationSplitViewStyle(.balanced)
    }
}

private struct IOSPadReaderToolbar: View {
    @EnvironmentObject var app: AppState
    @Binding var showTypographyPopover: Bool
    let onToggleInspector: () -> Void
    let onToggleCompare: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let doc = app.currentDoc {
                VStack(alignment: .leading, spacing: 2) {
                    Text(doc.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(doc.categoryBadge)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(doc.resolvedCategory.tintColor)
                        if !doc.displayCause.isEmpty {
                            Text("· \(doc.displayCause)")
                        }
                        if !doc.caseNo.isEmpty {
                            Text("· \(doc.caseNo)")
                        } else if !doc.refNo.isEmpty {
                            Text("· \(doc.refNo)")
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            } else {
                Text("人民法院案例库阅读器")
                    .font(.system(size: 14, weight: .semibold))
            }

            Spacer(minLength: 8)

            // 文内查找
            Button {
                if app.showFindBar {
                    app.closeFindBar()
                } else {
                    app.openFindBar()
                }
            } label: {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(app.showFindBar ? Color.accentColor : Color.primary)
                    .frame(width: 32, height: 32)
            }

            // 纸面排版
            Button {
                showTypographyPopover.toggle()
            } label: {
                Image(systemName: "textformat.size")
                    .font(.system(size: 16))
                    .frame(width: 32, height: 32)
            }
            .popover(isPresented: $showTypographyPopover) {
                IOSTypographyView(isSheet: false)
                    .environmentObject(app)
                    .frame(width: 330)
            }

            // 精排 / 样张 PDF 切换
            if app.currentPDFURL != nil || app.showPDF {
                Picker("", selection: $app.showPDF) {
                    Text("精排").tag(false)
                    Text("样张").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 104)
            }

            // 并排对照
            Button(action: onToggleCompare) {
                Image(systemName: app.showCompare ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                    .font(.system(size: 16))
                    .foregroundStyle(app.showCompare ? Color.accentColor : Color.primary)
                    .frame(width: 32, height: 32)
            }

            // 北大法宝检索
            Button {
                app.openPKUSheet(initialQuery: app.currentDoc?.caseNo ?? app.caseQuery)
            } label: {
                Image(systemName: "building.columns.circle")
                    .font(.system(size: 16))
                    .frame(width: 32, height: 32)
            }

            IOSMarkdownShareButton()

            // 右栏导读/批注/AI切换
            Button(action: onToggleInspector) {
                Image(systemName: "sidebar.trailing")
                    .font(.system(size: 16))
                    .foregroundStyle(app.showPanel ? Color.accentColor : Color.primary)
                    .frame(width: 32, height: 32)
            }

            Menu {
                Button {
                    app.pickFiles()
                } label: {
                    Label("导入文书 (PDF/DOCX/TXT/MD)…", systemImage: "doc.badge.plus")
                }
                Button {
                    app.openPKUSheet(initialQuery: app.caseQuery)
                } label: {
                    Label("北大法宝 MCP 全文检索…", systemImage: "building.columns.circle")
                }
                Button {
                    app.printDoc()
                } label: {
                    Label("打印当前文书…", systemImage: "printer")
                }
                Divider()
                Button {
                    app.showSettings = true
                } label: {
                    Label("AI 与资料库设置…", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16))
                    .frame(width: 32, height: 32)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemBackground))
    }
}

// MARK: - iPhone (compact) 导航栈布局

private struct IOSPhoneStackLayout: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var library = Library.shared
    @State private var navPath: [String] = []

    var body: some View {
        NavigationStack(path: $navPath) {
            IOSCaseLibraryBrowser { docID, targetParaIdx, highlightQuery in
                app.open(docID, targetParaIdx: targetParaIdx, highlightQuery: highlightQuery)
                navPath = [docID]
            }
            .navigationTitle("人民法院案例库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("\(library.docs.count.formatted()) 篇")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        Button {
                            app.openPKUSheet(initialQuery: app.caseQuery)
                        } label: {
                            Image(systemName: "building.columns.circle")
                        }

                        Button {
                            app.pickFiles()
                        } label: {
                            Image(systemName: "doc.badge.plus")
                        }

                        Button {
                            app.showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                    }
                }
            }
            .navigationDestination(for: String.self) { _ in
                IOSCompactReaderScreen()
                    .environmentObject(app)
            }
        }
        .onChange(of: app.compactPopToLibraryTrigger) { _, _ in
            if !navPath.isEmpty {
                navPath.removeAll()
            }
        }
    }
}

private enum IOSCompactSheetKind: String, Identifiable {
    case guide
    case notes
    case ai
    case typography
    case compare

    var id: String { rawValue }
}

private struct IOSCompactReaderScreen: View {
    @EnvironmentObject var app: AppState
    @State private var activeSheet: IOSCompactSheetKind?

    var body: some View {
        IOSReaderSurface()
            .navigationTitle(app.currentDoc?.title ?? "案例精读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        Button {
                            if app.showFindBar {
                                app.closeFindBar()
                            } else {
                                app.openFindBar()
                            }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(app.showFindBar ? Color.accentColor : Color.primary)
                        }

                        Button {
                            activeSheet = .typography
                        } label: {
                            Image(systemName: "textformat.size")
                        }

                        Menu {
                            Button {
                                app.showCompare = true
                                app.autoPickCompare()
                                activeSheet = .compare
                            } label: {
                                Label("对照同案由案例…", systemImage: "rectangle.split.2x1")
                            }

                            if app.currentPDFURL != nil {
                                Button {
                                    app.togglePDF()
                                } label: {
                                    Label(app.showPDF ? "切回结构化精排" : "查看官方样张 PDF",
                                          systemImage: app.showPDF ? "doc.richtext" : "doc.text.image")
                                }
                            }

                            if let doc = app.currentDoc {
                                Button {
                                    app.inspectCaseInPKULaw(doc.caseNo.isEmpty ? doc.title : doc.caseNo)
                                } label: {
                                    Label("北大法宝核查本案原文", systemImage: "building.columns.circle")
                                }
                            }

                            Button {
                                app.printDoc()
                            } label: {
                                Label("打印文书…", systemImage: "printer")
                            }

                            Divider()

                            Button {
                                app.showSettings = true
                            } label: {
                                Label("AI 与资料库设置…", systemImage: "gearshape")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        app.panel = .guide
                        activeSheet = .guide
                    } label: {
                        Label("导读", systemImage: "book.pages")
                    }

                    Spacer()

                    Button {
                        app.panel = .notes
                        activeSheet = .notes
                    } label: {
                        if app.currentAnnotations.isEmpty {
                            Label("批注", systemImage: "highlighter")
                        } else {
                            Label("批注(\(app.currentAnnotations.count))", systemImage: "highlighter")
                        }
                    }

                    Spacer()

                    Button {
                        app.panel = .ai
                        activeSheet = .ai
                    } label: {
                        Label("AI 研读", systemImage: "sparkles")
                    }

                    Spacer()

                    Button {
                        app.openPKUSheet(initialQuery: app.currentDoc?.caseNo ?? "")
                    } label: {
                        Label("法宝", systemImage: "building.columns.circle")
                    }

                    Spacer()

                    IOSMarkdownShareButton()
                }
            }
            .onChange(of: app.compactInspectorTrigger) { _, _ in
                switch app.panel {
                case .ai: activeSheet = .ai
                case .notes: activeSheet = .notes
                case .guide: activeSheet = .guide
                }
            }
            .onChange(of: app.compactPopToLibraryTrigger) { _, _ in
                activeSheet = nil
            }
            .sheet(item: $activeSheet) { kind in
                switch kind {
                case .guide:
                    IOSModalPanelContainer(title: "案例导读") {
                        IOSCaseGuideView(onDismissForJump: { activeSheet = nil })
                    }
                    .environmentObject(app)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)

                case .notes:
                    IOSModalPanelContainer(title: "高亮与批注") {
                        IOSNotesView(onDismissForJump: { activeSheet = nil })
                    }
                    .environmentObject(app)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)

                case .ai:
                    IOSModalPanelContainer(title: "AI 案例研读") {
                        IOSAIPanelView(ai: app.ai, onDismissForJump: { activeSheet = nil })
                    }
                    .environmentObject(app)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)

                case .typography:
                    NavigationStack {
                        IOSTypographyView(isSheet: true)
                            .navigationTitle("纸面与排版")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("完成") { activeSheet = nil }
                                }
                            }
                    }
                    .environmentObject(app)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)

                case .compare:
                    IOSCompareSheet()
                        .environmentObject(app)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
            }
    }
}

private struct IOSModalPanelContainer<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

// MARK: - Markdown 原生分享导出按钮 (ShareLink)

private struct IOSMarkdownShareButton: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        if let doc = app.currentDoc {
            ShareLink(
                item: CaseMarkdownTransferable(docID: doc.id),
                preview: SharePreview("\(doc.title).md")
            ) {
                Image(systemName: "square.and.arrow.up")
            }
        } else {
            Button {
                app.toast = "请先打开一篇案例"
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .disabled(true)
        }
    }
}

// MARK: - 案例库多维检索与分类列表（iPhone 根列表 & iPad 左栏共用）

private struct IOSCaseLibraryBrowser: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var library = Library.shared
    @FocusState private var searchFocused: Bool

    let onSelectDoc: (String, Int?, String?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // 1. 搜索输入框（支持多词 AND、裁判要旨、罪名案由、连写法条）
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(app.isCaseSearchActive ? Color.accentColor : Color.secondary)

                TextField("搜案例：要旨 / 案由罪名 / 法条 / 关键词…", text: $app.caseQuery)
                    .font(.system(size: 14.5))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { app.scheduleCaseSearch(immediate: true) }
                    .onChange(of: app.caseQuery) { _, _ in
                        app.scheduleCaseSearch(immediate: false)
                    }

                if !app.caseQuery.isEmpty {
                    Button {
                        app.caseQuery = ""
                        app.caseResults = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(uiColor: .secondarySystemBackground))
            )
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .onChange(of: app.focusCaseSearchTrigger) { _, _ in
                searchFocused = true
            }

            // 2. 一级案件分类横向胶囊栏
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(CaseCategoryFilter.allCases) { f in
                        IOSCategoryChip(
                            filter: f,
                            count: app.countForCategory(f),
                            selected: app.categoryFilter == f
                        ) {
                            app.categoryFilter = f
                            app.subCategoryFilter = ""
                            if app.isCaseSearchActive { app.executeCaseSearch() }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.bottom, 8)

            // 3. 检索范围 · 案由/罪名 · 排序控制条
            HStack(spacing: 10) {
                if app.isCaseSearchActive {
                    Menu {
                        ForEach(CaseSearchScope.allCases) { sc in
                            Button {
                                app.searchScope = sc
                                app.executeCaseSearch()
                            } label: {
                                if app.searchScope == sc {
                                    Label(sc.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(sc.rawValue)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(app.searchScope.rawValue)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(app.searchScope == .all ? Color.secondary : Color.accentColor)
                    }
                }

                Menu {
                    Button {
                        app.subCategoryFilter = ""
                        if app.isCaseSearchActive { app.executeCaseSearch() }
                    } label: {
                        if app.subCategoryFilter.isEmpty {
                            Label("全部案由 / 罪名", systemImage: "checkmark")
                        } else {
                            Text("全部案由 / 罪名")
                        }
                    }
                    Divider()
                    ForEach(app.availableSubCategories.prefix(65), id: \.name) { item in
                        Button {
                            app.subCategoryFilter = item.name
                            if app.isCaseSearchActive { app.executeCaseSearch() }
                        } label: {
                            if app.subCategoryFilter == item.name {
                                Label("\(item.name) (\(item.count))", systemImage: "checkmark")
                            } else {
                                Text("\(item.name) (\(item.count))")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(app.subCategoryFilter.isEmpty ? "案由/罪名" : app.subCategoryFilter)
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: app.subCategoryFilter.isEmpty ? .regular : .semibold))
                    .foregroundStyle(app.subCategoryFilter.isEmpty ? Color.secondary : Color.accentColor)
                }

                Spacer(minLength: 4)

                if app.isCaseSearchActive {
                    Text("\(app.caseResults.count) 案")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Menu {
                    ForEach(CaseSortOrder.allCases) { ord in
                        Button {
                            app.sortOrder = ord
                            if app.isCaseSearchActive { app.executeCaseSearch() }
                        } label: {
                            if app.sortOrder == ord {
                                Label(ord.rawValue, systemImage: "checkmark")
                            } else {
                                Text(ord.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(app.sortOrder.rawValue)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(app.sortOrder == .relevance ? Color.secondary : Color.accentColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            Divider()

            // 4. 检索结果或分类浏览列表
            if app.isCaseSearchActive {
                if app.caseResults.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("未检索到匹配的案例")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("支持多词空格组合（如「诈骗 从犯 退赔」或「民法典 第465条」）")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)

                        if app.categoryFilter != .all || !app.subCategoryFilter.isEmpty || app.searchScope != .all {
                            Button("清除筛选条件重试") {
                                app.categoryFilter = .all
                                app.subCategoryFilter = ""
                                app.searchScope = .all
                                app.executeCaseSearch()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button {
                            app.openPKUSheet(initialQuery: app.caseQuery)
                        } label: {
                            Label("在北大法宝 MCP 检索全文案例", systemImage: "building.columns.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(app.caseResults) { res in
                                let q = app.caseQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                                IOSCaseSearchResultCard(
                                    result: res,
                                    isSelected: app.currentDocID == res.doc.id,
                                    queryTerms: Library.tokenizeQuery(app.caseQuery)
                                ) {
                                    onSelectDoc(res.doc.id, res.targetParaIdx, q.isEmpty ? nil : q)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                }
            } else {
                let docs = app.browsedDocs
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(docs) { doc in
                            IOSCaseBrowseCard(
                                doc: doc,
                                isSelected: app.currentDocID == doc.id
                            ) {
                                onSelectDoc(doc.id, nil, nil)
                            }
                            .contextMenu {
                                if !doc.refNo.isEmpty {
                                    Button {
                                        app.copyToPasteboard(doc.refNo, label: "已复制入库编号")
                                    } label: {
                                        Label("复制入库编号 (\(doc.refNo))", systemImage: "doc.on.doc")
                                    }
                                }
                                if !doc.caseNo.isEmpty {
                                    Button {
                                        app.copyToPasteboard(doc.caseNo, label: "已复制案号")
                                    } label: {
                                        Label("复制案号 (\(doc.caseNo))", systemImage: "doc.on.doc")
                                    }
                                }
                                if !doc.displayCause.isEmpty {
                                    Button {
                                        app.filterBySubCategory(doc.displayCause)
                                    } label: {
                                        Label("筛选同案由：\(doc.displayCause)", systemImage: "line.3.horizontal.decrease.circle")
                                    }
                                }
                                Divider()
                                Button(role: .destructive) {
                                    library.remove(docID: doc.id)
                                    if app.currentDocID == doc.id { app.currentDocID = nil }
                                } label: {
                                    Label("从资料库移除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }

            if app.importing {
                Divider()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(app.importStatus.isEmpty ? "正在导入…" : app.importStatus)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }
}

private struct IOSCategoryChip: View {
    let filter: CaseCategoryFilter
    let count: Int
    let selected: Bool
    let action: () -> Void

    private var dotColor: Color? {
        switch filter {
        case .all: return nil
        case .criminal: return CaseCategory.criminal.tintColor
        case .civil: return CaseCategory.civil.tintColor
        case .administrative: return CaseCategory.administrative.tintColor
        case .execution: return CaseCategory.execution.tintColor
        case .stateCompensation: return CaseCategory.stateCompensation.tintColor
        case .mediation: return CaseCategory.mediation.tintColor
        case .guiding: return Color(red: 0.80, green: 0.52, blue: 0.10)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let dot = dotColor {
                    Circle()
                        .fill(selected ? .white : dot)
                        .frame(width: 6, height: 6)
                }
                Text(filter.rawValue)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                if selected && count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11).monospacedDigit())
                        .opacity(0.9)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(selected ? Color.accentColor : Color.primary.opacity(0.06))
            )
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.88))
        }
        .buttonStyle(.plain)
    }
}

private struct IOSCaseBrowseCard: View {
    let doc: CaseDoc
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                    if !doc.displayCause.isEmpty {
                        Text(doc.displayCause)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                Text(doc.title)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    if !doc.court.isEmpty {
                        Text(doc.court).lineLimit(1)
                    }
                    if !doc.caseNo.isEmpty {
                        Text("·")
                        Text(doc.caseNo).lineLimit(1)
                    } else if !doc.refNo.isEmpty {
                        Text("·")
                        Text(doc.refNo).lineLimit(1)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color(uiColor: .secondarySystemBackground).opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.38) : Color.primary.opacity(0.05), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct IOSCaseSearchResultCard: View {
    let result: CaseSearchResult
    let isSelected: Bool
    let queryTerms: [String]
    let onTap: () -> Void

    var body: some View {
        let doc = result.doc
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                    if !doc.displayCause.isEmpty {
                        Text(doc.displayCause)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Text(result.matchedField)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }

                HighlightedSnippetText(raw: markTerms(in: doc.title, terms: queryTerms), fontSize: 14, weight: .semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !result.snippet.isEmpty {
                    HighlightedSnippetText(raw: result.snippet, fontSize: 12.5, weight: .regular, baseColor: .secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .lineSpacing(2)
                }

                HStack(spacing: 4) {
                    if !doc.refNo.isEmpty {
                        Text(doc.refNo).monospacedDigit()
                    }
                    if !doc.court.isEmpty {
                        Text("·")
                        Text(doc.court).lineLimit(1)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color(uiColor: .secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.42) : Color.primary.opacity(0.07), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func markTerms(in text: String, terms: [String]) -> String {
        var s = text
        for t in terms.sorted(by: { $0.count > $1.count }) where !t.isEmpty {
            s = s.replacingOccurrences(of: "【\(t)】", with: t)
            s = s.replacingOccurrences(of: t, with: "【\(t)】")
        }
        return s
    }
}

// MARK: - 阅读纸面（WKWebView + PDFView + 浮动文内查找条）

private struct IOSReaderSurface: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ZStack(alignment: .top) {
            if app.showPDF, let pdfURL = app.currentPDFURL {
                IOSCasePDFView(url: pdfURL)
                    .id("ios-pdf-\(pdfURL.path)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                IOSReaderWebView(app: app)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if app.currentDocID == nil {
                    IOSEmptyReaderView()
                }
            }

            if app.showFindBar && !app.showPDF {
                IOSInDocFindBar()
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct IOSEmptyReaderView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "building.columns")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
            Text("人民法院案例库阅读器")
                .font(.system(size: 18, weight: .semibold))
            Text("从案例库选择或检索入库案例，或导入本地 PDF / DOCX / TXT / MD 文书")
                .font(.system(size: 13.5))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            Button {
                app.pickFiles()
            } label: {
                Label("导入法律文书", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

private struct IOSInDocFindBar: View {
    @EnvironmentObject var app: AppState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            TextField("在当前案例内查找…", text: $app.findText)
                .font(.system(size: 14))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focused)
                .onSubmit { app.findNext() }
                .onChange(of: app.findText) { _, _ in app.runInDocFind() }

            if !app.findText.isEmpty {
                Text(app.findCount > 0 ? "\(app.findCurrent)/\(app.findCount)" : "0/0")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button { app.findPrev() } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .disabled(app.findCount == 0)

            Button { app.findNext() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .disabled(app.findCount == 0)

            Button { app.closeFindBar() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .frame(maxWidth: 460)
        .onAppear { focused = true }
        .onChange(of: app.focusFindTrigger) { _, _ in focused = true }
    }
}

struct IOSReaderWebView: UIViewRepresentable {
    @ObservedObject var app: AppState

    func makeCoordinator() -> WebCoordinator {
        WebCoordinator(app: app)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "bridge")
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.allowsInlineMediaPlayback = true

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.navigationDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) {
            wv.isInspectable = true
        }
        app.webReady = false
        app.webView = wv
        context.coordinator.webView = wv

        let index = ReaderWebAssets.webDir.appendingPathComponent("reader.html")
        wv.loadFileURL(index, allowingReadAccessTo: ReaderWebAssets.webDir)
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if app.webView !== uiView {
            app.webView = uiView
        }
    }
}

struct IOSCasePDFView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url {
            uiView.document = PDFDocument(url: url)
            uiView.autoScales = true
        }
    }
}

// MARK: - 右栏检查器与三大功能面板（导读 · 批注 · AI 研读）

private struct IOSInspectorPanel: View {
    @EnvironmentObject var app: AppState
    let onDismissForJump: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $app.panel) {
                ForEach(Panel.allCases) { p in
                    Text(p.rawValue).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            switch app.panel {
            case .guide:
                IOSCaseGuideView(onDismissForJump: onDismissForJump)
            case .notes:
                IOSNotesView(onDismissForJump: onDismissForJump)
            case .ai:
                IOSAIPanelView(ai: app.ai, onDismissForJump: onDismissForJump)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

private struct IOSCardSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            content
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                )
        }
    }
}

private struct IOSMetaRow: View {
    let label: String
    let value: String
    var mono: Bool = false
    var onCopy: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 12.5).monospacedDigit() : .system(size: 12.5))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onCopy {
                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct IOSCaseGuideView: View {
    @EnvironmentObject var app: AppState
    let onDismissForJump: (() -> Void)?

    private var activeTocIdx: Int {
        var best = -1
        for n in app.toc where n.idx <= app.activeParaIdx { best = n.idx }
        return best
    }

    var body: some View {
        if let doc = app.currentDoc {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 1. 案例档案
                    IOSCardSection(title: "案例档案") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                                if !doc.displayCause.isEmpty {
                                    Button {
                                        onDismissForJump?()
                                        app.filterBySubCategory(doc.displayCause)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text(doc.displayCause)
                                            Image(systemName: "magnifyingglass").font(.system(size: 9.5))
                                        }
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer(minLength: 0)
                            }

                            Divider().opacity(0.6)

                            if !doc.refNo.isEmpty {
                                IOSMetaRow(label: "入库编号", value: doc.refNo, mono: true) {
                                    app.copyToPasteboard(doc.refNo, label: "已复制入库编号")
                                }
                            }
                            if !doc.caseNo.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    IOSMetaRow(label: "审理案号", value: doc.caseNo) {
                                        app.copyToPasteboard(doc.caseNo, label: "已复制案号")
                                    }
                                    Button {
                                        onDismissForJump?()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                            app.inspectCaseInPKULaw(doc.caseNo)
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "building.columns.circle")
                                            Text("北大法宝查本案原文")
                                        }
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.leading, 66)
                                }
                            }
                            if !doc.court.isEmpty {
                                IOSMetaRow(label: "审理法院", value: doc.court)
                            }
                            let procRegion = [doc.instance, doc.region].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !procRegion.isEmpty {
                                IOSMetaRow(label: "程序地域", value: procRegion)
                            }
                            if !doc.judgeDate.isEmpty {
                                IOSMetaRow(label: "裁判日期", value: doc.judgeDate, mono: true)
                            }
                            if !doc.entryDate.isEmpty {
                                IOSMetaRow(label: "入库日期", value: doc.entryDate, mono: true)
                            }
                            IOSMetaRow(label: "正文字数", value: "\(doc.charCount.formatted()) 字")
                        }
                    }

                    // 2. 篇章目录
                    if !app.toc.isEmpty {
                        IOSCardSection(title: "篇章目录") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(app.toc) { node in
                                    let isActive = node.idx == activeTocIdx
                                    Button {
                                        app.gotoPara(idx: node.idx)
                                        onDismissForJump?()
                                    } label: {
                                        HStack(spacing: 8) {
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .fill(isActive ? Color.accentColor : Color.primary.opacity(0.16))
                                                .frame(width: 3, height: 16)
                                            Text(node.title)
                                                .font(.system(size: 13.5, weight: isActive ? .semibold : .regular))
                                                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                                                .lineLimit(1)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.leading, CGFloat(max(0, node.level - 2)) * 12)
                                        .padding(.vertical, 6)
                                        .padding(.horizontal, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7)
                                                .fill(isActive ? Color.accentColor.opacity(0.10) : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // 3. 关联法条
                    let laws = doc.lawRefs
                    if !laws.isEmpty {
                        IOSCardSection(title: "关联法条 (\(laws.count))") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(laws, id: \.self) { law in
                                    HStack(spacing: 8) {
                                        Button {
                                            onDismissForJump?()
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                                app.js("CR.flashCite(\(app.jsString(law)));")
                                            }
                                        } label: {
                                            Text(law)
                                                .font(.system(size: 13))
                                                .foregroundStyle(.primary)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            let q = law.replacingOccurrences(of: "《", with: "").replacingOccurrences(of: "》", with: " ")
                                            onDismissForJump?()
                                            app.triggerLibrarySearch(query: q, scope: .statute)
                                        } label: {
                                            Image(systemName: "magnifyingglass")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Color.accentColor)
                                                .frame(width: 28, height: 28)
                                                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    if law != laws.last {
                                        Divider().opacity(0.5)
                                    }
                                }
                            }
                        }
                    }

                    // 4. 历审裁判
                    let hist = doc.historyLines
                    if !hist.isEmpty {
                        IOSCardSection(title: "历审裁判") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(hist, id: \.self) { line in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(line)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(.secondary)
                                            .lineSpacing(2)
                                            .textSelection(.enabled)
                                        if let cno = CaseLibraryParser.extractCaseRefs(line).first {
                                            Button {
                                                onDismissForJump?()
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                                    app.inspectCaseInPKULaw(cno)
                                                }
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Image(systemName: "doc.text.magnifyingglass")
                                                        .font(.system(size: 11))
                                                    Text("在北大法宝核查 \(cno) 原文")
                                                        .font(.system(size: 12, weight: .medium))
                                                }
                                                .foregroundStyle(Color.accentColor)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    if line != hist.last {
                                        Divider().opacity(0.5)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .background(Color(uiColor: .systemGroupedBackground))
        } else {
            VStack(spacing: 8) {
                Image(systemName: "book.pages")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("选择案例后查看结构化导读")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 批注面板

private struct IOSNotesView: View {
    @EnvironmentObject var app: AppState
    let onDismissForJump: (() -> Void)?

    private var sorted: [Annotation] {
        app.currentAnnotations.sorted { $0.paraIdx < $1.paraIdx }
    }

    var body: some View {
        VStack(spacing: 0) {
            if sorted.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "highlighter")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("在正文中长按选词即可高亮或添加批注")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                    Text("支持四色标记、批注编辑与 Markdown 笔记分享导出")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(sorted) { a in
                            IOSNoteCard(annotation: a) {
                                app.gotoPara(idx: a.paraIdx)
                                onDismissForJump?()
                            }
                        }
                    }
                    .padding(14)
                }
            }

            Divider()
            HStack {
                Text("共 \(sorted.count) 条批注")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                if let doc = app.currentDoc {
                    ShareLink(
                        item: CaseMarkdownTransferable(docID: doc.id),
                        preview: SharePreview("\(doc.title).md")
                    ) {
                        Label("导出 Markdown 笔记", systemImage: "square.and.arrow.up")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

private struct IOSNoteCard: View {
    @EnvironmentObject var app: AppState
    let annotation: Annotation
    let onJump: () -> Void

    private var paraNumber: Int {
        app.currentParas.first { $0.idx == annotation.paraIdx }?.number ?? 0
    }

    private var colorDot: Color {
        switch annotation.color {
        case "绿色": return .green
        case "蓝色": return .blue
        case "粉色": return .pink
        default: return .yellow
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(colorDot).frame(width: 8, height: 8)
                Text("第 \(paraNumber) 段")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("编辑") {
                    app.beginEditAnnotation(annotation.id)
                }
                .font(.system(size: 12, weight: .medium))

                Button(role: .destructive) {
                    app.deleteAnnotation(annotation.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
            }

            Text("「\(annotation.text.prefix(90))\(annotation.text.count > 90 ? "…" : "")」")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(3)

            if !annotation.note.isEmpty {
                Text(annotation.note)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(app.selectedAnnotation == annotation.id
                              ? Color.accentColor.opacity(0.6)
                              : Color.primary.opacity(0.07), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onJump)
    }
}

// MARK: - AI 研读面板（10 大预设服务商 · 流式 SSE · 思考链折叠 · 段落依据跳转）

private struct IOSAIPanelView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var ai: AIClient
    let onDismissForJump: (() -> Void)?
    @State private var input = ""

    private var suggestions: [String] {
        [
            "提炼本案核心裁判规则与适用要件",
            "梳理本案争议焦点与法院说理逻辑",
            "本案的举证责任是如何分配的",
            "分析本案关联法条的解释边界",
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部服务商与模型快速切换栏
            HStack(spacing: 8) {
                Menu {
                    Section("切换 AI 服务商") {
                        ForEach(AIProviderPreset.allCases) { p in
                            Button {
                                ai.provider = p
                            } label: {
                                let configured = !p.requiresAPIKey || !ai.apiKey(for: p).isEmpty
                                let label = "\(p.shortName) · \(ai.model(for: p))" + (configured ? "" : "（待填 Key）")
                                if ai.provider == p {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    }
                    let modelChoices = Array(Set(ai.provider.suggestedModels + ai.fetchedModels)).sorted()
                    if !modelChoices.isEmpty {
                        Section("切换 \(ai.provider.shortName) 模型") {
                            ForEach(modelChoices, id: \.self) { m in
                                Button {
                                    ai.model = m
                                } label: {
                                    if ai.model == m {
                                        Label(m, systemImage: "checkmark")
                                    } else {
                                        Text(m)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        app.showSettings = true
                    } label: {
                        Label("自定义接口地址 / 模型 / Key 设置…", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(ai.isReady ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text("\(ai.provider.shortName) · \(ai.model)")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }

                Spacer(minLength: 4)

                if !ai.messages.isEmpty {
                    Button {
                        ai.reset()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    app.showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            if !ai.isReady {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("配置 AI 接口启用精读问答")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("支持 OpenAI 兼容自定义中转、Claude、Gemini、Kimi、千问、GLM、SiliconFlow、豆包、DeepSeek 及局域网 Ollama。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    HStack(spacing: 10) {
                        Button("配置 AI 接口") {
                            app.showSettings = true
                        }
                        .buttonStyle(.borderedProminent)

                        Button("切至 Ollama") {
                            ai.provider = .ollama
                        }
                        .buttonStyle(.bordered)
                    }
                    .controlSize(.small)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if ai.messages.isEmpty {
                                IOSCardSection(title: "研读提问建议") {
                                    VStack(alignment: .leading, spacing: 8) {
                                        ForEach(suggestions, id: \.self) { s in
                                            Button {
                                                input = s
                                                send()
                                            } label: {
                                                HStack {
                                                    Text(s)
                                                        .font(.system(size: 13))
                                                        .foregroundStyle(.primary)
                                                        .multilineTextAlignment(.leading)
                                                    Spacer()
                                                    Image(systemName: "arrow.up.right")
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(.tertiary)
                                                }
                                                .padding(.vertical, 4)
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            if s != suggestions.last {
                                                Divider().opacity(0.5)
                                            }
                                        }
                                    }
                                }
                            }

                            ForEach(ai.messages) { m in
                                IOSMessageBubble(message: m) { paraNum in
                                    app.jumpToParaNumber(paraNum)
                                    onDismissForJump?()
                                }
                                .id(m.id)
                            }
                        }
                        .padding(14)
                    }
                    .onChange(of: ai.messages.count) { _, _ in
                        if let last = ai.messages.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }

                if let err = ai.errorText {
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 4)
                }

                Divider()
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("围绕当前案例提问…", text: $input, axis: .vertical)
                        .font(.system(size: 14))
                        .lineLimit(1...4)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))

                    if ai.isStreaming {
                        Button {
                            ai.stopStreaming()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            send()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func send() {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        input = ""
        ai.ask(q, doc: app.currentDoc, paras: app.currentParas,
               focusedPara: app.activeParaIdx, selection: nil)
    }
}

private struct IOSMessageBubble: View {
    let message: ChatMessage
    let onJumpPara: (Int) -> Void
    @State private var showReasoning = false

    private var paraRefs: [Int] {
        guard message.role == .assistant else { return [] }
        var out: [Int] = []
        let pattern = #"第\s*([0-9]{1,5})\s*段"#
        if let re = try? NSRegularExpression(pattern: pattern) {
            let ns = message.content as NSString
            re.enumerateMatches(in: message.content, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                if let m, let n = Int(ns.substring(with: m.range(at: 1))) { out.append(n) }
            }
        }
        var seen = Set<Int>()
        return out.filter { seen.insert($0).inserted }
    }

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 32)
                Text(message.content)
                    .font(.system(size: 13.5))
                    .padding(11)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                    .textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles").font(.system(size: 11))
                    Text(message.providerLabel.isEmpty ? "案例研读助手" : message.providerLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    if message.pending {
                        ProgressView().controlSize(.mini)
                    }
                }
                .foregroundStyle(.secondary)

                if !message.reasoning.isEmpty {
                    DisclosureGroup(isExpanded: $showReasoning) {
                        Text(message.reasoning)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .padding(.top, 4)
                            .textSelection(.enabled)
                    } label: {
                        Text(message.pending && message.content.isEmpty ? "正在深度推理…" : "查看推理思考过程")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(message.content.isEmpty ? (message.pending ? "正在生成…" : "…") : message.content)
                    .font(.system(size: 13.5))
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if !paraRefs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Text("依据定位")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                            ForEach(paraRefs, id: \.self) { n in
                                Button("第\(n)段") {
                                    onJumpPara(n)
                                }
                                .font(.system(size: 11.5, weight: .medium))
                                .buttonStyle(.plain)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.13), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07)))
        }
    }
}

// MARK: - 纸面排版设置（支持 iPad Popover 与 iPhone Sheet）

private struct IOSTypographyView: View {
    @EnvironmentObject var app: AppState
    let isSheet: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("外观主题")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        ForEach([
                            ("system", "跟随系统"),
                            ("light", "素白"),
                            ("sepia", "暖米"),
                            ("dark", "夜读"),
                        ], id: \.0) { item in
                            Button {
                                app.settings.theme = item.0
                                app.pushSettings()
                            } label: {
                                Text(item.1)
                                    .font(.system(size: 13, weight: app.settings.theme == item.0 ? .semibold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(app.settings.theme == item.0
                                                  ? Color.accentColor.opacity(0.18)
                                                  : Color.primary.opacity(0.06))
                                    )
                                    .foregroundStyle(app.settings.theme == item.0 ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("正文字体")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("正文字体", selection: app.settingsBinding.font) {
                        Text("宋体").tag("songti")
                        Text("苹方").tag("pingfang")
                        Text("楷体").tag("kaiti")
                        Text("仿宋").tag("fangsong")
                        Text("黑体").tag("heiti")
                    }
                    .pickerStyle(.segmented)
                }

                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        Text("字号").font(.system(size: 13)).frame(width: 36, alignment: .leading)
                        Slider(value: app.settingsBinding.size, in: 13...28, step: 1)
                        Text("\(Int(app.settings.size))")
                            .font(.system(size: 13).monospacedDigit())
                            .frame(width: 28, alignment: .trailing)
                    }
                    HStack(spacing: 10) {
                        Text("行距").font(.system(size: 13)).frame(width: 36, alignment: .leading)
                        Slider(value: app.settingsBinding.leading, in: 1.5...2.5, step: 0.05)
                        Text(String(format: "%.2f", app.settings.leading))
                            .font(.system(size: 13).monospacedDigit())
                            .frame(width: 36, alignment: .trailing)
                    }
                    HStack(spacing: 10) {
                        Text("版幅").font(.system(size: 13)).frame(width: 36, alignment: .leading)
                        Slider(value: app.settingsBinding.width, in: 28...50, step: 1)
                        Text("\(Int(app.settings.width))")
                            .font(.system(size: 13).monospacedDigit())
                            .frame(width: 28, alignment: .trailing)
                    }
                }

                Divider()

                Toggle("显示左侧段落序号", isOn: app.settingsBinding.numbers)
                    .font(.system(size: 14))

                HStack(spacing: 10) {
                    Text("首行缩进").font(.system(size: 14))
                    Spacer()
                    Picker("首行缩进", selection: app.settingsBinding.indent) {
                        Text("不缩进").tag(0)
                        Text("2 字").tag(2)
                        Text("4 字").tag(4)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 210)
                }

                Button("恢复默认版式") {
                    app.settings = ReaderSettings()
                    app.pushSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(18)
        }
        .background(isSheet ? Color(uiColor: .systemGroupedBackground) : Color.clear)
    }
}

// MARK: - 并排对照阅读（iPad 分屏栏 & 通用对照弹窗）

private struct IOSComparePane: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var compare: CompareState
    @State private var showPicker = false

    private var candidates: [CaseDoc] {
        app.library.docs.filter { $0.id != app.currentDocID }
    }

    private var rightDoc: CaseDoc? {
        app.compare.rightDocID.flatMap { app.library.doc(id: $0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                if let d = rightDoc {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        Text("\(d.categoryBadge) · \(d.subtitle)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Button("更换") { showPicker = true }
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Button {
                        showPicker = true
                    } label: {
                        Label("选择对照案例", systemImage: "plus.rectangle.on.rectangle")
                            .font(.system(size: 13, weight: .medium))
                    }
                }

                Spacer(minLength: 4)

                Button {
                    app.compare.linked.toggle()
                } label: {
                    Image(systemName: app.compare.linked ? "link" : "link.badge.plus")
                        .font(.system(size: 13))
                        .foregroundStyle(app.compare.linked ? Color.accentColor : Color.secondary)
                }

                Button {
                    app.showCompare = false
                    app.compare.rightDocID = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground))

            Divider()

            if rightDoc != nil {
                CompareReaderView(app: app, compare: app.compare)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("选择一篇同案由案例并排对照研读")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Button("从案例库选择") { showPicker = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $showPicker) {
            IOSComparePickerSheet(candidates: candidates) { doc in
                app.compare.rightDocID = doc.id
                app.pushRight()
                showPicker = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: app.compare.rightDocID) { _, _ in
            app.pushRight()
        }
    }
}

private struct IOSCompareSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            IOSComparePane(compare: app.compare)
                .navigationTitle("对照阅读")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

private struct IOSComparePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let candidates: [CaseDoc]
    let onPick: (CaseDoc) -> Void
    @State private var q = ""

    private var filtered: [CaseDoc] {
        guard !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Array(candidates.prefix(120))
        }
        return candidates.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.displayCause.localizedCaseInsensitiveContains(q)
                || $0.caseNo.contains(q)
                || $0.refNo.contains(q)
        }.prefix(120).map { $0 }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { d in
                Button {
                    onPick(d)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            CategoryPillView(category: d.resolvedCategory, label: d.categoryBadge, isGuiding: d.isGuiding)
                            Text(d.displayCause)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(d.title)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.plain)
            .searchable(text: $q, prompt: "搜索对照案例标题 / 案由 / 案号")
            .navigationTitle("选择对照案例")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 批注编辑 Sheet

private struct IOSNoteSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let draft: NoteDraft
    @State private var text = ""
    @State private var color = "黄色"

    var body: some View {
        NavigationStack {
            Form {
                Section("原文摘录（第 \(draft.paraNumber) 段）") {
                    Text("「\(draft.text.prefix(180))\(draft.text.count > 180 ? "…" : "")」")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                Section("批注内容") {
                    TextEditor(text: $text)
                        .font(.system(size: 14))
                        .frame(minHeight: 110)
                }

                Section("高亮颜色") {
                    HStack(spacing: 16) {
                        ForEach(["黄色", "绿色", "蓝色", "粉色"], id: \.self) { c in
                            Button {
                                color = c
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(colorOf(c))
                                        .frame(width: 20, height: 20)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(color == c ? Color.primary : Color.clear, lineWidth: 2)
                                        )
                                    Text(c)
                                        .font(.system(size: 13, weight: color == c ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(draft.existingID == nil ? "添加批注" : "编辑批注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        var updated = draft
                        updated.note = text
                        updated.color = color
                        app.saveDraft(updated)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                text = draft.note
                color = draft.color.isEmpty ? "黄色" : draft.color
            }
        }
    }

    private func colorOf(_ c: String) -> Color {
        switch c {
        case "绿色": return .green
        case "蓝色": return .blue
        case "粉色": return .pink
        default: return .yellow
        }
    }
}

// MARK: - 北大法宝 MCP 全文检索与精读工作台（自适应 iPad 双栏 & iPhone 推入阅读）

private struct IOSPKULawSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var searchInput = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 搜索栏
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                        TextField("输入案号（如 (2021)最高法知民终824号）或争议焦点…", text: $searchInput)
                            .font(.system(size: 14))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit {
                                app.runPKUSearch(searchInput)
                            }
                        if !searchInput.isEmpty {
                            Button {
                                searchInput = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                    Button("检索") {
                        app.runPKUSearch(searchInput)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(searchInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || app.pkuSheetLoading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider()

                if app.pkuSheetLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在通过北大法宝 MCP 检索并装配文书全文…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let err = app.pkuSheetResult?.errorMessage, !err.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 32))
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("配置北大法宝 MCP Token") {
                            app.showPKUSheet = false
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                app.showSettings = true
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let resp = app.pkuSheetResult, !resp.items.isEmpty {
                    if horizontalSizeClass == .regular {
                        HStack(spacing: 0) {
                            IOSPKUHitList(items: resp.items, pushDetailOnTap: false)
                                .frame(width: 280)
                            Divider()
                            if let current = app.pkuSelectedItem ?? resp.items.first {
                                IOSPKUFullTextPane(item: current)
                            }
                        }
                    } else {
                        IOSPKUHitList(items: resp.items, pushDetailOnTap: true)
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "building.columns.circle")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text(app.pkuQuery.isEmpty
                             ? "输入案号或争议焦点关键词，直接拉取北大法宝文书全文"
                             : "北大法宝暂未检索到「\(app.pkuQuery)」对应全文")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Text("支持阅读审理经过、诉辩主张、本院查明、本院认为、裁判结果全段，并可一键导入本库添加批注与 AI 研读。")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("北大法宝 MCP 全文检索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        app.showPKUSheet = false
                        app.pkuSheetCaseNo = nil
                        dismiss()
                    }
                }
            }
            .onAppear {
                searchInput = app.pkuQuery
            }
            .onChange(of: app.pkuQuery) { _, newVal in
                if searchInput != newVal { searchInput = newVal }
            }
        }
    }
}

private struct IOSPKUHitList: View {
    @EnvironmentObject var app: AppState
    let items: [PKULawCaseItem]
    let pushDetailOnTap: Bool

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(items) { item in
                    if pushDetailOnTap {
                        NavigationLink {
                            IOSPKUDetailScreen(item: item)
                                .environmentObject(app)
                        } label: {
                            cardBody(for: item, selected: false)
                        }
                        .buttonStyle(.plain)
                    } else {
                        let selected = app.pkuSelectedItem?.id == item.id
                        Button {
                            app.selectPKUCase(item)
                        } label: {
                            cardBody(for: item, selected: selected)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func cardBody(for item: PKULawCaseItem, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !item.grades.isEmpty || !item.docType.isEmpty {
                HStack(spacing: 5) {
                    ForEach(item.grades.prefix(2), id: \.self) { g in
                        Text(g)
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(Color.accentColor)
                    }
                    if !item.docType.isEmpty {
                        Text(item.docType)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            Text(item.title)
                .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            let sub = [item.caseNumber, item.court, item.date].filter { !$0.isEmpty }.joined(separator: " · ")
            if !sub.isEmpty {
                Text(sub)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.accentColor.opacity(0.14) : Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Color.accentColor.opacity(0.42) : Color.primary.opacity(0.06))
        )
    }
}

private struct IOSPKUDetailScreen: View {
    @EnvironmentObject var app: AppState
    let item: PKULawCaseItem

    var body: some View {
        let displayItem = (app.pkuSelectedItem?.id == item.id) ? (app.pkuSelectedItem ?? item) : item
        IOSPKUFullTextPane(item: displayItem)
            .navigationTitle(displayItem.caseNumber.isEmpty ? "判决全文" : displayItem.caseNumber)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if app.pkuSelectedItem?.id != item.id {
                    app.selectPKUCase(item)
                }
            }
    }
}

private struct IOSPKUFullTextPane: View {
    @EnvironmentObject var app: AppState
    let item: PKULawCaseItem

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if app.pkuFullTextLoading {
                    ProgressView().controlSize(.small)
                    Text("正在补全全文结构段…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else if !app.pkuFullTextSource.isEmpty {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                    Text(app.pkuFullTextSource)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    app.importPKUCaseToLibrary(item)
                } label: {
                    Label("导入本库精读", systemImage: "square.and.arrow.down")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!item.hasFullText && app.pkuFullTextLoading)

                Menu {
                    Button {
                        app.copyToPasteboard("\(item.title)\n\(item.caseNumber)\n\n\(item.assembledFullText)", label: "已复制法宝全文")
                    } label: {
                        Label("复制全文", systemImage: "doc.on.doc")
                    }
                    if !item.url.isEmpty, let u = URL(string: item.url) {
                        Button {
                            app.openExternalURL(u)
                        } label: {
                            Label("打开法宝网页", systemImage: "safari")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 17))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(uiColor: .secondarySystemBackground))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.title)
                        .font(.system(size: 18, weight: .bold, design: .serif))
                        .lineSpacing(4)
                        .textSelection(.enabled)

                    let metaLine = ([item.caseNumber, item.court, item.date, item.docType, item.resultType] + item.grades)
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !metaLine.isEmpty {
                        Text(metaLine)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    if !item.parties.isEmpty || !item.judges.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            if !item.parties.isEmpty {
                                Text("当事人：\(item.parties)")
                            }
                            if !item.agents.isEmpty {
                                Text("诉讼代理人：\(item.agents.joined(separator: "；"))")
                            }
                            if !item.judges.isEmpty {
                                Text("审理法官：\(item.judges.joined(separator: "、"))")
                            }
                        }
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    }

                    Divider()

                    if !item.gist.isEmpty && !item.gist.contains("库里没有") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("【裁判要旨】")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                            Text(PKULawCaseItem.cleanText(item.gist))
                                .font(.system(size: 14.5, design: .serif))
                                .lineSpacing(5)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                    }

                    if !item.sections.isEmpty {
                        ForEach(item.sections) { sec in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(sec.title)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.primary)
                                Text(sec.content)
                                    .font(.system(size: 15, design: .serif))
                                    .lineSpacing(6)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            .padding(.bottom, 4)
                        }
                    } else if !item.rawFullText.isEmpty {
                        Text(PKULawCaseItem.cleanText(item.rawFullText))
                            .font(.system(size: 15, design: .serif))
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else if !app.pkuFullTextLoading {
                        Text(app.pkuFullTextNote ?? "该文书暂无公开全文段落，可在右上角打开法宝网页查看。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 20)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(uiColor: .systemBackground))
        }
    }
}

// MARK: - 设置 Sheet（多服务商 AI + 北大法宝 MCP 钥匙串 + 本地案例库与文书导入）

private struct IOSSettingsSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPreset: AIProviderPreset = .openaiCompatible
    @State private var aiBaseURL = ""
    @State private var aiKey = ""
    @State private var aiModel = ""
    @State private var fetchedModels: [String] = []
    @State private var aiTesting = false
    @State private var aiStatusMessage: String?
    @State private var aiStatusIsError = false

    @State private var pkuToken = ""
    @State private var pkuAggURL = ""
    @State private var pkuCaseURL = ""
    @State private var pkuSemanticCaseURL = ""
    @State private var pkuLawURL = ""
    @State private var showAdvancedPKU = false
    @State private var pkuChecking = false
    @State private var pkuStatusMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                // 1. 多服务商 AI 配置
                Section {
                    Picker("接口类型", selection: $selectedPreset) {
                        ForEach(AIProviderPreset.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .onChange(of: selectedPreset) { oldPreset, newPreset in
                        saveDraftToAI(for: oldPreset)
                        loadDraftFromAI(for: newPreset)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("API Base URL")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("恢复默认") {
                                aiBaseURL = selectedPreset.defaultBaseURL
                            }
                            .font(.system(size: 12))
                        }
                        TextField(selectedPreset.defaultBaseURL, text: $aiBaseURL)
                            .font(.system(size: 13.5).monospaced())
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("API Key（保存在 iOS 钥匙串）")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        SecureField(selectedPreset.keyPlaceholder, text: $aiKey)
                            .font(.system(size: 13.5).monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("模型名称")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            let candidates = Array(Set(selectedPreset.suggestedModels + fetchedModels)).sorted()
                            Menu("选预设/已拉取模型") {
                                ForEach(candidates, id: \.self) { m in
                                    Button(m) { aiModel = m }
                                }
                            }
                            .font(.system(size: 12))
                        }
                        TextField(selectedPreset.defaultModel, text: $aiModel)
                            .font(.system(size: 13.5).monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    HStack(spacing: 12) {
                        Button {
                            fetchRemoteModels()
                        } label: {
                            Label("拉取模型列表", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .disabled(aiTesting)

                        Spacer()

                        Button {
                            runAIConnectionTest()
                        } label: {
                            HStack(spacing: 5) {
                                if aiTesting { ProgressView().controlSize(.small) }
                                Text("测试连接")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                        }
                        .disabled(aiTesting)
                    }

                    if let msg = aiStatusMessage {
                        Text(msg)
                            .font(.system(size: 12))
                            .foregroundStyle(aiStatusIsError ? Color.red : Color.green)
                    }
                } header: {
                    Text("AI 案例研读（支持 10 类主流接口与局域网 Ollama）")
                } footer: {
                    Text("在 iPhone / iPad 连接局域网 Ollama 或 LM Studio 时，请将地址设为电脑局域网 IP（如 http://192.168.1.x:11434/v1）。")
                }

                // 2. 北大法宝 MCP 配置
                Section {
                    HStack(spacing: 8) {
                        Circle()
                            .fill((!pkuToken.isEmpty || app.pkulaw.isConfigured) ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text((!pkuToken.isEmpty || app.pkulaw.isConfigured) ? "已配置法宝 MCP 凭证" : "未配置凭证（可选）")
                            .font(.system(size: 13.5))
                        Spacer()
                        Button {
                            checkPKUStatus()
                        } label: {
                            HStack(spacing: 4) {
                                if pkuChecking { ProgressView().controlSize(.small) }
                                Text("检测状态")
                                    .font(.system(size: 13))
                            }
                        }
                        .disabled(pkuChecking)
                    }

                    if let pkuMsg = pkuStatusMessage {
                        Text(pkuMsg)
                            .font(.system(size: 12))
                            .foregroundStyle(pkuMsg.contains("失败") ? Color.red : Color.accentColor)
                    }

                    SecureField("Bearer Token（在 mcp.pkulaw.com 获取）", text: $pkuToken)
                        .font(.system(size: 13.5).monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    VStack(alignment: .leading, spacing: 4) {
                        Text("全文/聚合网关")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField("https://apim-gateway.pkulaw.com/mcp-law-agg/1.0.0/mcp", text: $pkuAggURL)
                            .font(.system(size: 12.5).monospaced())
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    DisclosureGroup("高级子服务网关配置", isExpanded: $showAdvancedPKU) {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("案例结构网关", text: $pkuCaseURL)
                                .font(.system(size: 12.5).monospaced())
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("语义全文网关", text: $pkuSemanticCaseURL)
                                .font(.system(size: 12.5).monospaced())
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("法条原文网关", text: $pkuLawURL)
                                .font(.system(size: 12.5).monospaced())
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("北大法宝 MCP（全文检索 · 案号核验 · 法条即看）")
                }

                // 3. 本地案例库与外部文书导入
                Section {
                    HStack {
                        Text("当前已入库案例")
                        Spacer()
                        Text("\(app.library.docs.count.formatted()) 篇")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            app.pickFiles()
                        }
                    } label: {
                        Label("从「文件」导入文书 (PDF / DOCX / TXT / MD)…", systemImage: "doc.badge.plus")
                    }
                } header: {
                    Text("本地案例库")
                } footer: {
                    Text("首次启动自动解压内置的 5,652 篇人民法院案例库并建立离线 FTS5 索引；支持通过系统「文件」App 或隔空投送导入外部裁判文书。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveDraftToAI(for: selectedPreset)
                        app.ai.provider = selectedPreset
                        app.ai.fetchedModels = fetchedModels
                        app.pkulaw.customToken = pkuToken
                        app.pkulaw.aggEndpoint = pkuAggURL
                        app.pkulaw.caseEndpoint = pkuCaseURL
                        app.pkulaw.semanticCaseEndpoint = pkuSemanticCaseURL
                        app.pkulaw.lawEndpoint = pkuLawURL
                        dismiss()
                        app.toast = "设置已保存（\(selectedPreset.shortName) · \(app.ai.model)）"
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                selectedPreset = app.ai.provider
                loadDraftFromAI(for: app.ai.provider)
                fetchedModels = app.ai.fetchedModels
                pkuToken = app.pkulaw.customToken
                pkuAggURL = app.pkulaw.aggEndpoint
                pkuCaseURL = app.pkulaw.caseEndpoint
                pkuSemanticCaseURL = app.pkulaw.semanticCaseEndpoint
                pkuLawURL = app.pkulaw.lawEndpoint
            }
        }
    }

    private func loadDraftFromAI(for preset: AIProviderPreset) {
        aiBaseURL = app.ai.baseURL(for: preset)
        aiKey = app.ai.apiKey(for: preset)
        aiModel = app.ai.model(for: preset)
        fetchedModels = []
        aiStatusMessage = nil
    }

    private func saveDraftToAI(for preset: AIProviderPreset) {
        app.ai.setBaseURL(aiBaseURL, for: preset)
        app.ai.setAPIKey(aiKey, for: preset)
        app.ai.setModel(aiModel, for: preset)
    }

    private func fetchRemoteModels() {
        aiTesting = true
        aiStatusMessage = nil
        let preset = selectedPreset
        let base = aiBaseURL
        let key = aiKey
        Task { @MainActor in
            do {
                let list = try await app.ai.fetchAvailableModels(preset: preset, overrideBaseURL: base, overrideKey: key)
                fetchedModels = list
                if let first = list.first, aiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    aiModel = first
                }
                aiStatusIsError = false
                aiStatusMessage = "已拉取 \(list.count) 个可用模型，可在菜单中选择"
            } catch {
                aiStatusIsError = true
                aiStatusMessage = "拉取模型失败：\(error.localizedDescription)"
            }
            aiTesting = false
        }
    }

    private func runAIConnectionTest() {
        aiTesting = true
        aiStatusMessage = nil
        let preset = selectedPreset
        let base = aiBaseURL
        let key = aiKey
        let mdl = aiModel
        Task { @MainActor in
            let res = await app.ai.testConnection(preset: preset, overrideBaseURL: base, overrideKey: key, overrideModel: mdl)
            switch res {
            case .success(let msg):
                aiStatusIsError = false
                aiStatusMessage = msg
            case .failure(let err):
                aiStatusIsError = true
                aiStatusMessage = "连接失败：\(err.localizedDescription)"
            }
            aiTesting = false
        }
    }

    private func checkPKUStatus() {
        pkuChecking = true
        pkuStatusMessage = nil
        app.pkulaw.customToken = pkuToken
        app.pkulaw.aggEndpoint = pkuAggURL
        app.pkulaw.caseEndpoint = pkuCaseURL
        app.pkulaw.semanticCaseEndpoint = pkuSemanticCaseURL
        app.pkulaw.lawEndpoint = pkuLawURL
        Task { @MainActor in
            let msg = await app.pkulaw.checkAccountStatus()
            pkuStatusMessage = msg
            pkuChecking = false
        }
    }
}
#endif
