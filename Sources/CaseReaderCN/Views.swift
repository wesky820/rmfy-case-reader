import SwiftUI
import WebKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// MARK: - 跨平台共用徽章与高亮文本组件

/// 分类语义徽章（彻底取代原本千篇一律的「其他」）
struct CategoryPillView: View {
    let category: CaseCategory
    let label: String
    var isGuiding: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1.5)
                .background(category.tintColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(category.tintColor)

            if isGuiding {
                Text("指导")
                    .font(.system(size: 9.5, weight: .semibold))
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(Color(red: 0.76, green: 0.46, blue: 0.06))
            }
        }
    }
}

/// 解析 `【命中词】` 并用醒目高亮渲染
struct HighlightedSnippetText: View {
    let raw: String
    var fontSize: CGFloat = 11.5
    var weight: Font.Weight = .regular
    var baseColor: Color = .primary

    var body: some View {
        buildAttributed()
            .font(.system(size: fontSize, weight: weight))
    }

    private func buildAttributed() -> Text {
        var out = Text("")
        var rest = raw[...]
        while let open = rest.range(of: "【") {
            let prefix = String(rest[..<open.lowerBound])
            if !prefix.isEmpty {
                out = out + Text(prefix).foregroundColor(baseColor)
            }
            let afterOpen = rest[open.upperBound...]
            if let close = afterOpen.range(of: "】") {
                let hit = String(afterOpen[..<close.lowerBound])
                out = out + Text(hit).foregroundColor(.accentColor).bold()
                rest = afterOpen[close.upperBound...]
            } else {
                out = out + Text(String(rest[open.lowerBound...])).foregroundColor(baseColor)
                return out
            }
        }
        if !rest.isEmpty {
            out = out + Text(String(rest)).foregroundColor(baseColor)
        }
        return out
    }
}

#if os(macOS)
// MARK: - 主窗口布局（参照 Case Viewer 的三栏原生质感：左案例库检索导航 · 中判例纸面 · 右卡片导读）

struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            if app.showSidebar {
                CaseLibrarySidebar()
                    .frame(width: 290)
                Divider()
            }

            VStack(spacing: 0) {
                ReaderToolbar()
                Divider()
                HStack(spacing: 0) {
                    ReaderSurface()
                    if app.showCompare {
                        Divider()
                        ComparePane(compare: app.compare)
                    }
                }
            }

            if app.showPanel {
                Divider()
                InspectorPanel()
                    .frame(width: 296)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            app.updateSystemAppearance(isDark: colorScheme == .dark)
        }
        .onChange(of: colorScheme) { _, newScheme in
            app.updateSystemAppearance(isDark: newScheme == .dark)
        }
        .sheet(item: $app.noteDraft) { draft in
            NoteSheet(draft: draft).environmentObject(app)
        }
        .sheet(isPresented: $app.showSettings) {
            SettingsSheet().environmentObject(app)
        }
        .sheet(isPresented: $app.showPKUSheet) {
            PKULawCaseSheet().environmentObject(app)
        }
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                Text(toast)
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .padding(.bottom, 20)
                    .transition(.opacity)
                    .task(id: toast) {
                        try? await Task.sleep(nanoseconds: 2_400_000_000)
                        withAnimation { app.toast = nil }
                    }
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .task {
            if ProcessInfo.processInfo.environment["CR_DEMO"] != nil {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                app.demoAnnotations()
            }
            if let q = ProcessInfo.processInfo.environment["CR_SEARCH"], !q.isEmpty {
                try? await Task.sleep(nanoseconds: 800_000_000)
                app.triggerLibrarySearch(query: q)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            var urls: [URL] = []
            let group = DispatchGroup()
            for p in providers {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { urls.append(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                let files = urls.filter {
                    ((try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true)
                        && Ingest.supportedExtensions.contains($0.pathExtension.lowercased())
                }
                if !files.isEmpty { app.importURLs(files) }
                for f in folders { app.importFolder(f) }
            }
            return true
        }
    }
}

// MARK: - 空状态

struct EmptyStateView: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "building.columns")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text("人民法院案例库阅读器")
                .font(.system(size: 17, weight: .semibold))
            Text("从左侧选择或检索入库案例，或导入本地案例库目录")
                .font(.system(size: 12.5))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("导入案例库目录") { app.pickFolder() }
                    .buttonStyle(.borderedProminent)
                Button("导入单篇文书") { app.pickFiles() }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

// MARK: - 左栏：案例库多维检索与分类浏览器

struct CaseLibrarySidebar: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var library = Library.shared
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // 1. 标题与导入入口
            HStack(spacing: 6) {
                Image(systemName: "building.columns.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text("人民法院案例库")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("\(library.docs.count.formatted()) 篇")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.05), in: Capsule())

                Menu {
                    Button("导入案例库目录（含 law2.db / 分类目录）…") { app.pickFolder() }
                    Button("导入单篇裁判文书…") { app.pickFiles() }
                    Divider()
                    Button("从北大法宝 MCP 检索全文并导入…") {
                        app.openPKUSheet(initialQuery: app.caseQuery)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 20, height: 20)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("导入案例库或文书")
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 8)

            // 2. 核心：案例级检索框（支持多关键词、裁判要旨、罪名案由、关联法条）
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(app.isCaseSearchActive ? Color.accentColor : Color.secondary)
                TextField("搜案例：要旨 / 案由罪名 / 法条 / 关键词…", text: $app.caseQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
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
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(searchFocused ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.09), lineWidth: 1)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .onChange(of: app.focusCaseSearchTrigger) { _, _ in
                searchFocused = true
            }

            // 3. 一级案件分类横向胶囊栏（刑事 / 民事 / 行政 / 执行 / 赔偿 / 调解 / 指导性）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(CaseCategoryFilter.allCases) { f in
                        CategoryFilterChip(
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
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 7)

            // 4. 检索维度 · 二级案由/罪名 · 排序控制条
            HStack(spacing: 8) {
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
                        Text(app.searchScope.rawValue)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(app.searchScope == .all ? Color.secondary : Color.accentColor)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                // 二级案由/罪名下拉筛选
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
                    Text(app.subCategoryFilter.isEmpty ? "案由/罪名" : app.subCategoryFilter)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 118, alignment: .leading)
                        .font(.system(size: 10.5, weight: app.subCategoryFilter.isEmpty ? .regular : .semibold))
                        .foregroundStyle(app.subCategoryFilter.isEmpty ? Color.secondary : Color.accentColor)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer(minLength: 2)

                // 结果统计或排序
                if app.isCaseSearchActive {
                    Text("\(app.caseResults.count) 案")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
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
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10.5))
                        .foregroundStyle(app.sortOrder == .relevance ? Color.secondary : Color.accentColor)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("排序方式：\(app.sortOrder.rawValue)")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

            Divider()

            // 5. 案例列表：检索态展示「一案一卡 + 要旨/法条命中高亮」，浏览态展示清晰分类卡片
            if app.isCaseSearchActive {
                if app.caseResults.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("未检索到匹配的案例")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("支持多词空格组合（如「诈骗 从犯 退赔」或「民法典 第584条」）")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                        if app.categoryFilter != .all || !app.subCategoryFilter.isEmpty || app.searchScope != .all {
                            Button("清除筛选条件重试") {
                                app.categoryFilter = .all
                                app.subCategoryFilter = ""
                                app.searchScope = .all
                                app.executeCaseSearch()
                            }
                            .controlSize(.small)
                            .padding(.top, 4)
                        }
                        Button {
                            app.openPKUSheet(initialQuery: app.caseQuery)
                        } label: {
                            Label("在北大法宝 MCP 检索全文案例", systemImage: "building.columns.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(app.caseResults) { res in
                                CaseSearchResultCard(
                                    result: res,
                                    isSelected: app.currentDocID == res.doc.id,
                                    queryTerms: Library.tokenizeQuery(app.caseQuery)
                                ) {
                                    app.openSearchResult(res)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                    }
                }
            } else {
                let docs = app.browsedDocs
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(docs) { doc in
                            CaseBrowseCard(
                                doc: doc,
                                isSelected: app.currentDocID == doc.id
                            ) {
                                app.open(doc.id)
                            }
                            .contextMenu {
                                if !doc.refNo.isEmpty {
                                    Button("复制入库编号（\(doc.refNo)）") {
                                        app.copyToPasteboard(doc.refNo, label: "已复制入库编号")
                                    }
                                }
                                if !doc.caseNo.isEmpty {
                                    Button("复制案号（\(doc.caseNo)）") {
                                        app.copyToPasteboard(doc.caseNo, label: "已复制案号")
                                    }
                                }
                                if !doc.displayCause.isEmpty {
                                    Button("筛选同案由/罪名：\(doc.displayCause)") {
                                        app.filterBySubCategory(doc.displayCause)
                                    }
                                }
                                if !doc.filePath.hasPrefix("builtin://") && FileManager.default.fileExists(atPath: doc.filePath) {
                                    Divider()
                                    Button("在访达中显示源文件") {
                                        NSWorkspace.shared.selectFile(doc.filePath, inFileViewerRootedAtPath: "")
                                    }
                                }
                                Divider()
                                Button("从资料库移除", role: .destructive) {
                                    Library.shared.remove(docID: doc.id)
                                    if app.currentDocID == doc.id { app.currentDocID = nil }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }

            if app.importing {
                Divider()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(app.importStatus.isEmpty ? "正在处理…" : app.importStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct CategoryFilterChip: View {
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
            HStack(spacing: 4) {
                if let dot = dotColor {
                    Circle()
                        .fill(selected ? .white : dot)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(filter.rawValue)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                if selected && count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10).monospacedDigit())
                        .opacity(0.88)
                }
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(selected ? Color.accentColor : Color.primary.opacity(0.055))
            )
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.85))
        }
        .buttonStyle(.plain)
    }
}

/// 浏览态案例行
private struct CaseBrowseCard: View {
    let doc: CaseDoc
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4.5) {
                HStack(spacing: 5) {
                    CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                    if !doc.displayCause.isEmpty {
                        Text(doc.displayCause)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                Text(doc.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    if !doc.court.isEmpty {
                        Text(doc.court)
                            .lineLimit(1)
                    }
                    if !doc.caseNo.isEmpty {
                        Text("·")
                        Text(doc.caseNo)
                            .lineLimit(1)
                    } else if !doc.refNo.isEmpty {
                        Text("·")
                        Text(doc.refNo)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.32) : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 检索态案例卡片（一案一卡，展示命中维度、高亮标题与【裁判要旨】/法条摘要）
private struct CaseSearchResultCard: View {
    let result: CaseSearchResult
    let isSelected: Bool
    let queryTerms: [String]
    let onTap: () -> Void

    var body: some View {
        let doc = result.doc
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                    if !doc.displayCause.isEmpty {
                        Text(doc.displayCause)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Text(result.matchedField)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 3.5))
                }

                HighlightedSnippetText(raw: markTerms(in: doc.title, terms: queryTerms), fontSize: 12.5, weight: .semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !result.snippet.isEmpty {
                    HighlightedSnippetText(raw: result.snippet, fontSize: 11, weight: .regular, baseColor: .secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .lineSpacing(1.5)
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
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            }
            .padding(9.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.40) : Color.primary.opacity(0.07), lineWidth: 1)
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

// MARK: - 顶部干净原生工具栏（仿 Case Viewer 左上角标题与轻量控制）

struct ReaderToolbar: View {
    @EnvironmentObject var app: AppState
    @State private var showType = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { app.showSidebar.toggle() }
            } label: {
                Image(systemName: "sidebar.leading")
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.borderless)
            .help(app.showSidebar ? "隐藏案例库侧栏" : "展开案例库侧栏")

            if let doc = app.currentDoc {
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(doc.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    HStack(spacing: 5) {
                        Text(doc.categoryBadge)
                            .font(.system(size: 10, weight: .semibold))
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
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            } else {
                Text("人民法院案例库阅读器")
                    .font(.system(size: 12.5, weight: .semibold))
            }

            Spacer(minLength: 12)

            // 文内查找按钮（⌘F）
            Button {
                if app.showFindBar {
                    app.closeFindBar()
                } else {
                    app.openFindBar()
                }
            } label: {
                Image(systemName: "doc.text.magnifyingglass")
                    .frame(width: 24, height: 22)
                    .foregroundStyle(app.showFindBar ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.borderless)
            .help("在当前案例内查找（⌘F）")

            // 排版设置
            Button {
                showType.toggle()
            } label: {
                Image(systemName: "textformat.size")
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.borderless)
            .help("纸面与排版设置")
            .popover(isPresented: $showType, arrowEdge: .bottom) {
                TypographyPopover().environmentObject(app)
            }

            SourceToggle()

            // 对照阅读
            Button {
                app.showCompare.toggle()
                if app.showCompare {
                    app.autoPickCompare()
                } else {
                    app.compare.rightDocID = nil
                }
            } label: {
                Image(systemName: app.showCompare ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.borderless)
            .help(app.showCompare ? "关闭对照阅读" : "并排对照同案由案例")
            .foregroundStyle(app.showCompare ? Color.accentColor : Color.primary)

            Divider().frame(height: 16)

            // 右侧检查器切换
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { app.showPanel.toggle() }
            } label: {
                Image(systemName: "sidebar.trailing")
                    .frame(width: 24, height: 22)
                    .foregroundStyle(app.showPanel ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.borderless)
            .help(app.showPanel ? "隐藏右侧导读栏" : "显示右侧导读栏")

            Menu {
                Button("检索全库案例（⇧⌘F）") {
                    app.showSidebar = true
                    app.focusCaseSearchTrigger += 1
                }
                Button("在北大法宝检索案例全文（⇧⌘P）") {
                    app.openPKUSheet(initialQuery: app.caseQuery)
                }
                Button("在当前案例内查找（⌘F）") { app.openFindBar() }
                Divider()
                Button("导入案例库目录…") { app.pickFolder() }
                Button("导入单篇文书…") { app.pickFiles() }
                Divider()
                Button("导出为 Markdown…") { app.exportMarkdown() }
                Button("打印…") { app.printDoc() }
                Divider()
                Button("AI 与资料库设置…") { app.showSettings = true }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }
}

// MARK: - 浮层文内查找条（仿 Case Viewer ⌘F FindBar）

struct InDocFindBar: View {
    @EnvironmentObject var app: AppState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField("文内查找…", text: $app.findText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .frame(width: 156)
                .focused($focused)
                .onSubmit { app.findNext() }
                .onChange(of: app.findText) { _, _ in app.runInDocFind() }

            if !app.findText.isEmpty {
                Text(app.findCount > 0 ? "\(app.findCurrent)/\(app.findCount)" : "0/0")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32)
            }

            Button { app.findPrev() } label: {
                Image(systemName: "chevron.up").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.borderless)
            .disabled(app.findCount == 0)

            Button { app.findNext() } label: {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.borderless)
            .disabled(app.findCount == 0)

            Button { app.closeFindBar() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .onAppear { focused = true }
        .onChange(of: app.focusFindTrigger) { _, _ in focused = true }
    }
}

// MARK: - 纸面与排版设置（含「跟随系统」主题）

struct TypographyPopover: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("外观主题")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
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
                            .font(.system(size: 11.5, weight: app.settings.theme == item.0 ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(app.settings.theme == item.0
                                          ? Color.accentColor.opacity(0.18)
                                          : Color.primary.opacity(0.05))
                            )
                            .foregroundStyle(app.settings.theme == item.0 ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            Text("正文字体")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Picker("", selection: app.settingsBinding.font) {
                Text("宋体").tag("songti")
                Text("苹方").tag("pingfang")
                Text("楷体").tag("kaiti")
                Text("仿宋").tag("fangsong")
                Text("黑体").tag("heiti")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                Text("字号").font(.system(size: 11)).frame(width: 28, alignment: .leading)
                Slider(value: app.settingsBinding.size, in: 13...28, step: 1)
                Text("\(Int(app.settings.size))")
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 24)
            }
            HStack(spacing: 8) {
                Text("行距").font(.system(size: 11)).frame(width: 28, alignment: .leading)
                Slider(value: app.settingsBinding.leading, in: 1.5...2.5, step: 0.05)
                Text(String(format: "%.2f", app.settings.leading))
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 32)
            }
            HStack(spacing: 8) {
                Text("版幅").font(.system(size: 11)).frame(width: 28, alignment: .leading)
                Slider(value: app.settingsBinding.width, in: 28...50, step: 1)
                Text("\(Int(app.settings.width))")
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 24)
            }

            Divider()

            Toggle("显示左侧段落序号", isOn: app.settingsBinding.numbers)
                .font(.system(size: 11.5))

            HStack(spacing: 8) {
                Text("首行缩进").font(.system(size: 11.5))
                Picker("", selection: app.settingsBinding.indent) {
                    Text("不缩进").tag(0)
                    Text("2 字").tag(2)
                    Text("4 字").tag(4)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            HStack {
                Button("恢复默认") {
                    app.settings = ReaderSettings()
                    app.pushSettings()
                }
                .controlSize(.small)
                Spacer()
            }
        }
        .padding(14)
        .frame(width: 308)
    }
}

// MARK: - 右侧并排对照栏

struct ComparePane: View {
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
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)

                if let d = rightDoc {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                        Text("\(d.categoryBadge) · \(d.subtitle)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Button("更换") { showPicker = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Button {
                        showPicker = true
                    } label: {
                        Label("选择对照案例", systemImage: "plus.rectangle.on.rectangle")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }

                Spacer(minLength: 4)

                Button {
                    app.compare.linked.toggle()
                } label: {
                    Image(systemName: app.compare.linked ? "link" : "link.badge.plus")
                        .font(.system(size: 11))
                        .foregroundStyle(app.compare.linked ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(app.compare.linked ? "已联动滚动" : "未联动滚动")

                Button {
                    app.showCompare = false
                    app.compare.rightDocID = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            if rightDoc != nil {
                CompareReaderView(app: app, compare: app.compare)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 26))
                        .foregroundStyle(.quaternary)
                    Text("选择一篇同案由案例与左侧并排研读")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button("从案例库选择") { showPicker = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .popover(isPresented: $showPicker, arrowEdge: .top) {
            ComparePicker(candidates: candidates) { doc in
                app.compare.rightDocID = doc.id
                app.pushRight()
                showPicker = false
            }
            .frame(width: 340, height: 400)
        }
        .onChange(of: app.compare.rightDocID) { _, _ in
            app.pushRight()
        }
    }
}

private struct ComparePicker: View {
    let candidates: [CaseDoc]
    let onPick: (CaseDoc) -> Void
    @State private var q = ""

    private var filtered: [CaseDoc] {
        guard !q.isEmpty else { return Array(candidates.prefix(120)) }
        return candidates.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.displayCause.localizedCaseInsensitiveContains(q)
                || $0.caseNo.contains(q)
                || $0.refNo.contains(q)
        }.prefix(120).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                TextField("搜索对照案例标题 / 案由 / 案号", text: $q)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(9)
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filtered) { d in
                        Button {
                            onPick(d)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    CategoryPillView(category: d.resolvedCategory, label: d.categoryBadge, isGuiding: d.isGuiding)
                                    Text(d.displayCause)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Text(d.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 10)
                    }
                }
            }
        }
    }
}

// MARK: - 右栏检查器（参照 Case Viewer 的圆角分组卡片：导读 · 批注 · AI 研读）

struct InspectorPanel: View {
    @EnvironmentObject var app: AppState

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
            .padding(.vertical, 9)

            Divider()

            switch app.panel {
            case .guide: CaseGuidePanel()
            case .notes: NotesPanel()
            case .ai: AIPanel(ai: app.ai)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// 仿 Case Viewer 右侧卡片式案例导读面板
struct CaseGuidePanel: View {
    @EnvironmentObject var app: AppState

    var activeTocIdx: Int {
        var best = -1
        for n in app.toc where n.idx <= app.activeParaIdx { best = n.idx }
        return best
    }

    var body: some View {
        if let doc = app.currentDoc {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 卡片 1：案例核心档案
                    InspectorSection(title: "案例档案") {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 6) {
                                CategoryPillView(category: doc.resolvedCategory, label: doc.categoryBadge, isGuiding: doc.isGuiding)
                                if !doc.displayCause.isEmpty {
                                    Button {
                                        app.filterBySubCategory(doc.displayCause)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text(doc.displayCause)
                                            Image(systemName: "magnifyingglass").font(.system(size: 8.5))
                                        }
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 6.5).padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                    .buttonStyle(.plain)
                                    .help("筛选同案由/罪名案例")
                                }
                                Spacer(minLength: 0)
                            }

                            Divider().opacity(0.6)

                            if !doc.refNo.isEmpty {
                                MetaInfoRow(label: "入库编号", value: doc.refNo, mono: true) {
                                    app.copyToPasteboard(doc.refNo, label: "已复制入库编号")
                                }
                            }
                            if !doc.caseNo.isEmpty {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    MetaInfoRow(label: "审理案号", value: doc.caseNo) {
                                        app.copyToPasteboard(doc.caseNo, label: "已复制案号")
                                    }
                                    Button {
                                        app.inspectCaseInPKULaw(doc.caseNo)
                                    } label: {
                                        Text("法宝查原文")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                    .buttonStyle(.plain)
                                    .help("通过北大法宝 MCP 查询是否收录本案原文")
                                }
                            }
                            if !doc.court.isEmpty {
                                MetaInfoRow(label: "审理法院", value: doc.court)
                            }
                            let procRegion = [doc.instance, doc.region].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !procRegion.isEmpty {
                                MetaInfoRow(label: "程序地域", value: procRegion)
                            }
                            if !doc.judgeDate.isEmpty {
                                MetaInfoRow(label: "裁判日期", value: doc.judgeDate, mono: true)
                            }
                            if !doc.entryDate.isEmpty {
                                MetaInfoRow(label: "入库日期", value: doc.entryDate, mono: true)
                            }
                            MetaInfoRow(label: "正文字数", value: "\(doc.charCount.formatted()) 字")
                        }
                    }

                    // 卡片 2：篇章导航（TOC）
                    if !app.toc.isEmpty {
                        InspectorSection(title: "篇章目录") {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(app.toc) { node in
                                    let isActive = node.idx == activeTocIdx
                                    Button {
                                        app.gotoPara(idx: node.idx)
                                    } label: {
                                        HStack(spacing: 8) {
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .fill(isActive ? Color.accentColor : Color.primary.opacity(0.14))
                                                .frame(width: 3, height: 14)
                                            Text(node.title)
                                                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                                                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(.leading, CGFloat(max(0, node.level - 2)) * 10)
                                        .padding(.vertical, 5)
                                        .padding(.horizontal, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(isActive ? Color.accentColor.opacity(0.10) : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // 卡片 3：适用法条（点击定位或一键搜本库同法条案例！）
                    let laws = doc.lawRefs
                    if !laws.isEmpty {
                        InspectorSection(title: "关联法条 (\(laws.count))") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(laws, id: \.self) { law in
                                    HStack(spacing: 6) {
                                        Button {
                                            app.js("CR.flashCite(\(app.jsString(law)));")
                                        } label: {
                                            Text(law)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.primary)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .help("在正文中闪烁定位")

                                        Button {
                                            let q = law.replacingOccurrences(of: "《", with: "").replacingOccurrences(of: "》", with: " ")
                                            app.triggerLibrarySearch(query: q, scope: .statute)
                                        } label: {
                                            Image(systemName: "magnifyingglass")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(Color.accentColor)
                                                .frame(width: 22, height: 22)
                                                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                                        }
                                        .buttonStyle(.plain)
                                        .help("在本案例库检索适用该法条的全部案例")
                                    }
                                    if law != laws.last {
                                        Divider().opacity(0.5)
                                    }
                                }
                            }
                        }
                    }

                    // 卡片 4：历审程序关联文书（支持一键查北大法宝原文）
                    let hist = doc.historyLines
                    if !hist.isEmpty {
                        InspectorSection(title: "历审裁判") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(hist, id: \.self) { line in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(line)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .lineSpacing(2)
                                            .textSelection(.enabled)
                                        if let cno = CaseLibraryParser.extractCaseRefs(line).first {
                                            Button {
                                                app.inspectCaseInPKULaw(cno)
                                            } label: {
                                                HStack(spacing: 3) {
                                                    Image(systemName: "doc.text.magnifyingglass")
                                                        .font(.system(size: 9.5))
                                                    Text("在北大法宝核查 \(cno) 原文")
                                                        .font(.system(size: 10.5, weight: .medium))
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
                .padding(13)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "book.pages")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("选择案例后查看结构化导读")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Case Viewer 风格的分组标题 + 圆角白底卡片容器
private struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 3)

            content
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 11)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                )
        }
    }
}

private struct MetaInfoRow: View {
    let label: String
    let value: String
    var mono: Bool = false
    var onCopy: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 11.5).monospacedDigit() : .system(size: 11.5))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onCopy {
                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("复制")
            }
        }
    }
}

// MARK: - 批注面板

struct NotesPanel: View {
    @EnvironmentObject var app: AppState

    var sorted: [Annotation] {
        app.currentAnnotations.sorted { $0.paraIdx < $1.paraIdx }
    }

    var body: some View {
        VStack(spacing: 0) {
            if sorted.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "highlighter").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
                    Text("在正文中划词即可高亮或添加批注")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Text("批注将同步呈现在纸面右侧边注栏")
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach(sorted) { a in
                            NoteRow(annotation: a)
                        }
                    }
                    .padding(12)
                }
            }
            Divider()
            HStack {
                Text("共 \(sorted.count) 条批注")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    app.exportMarkdown()
                } label: {
                    Label("导出笔记", systemImage: "square.and.arrow.up").font(.system(size: 10.5))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
        }
    }
}

struct NoteRow: View {
    @EnvironmentObject var app: AppState
    let annotation: Annotation
    @State private var editing = false
    @State private var text = ""

    var paraNumber: Int {
        app.currentParas.first { $0.idx == annotation.paraIdx }?.number ?? 0
    }

    var colorDot: Color {
        switch annotation.color {
        case "绿色": return .green
        case "蓝色": return .blue
        case "粉色": return .pink
        default: return .yellow
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(colorDot).frame(width: 7, height: 7)
                Text("第 \(paraNumber) 段")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(editing ? "完成" : "编辑") {
                    if editing {
                        app.library.updateAnnotation(id: annotation.id, note: text)
                        app.pushAnnotations()
                    } else {
                        text = annotation.note.isEmpty ? annotation.text : annotation.note
                    }
                    editing.toggle()
                }
                .font(.system(size: 10.5))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button {
                    app.deleteAnnotation(annotation.id)
                } label: {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
            }

            Text("「\(annotation.text.prefix(70))\(annotation.text.count > 70 ? "…" : "")」")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if editing {
                TextEditor(text: $text)
                    .font(.system(size: 12))
                    .frame(height: 58)
                    .padding(4)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            } else if !annotation.note.isEmpty {
                Text(annotation.note)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(app.selectedAnnotation == annotation.id
                              ? Color.accentColor.opacity(0.6)
                              : Color.primary.opacity(0.07), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            app.gotoPara(idx: annotation.paraIdx)
        }
    }
}

// MARK: - AI 研读面板（支持多服务商、自定义接口、本地 Ollama 与实时流式输出）

struct AIPanel: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var ai: AIClient
    @State private var input = ""

    var suggestions: [String] {
        ["提炼本案核心裁判规则与适用要件", "梳理本案争议焦点与法院说理逻辑", "本案的举证责任是如何分配的", "分析本案关联法条的解释边界"]
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部快捷切换与管理条
            HStack(spacing: 6) {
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
                    Button("自定义接口地址 / 模型 / Key 设置…") {
                        app.showSettings = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(ai.isReady ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Text("\(ai.provider.shortName) · \(ai.model)")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .menuStyle(.borderlessButton)

                Spacer(minLength: 4)

                if !ai.messages.isEmpty {
                    Button {
                        ai.reset()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空当前对话")
                }

                Button {
                    app.showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("配置 AI 服务商、自定义 Base URL 与模型")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6.5)
            .background(Color.primary.opacity(0.025))

            Divider()

            if !ai.isReady {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
                    Text("配置 AI 接口启用精读问答")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("支持 OpenAI 兼容自定义中转、Claude、Gemini、Kimi、千问、GLM、DeepSeek 及免 Key 本地 Ollama。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        Button("配置 AI 接口") { app.showSettings = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button("切至本地 Ollama") { ai.provider = .ollama }
                            .controlSize(.small)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if ai.messages.isEmpty {
                                InspectorSection(title: "研读提问建议") {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(suggestions, id: \.self) { s in
                                            Button {
                                                input = s
                                                send()
                                            } label: {
                                                HStack {
                                                    Text(s).font(.system(size: 11.5)).multilineTextAlignment(.leading)
                                                    Spacer()
                                                    Image(systemName: "arrow.up.right").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                                                }
                                                .padding(.vertical, 5)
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
                                MessageBubble(message: m).id(m.id)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: ai.messages.count) { _, _ in
                        if let last = ai.messages.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }

                if let err = ai.errorText {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }

                Divider()
                HStack(spacing: 6) {
                    TextField("围绕当前案例提问…", text: $input, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .lineLimit(1...4)
                        .onSubmit { send() }
                    if ai.isStreaming {
                        Button {
                            ai.stopStreaming()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .help("停止生成")
                    } else {
                        Button {
                            send()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(input.isEmpty ? Color.secondary : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(input.isEmpty)
                    }
                }
                .padding(10)
            }
        }
    }

    func send() {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        input = ""
        app.askAI(q, paraIdx: app.activeParaIdx)
    }
}

struct MessageBubble: View {
    @EnvironmentObject var app: AppState
    let message: ChatMessage
    @State private var showReasoning = false

    var paraRefs: [Int] {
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
                Spacer(minLength: 28)
                Text(message.content)
                    .font(.system(size: 12))
                    .padding(9.5)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                    .textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.system(size: 9.5))
                    Text(message.providerLabel.isEmpty ? "案例研读助手" : message.providerLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                    if message.pending {
                        ProgressView().controlSize(.mini).scaleEffect(0.6)
                    }
                }
                .foregroundStyle(.secondary)

                if !message.reasoning.isEmpty {
                    DisclosureGroup(isExpanded: $showReasoning) {
                        Text(message.reasoning)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .padding(.top, 4)
                            .textSelection(.enabled)
                    } label: {
                        Text(message.pending && message.content.isEmpty ? "正在深度推理…" : "查看推理思考过程")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(message.content.isEmpty ? (message.pending ? "正在生成…" : "…") : message.content)
                    .font(.system(size: 12))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if !paraRefs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            Text("依据定位").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                            ForEach(paraRefs, id: \.self) { n in
                                Button("第\(n)段") {
                                    app.jumpToParaNumber(n)
                                }
                                .font(.system(size: 9.5, weight: .medium))
                                .buttonStyle(.plain)
                                .padding(.horizontal, 6.5).padding(.vertical, 2.5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
        }
    }
}

// MARK: - 批注编辑与设置弹窗

struct NoteSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let draft: NoteDraft
    @State private var text = ""
    @State private var color = "黄色"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加批注 · 第 \(draft.paraNumber) 段")
                .font(.system(size: 13.5, weight: .semibold))
            Text("「\(draft.text.prefix(160))\(draft.text.count > 160 ? "…" : "")」")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

            TextEditor(text: $text)
                .font(.system(size: 12.5))
                .frame(height: 110)
                .padding(4)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))

            HStack(spacing: 8) {
                Text("标记颜色").font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(["黄色", "绿色", "蓝色", "粉色"], id: \.self) { c in
                    Button { color = c } label: {
                        Circle()
                            .fill(colorOf(c))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(color == c ? Color.primary.opacity(0.65) : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    var d = draft
                    d.note = text
                    d.color = color
                    app.saveDraft(d)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear {
            text = draft.note
            color = draft.color.isEmpty ? "黄色" : draft.color
        }
    }

    func colorOf(_ c: String) -> Color {
        switch c {
        case "绿色": return .green
        case "蓝色": return .blue
        case "粉色": return .pink
        default: return .yellow
        }
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss

    // 多服务商 AI 配置草稿
    @State private var selectedPreset: AIProviderPreset = .openaiCompatible
    @State private var aiBaseURL = ""
    @State private var aiKey = ""
    @State private var aiModel = ""
    @State private var fetchedModels: [String] = []
    @State private var aiTesting = false
    @State private var aiStatusMessage: String? = nil
    @State private var aiStatusIsError = false

    // 北大法宝 MCP 全文与网关草稿
    @State private var pkuToken = ""
    @State private var pkuAggURL = ""
    @State private var pkuCaseURL = ""
    @State private var pkuSemanticCaseURL = ""
    @State private var pkuLawURL = ""
    @State private var showAdvancedPKU = false
    @State private var pkuChecking = false
    @State private var pkuStatusMessage: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("设置").font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    // 1. 多服务商通用 AI 设置
                    GroupBox("AI 案例研读（支持多服务商、第三方兼容网关与本地模型）") {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 8) {
                                Text("接口类型").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                Picker("", selection: $selectedPreset) {
                                    ForEach(AIProviderPreset.allCases) { p in
                                        Text(p.displayName).tag(p)
                                    }
                                }
                                .labelsHidden()
                                .onChange(of: selectedPreset) { oldPreset, newPreset in
                                    // 自动暂存前一个服务商的修改并载入新服务商参数
                                    saveDraftToAI(for: oldPreset)
                                    loadDraftFromAI(for: newPreset)
                                }
                            }

                            HStack(spacing: 8) {
                                Text("API 地址").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                TextField(selectedPreset.defaultBaseURL, text: $aiBaseURL)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5).monospaced())
                                Button("默认") {
                                    aiBaseURL = selectedPreset.defaultBaseURL
                                }
                                .controlSize(.small)
                                .help("恢复该服务商默认 Base URL")
                            }

                            HStack(spacing: 8) {
                                Text("API Key").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                SecureField(selectedPreset.keyPlaceholder, text: $aiKey)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5).monospaced())
                            }

                            HStack(spacing: 8) {
                                Text("模型名称").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                TextField(selectedPreset.defaultModel, text: $aiModel)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5).monospaced())

                                let candidates = Array(Set(selectedPreset.suggestedModels + fetchedModels)).sorted()
                                Menu {
                                    ForEach(candidates, id: \.self) { m in
                                        Button(m) { aiModel = m }
                                    }
                                } label: {
                                    Text("选模型")
                                        .font(.system(size: 11))
                                }
                                .menuStyle(.borderedButton)
                                .controlSize(.small)
                                .fixedSize()

                                Button("拉取列表") {
                                    fetchRemoteModels()
                                }
                                .controlSize(.small)
                                .disabled(aiTesting)
                            }

                            HStack(spacing: 8) {
                                Button {
                                    runAIConnectionTest()
                                } label: {
                                    HStack(spacing: 4) {
                                        if aiTesting { ProgressView().controlSize(.mini) }
                                        Text("测试连接")
                                    }
                                }
                                .controlSize(.small)
                                .disabled(aiTesting)

                                if let msg = aiStatusMessage {
                                    Text(msg)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(aiStatusIsError ? Color.red : Color.green)
                                        .lineLimit(2)
                                } else {
                                    Text("可直接填写任意 OpenRouter / OneAPI / NewAPI 中转地址与自定义模型 ID；密钥保存在 macOS 钥匙串。")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer()
                            }
                        }
                        .padding(7)
                    }

                    // 2. 北大法宝全文 MCP 设置
                    GroupBox("北大法宝 MCP（全文检索 · 案号核验 · 法条即看）") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill((!pkuToken.isEmpty || app.pkulaw.isConfigured) ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                if !pkuToken.isEmpty || app.pkulaw.isConfigured {
                                    Text("已配置北大法宝 MCP 凭证（保存在本机钥匙串）")
                                        .font(.system(size: 11, weight: .medium))
                                } else {
                                    Text("未配置凭证（可选：填入在 mcp.pkulaw.com 获取的 Token 启用法宝检索）")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    checkPKUStatus()
                                } label: {
                                    HStack(spacing: 4) {
                                        if pkuChecking { ProgressView().controlSize(.mini) }
                                        Text("检测服务状态")
                                    }
                                }
                                .controlSize(.small)
                                .disabled(pkuChecking)
                            }

                            if let pkuMsg = pkuStatusMessage {
                                Text(pkuMsg)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(pkuMsg.contains("失败") ? Color.red : Color.accentColor)
                            }

                            SecureField("Bearer …（在 mcp.pkulaw.com 控制台获取，加密保存在本机钥匙串）", text: $pkuToken)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5).monospaced())

                            HStack(spacing: 8) {
                                Text("全文/聚合").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                TextField("https://apim-gateway.pkulaw.com/mcp-law-agg/1.0.0/mcp", text: $pkuAggURL)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11).monospaced())
                            }

                            DisclosureGroup("展开子服务网关配置（案例结构段 · 案例语义全文 · 法条原文）", isExpanded: $showAdvancedPKU) {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 8) {
                                        Text("案例结构").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                        TextField("https://apim-gateway.pkulaw.com/mcp-case", text: $pkuCaseURL)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 11).monospaced())
                                    }
                                    HStack(spacing: 8) {
                                        Text("语义全文").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                        TextField("https://apim-gateway.pkulaw.com/mcp-case-search-service", text: $pkuSemanticCaseURL)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 11).monospaced())
                                    }
                                    HStack(spacing: 8) {
                                        Text("法条原文").font(.system(size: 11)).frame(width: 58, alignment: .leading)
                                        TextField("https://apim-gateway.pkulaw.com/mcp-fatiao", text: $pkuLawURL)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 11).monospaced())
                                    }
                                }
                                .padding(.top, 6)
                            }
                            .font(.system(size: 11))
                        }
                        .padding(7)
                    }

                    // 3. 菜单栏常驻与全局速查
                    GroupBox("菜单栏常驻与全局速查（仿 Case Viewer）") {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("在顶部菜单栏显示图标（关闭主窗口后继续驻留）", isOn: Binding(
                                get: { MenuBarController.shared.showInMenuBar },
                                set: { MenuBarController.shared.showInMenuBar = $0 }
                            ))
                            .font(.system(size: 11.5))

                            Toggle("纯菜单栏模式（隐藏程序坞 Dock 图标）", isOn: Binding(
                                get: { MenuBarController.shared.hideDockIcon },
                                set: { MenuBarController.shared.hideDockIcon = $0 }
                            ))
                            .font(.system(size: 11.5))
                            .disabled(!MenuBarController.shared.showInMenuBar)

                            HStack {
                                Text("跨应用全局速查快捷键").font(.system(size: 11))
                                Picker("", selection: Binding(
                                    get: { MenuBarController.shared.shortcutPreset },
                                    set: { MenuBarController.shared.shortcutPreset = $0 }
                                )) {
                                    ForEach(GlobalShortcutPreset.allCases) { p in
                                        Text(p.label).tag(p)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 190)
                                Spacer()
                            }
                        }
                        .padding(7)
                    }

                    // 4. 本地案例库
                    GroupBox("本地案例库") {
                        HStack {
                            Text("当前已入库案例：\(app.library.docs.count.formatted()) 篇")
                                .font(.system(size: 11.5))
                            Spacer()
                            Button("导入 / 同步案例库目录…") {
                                dismiss()
                                app.pickFolder()
                            }
                            .controlSize(.small)
                            Button("在访达中查看数据库") {
                                NSWorkspace.shared.open(Library.shared.appSupport)
                            }
                            .controlSize(.small)
                        }
                        .padding(7)
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxHeight: 500)

            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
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
                    app.toast = "设置已保存（当前 AI：\(selectedPreset.shortName) · \(app.ai.model)）"
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 580)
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
                aiStatusMessage = "已拉取 \(list.count) 个可用模型，可在「选模型」菜单中选择"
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

/// 北大法宝 MCP 全文检索、应用内精读与一键入库工作台
struct PKULawCaseSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @State private var searchInput = ""

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题与法宝检索栏
            HStack(spacing: 10) {
                Image(systemName: "building.columns.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
                Text("北大法宝 MCP 全文检索与精读")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("输入案号（如 (2021)最高法知民终824号）或争议焦点关键词…", text: $searchInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .onSubmit {
                            app.runPKUSearch(searchInput)
                        }
                    if !searchInput.isEmpty {
                        Button {
                            searchInput = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.12)))

                Button("检索全文") {
                    app.runPKUSearch(searchInput)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(searchInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || app.pkuSheetLoading)

                Button("关闭") {
                    app.showPKUSheet = false
                    app.pkuSheetCaseNo = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            // 主体区域：左列匹配案例列表 + 右列应用内完整正文阅读
            if app.pkuSheetLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在通过北大法宝 MCP 检索并装配文书全文…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = app.pkuSheetResult?.errorMessage, !err.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                    Button("检查法宝 MCP 设置") {
                        dismiss()
                        app.showSettings = true
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let resp = app.pkuSheetResult, !resp.items.isEmpty {
                HStack(spacing: 0) {
                    // 左栏：候选文书列表
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("法宝命中 \(resp.items.count) 篇")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                        Divider()

                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(resp.items) { item in
                                    let selected = app.pkuSelectedItem?.id == item.id
                                    Button {
                                        app.selectPKUCase(item)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            if !item.grades.isEmpty || !item.docType.isEmpty {
                                                HStack(spacing: 4) {
                                                    ForEach(item.grades.prefix(2), id: \.self) { g in
                                                        Text(g)
                                                            .font(.system(size: 9.5, weight: .semibold))
                                                            .padding(.horizontal, 5).padding(.vertical, 1)
                                                            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 3.5))
                                                            .foregroundStyle(Color.accentColor)
                                                    }
                                                    if !item.docType.isEmpty {
                                                        Text(item.docType)
                                                            .font(.system(size: 9.5))
                                                            .foregroundStyle(.secondary)
                                                    }
                                                    Spacer()
                                                }
                                            }
                                            Text(item.title)
                                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                            let sub = [item.caseNumber, item.court, item.date].filter { !$0.isEmpty }.joined(separator: " · ")
                                            if !sub.isEmpty {
                                                Text(sub)
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(.tertiary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .padding(9)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(selected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(selected ? Color.accentColor.opacity(0.42) : Color.primary.opacity(0.06))
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(8)
                        }
                    }
                    .frame(width: 268)
                    .background(Color(nsColor: .windowBackgroundColor))

                    Divider()

                    // 右栏：应用内完整判决全文阅读器
                    if let current = app.pkuSelectedItem ?? resp.items.first {
                        PKUFullTextReaderPane(item: current)
                            .environmentObject(app)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(app.pkuQuery.isEmpty
                         ? "输入案号或争议焦点关键词，直接拉取北大法宝文书全文"
                         : "北大法宝暂未检索到「\(app.pkuQuery)」对应全文")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("支持直接阅读审理经过、诉辩主张、本院查明、本院认为、裁判结果全段，并可一键导入本库添加高亮批注与 AI 研读。")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 50)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 900, height: 600)
        .onAppear {
            searchInput = app.pkuQuery
        }
        .onChange(of: app.pkuQuery) { _, newVal in
            if searchInput != newVal { searchInput = newVal }
        }
    }
}

private struct PKUFullTextReaderPane: View {
    @EnvironmentObject var app: AppState
    let item: PKULawCaseItem

    var body: some View {
        VStack(spacing: 0) {
            // 操作工具条
            HStack(spacing: 8) {
                if app.pkuFullTextLoading {
                    ProgressView().controlSize(.mini)
                    Text("正在补全全文结构段…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else if !app.pkuFullTextSource.isEmpty {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                    Text(app.pkuFullTextSource)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    app.importPKUCaseToLibrary(item)
                } label: {
                    Label("导入本库精读（高亮·批注·AI）", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!item.hasFullText && app.pkuFullTextLoading)

                Button("复制全文") {
                    app.copyToPasteboard("\(item.title)\n\(item.caseNumber)\n\n\(item.assembledFullText)", label: "已复制法宝全文")
                }
                .controlSize(.small)

                if !item.url.isEmpty, let u = URL(string: item.url) {
                    Button {
                        NSWorkspace.shared.open(u)
                    } label: {
                        Label("法宝网页", systemImage: "arrow.up.right.square")
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.02))

            Divider()

            // 正文滚动纸面
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.title)
                        .font(.system(size: 17, weight: .bold, design: .serif))
                        .lineSpacing(4)
                        .textSelection(.enabled)

                    let metaLine = ([item.caseNumber, item.court, item.date, item.docType, item.resultType] + item.grades)
                        .filter { !$0.isEmpty }
                        .joined(separator: "  ·  ")
                    if !metaLine.isEmpty {
                        Text(metaLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    if !item.parties.isEmpty || !item.judges.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    }

                    Divider()

                    if !item.gist.isEmpty && !item.gist.contains("库里没有") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("【裁判要旨】")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                            Text(PKULawCaseItem.cleanText(item.gist))
                                .font(.system(size: 13.5, design: .serif))
                                .lineSpacing(5)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if !item.sections.isEmpty {
                        ForEach(item.sections) { sec in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(sec.title)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.primary)
                                Text(sec.content)
                                    .font(.system(size: 14, design: .serif))
                                    .lineSpacing(6)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            .padding(.bottom, 4)
                        }
                    } else if !item.rawFullText.isEmpty {
                        Text(PKULawCaseItem.cleanText(item.rawFullText))
                            .font(.system(size: 14, design: .serif))
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else if !app.pkuFullTextLoading {
                        Text(app.pkuFullTextNote ?? "该文书暂无公开全文段落，可点击右上角「法宝网页」查看。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 20)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

// MARK: - 阅读器 WebView 与桥接

struct ReaderWebView: NSViewRepresentable {
    @ObservedObject var app: AppState

    static var webDir: URL { ReaderWebAssets.webDir }

    func makeCoordinator() -> WebCoordinator { WebCoordinator(app: app) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "bridge")
        cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = false
        wv.allowsMagnification = true
        app.webView = wv
        context.coordinator.webView = wv
        let index = Self.webDir.appendingPathComponent("reader.html")
        wv.loadFileURL(index, allowingReadAccessTo: Self.webDir)
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif

// MARK: - 跨平台阅读器 Web 资源定位与 JS 桥接协调器

enum ReaderWebAssets {
    static var webDir: URL {
        if let res = Bundle.main.resourceURL {
            let u = res.appendingPathComponent("Web")
            if FileManager.default.fileExists(atPath: u.appendingPathComponent("reader.html").path) { return u }
        }
        #if os(macOS)
        let repoWeb = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Web")
        if FileManager.default.fileExists(atPath: repoWeb.appendingPathComponent("reader.html").path) { return repoWeb }
        #endif
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Web")
    }
}

final class WebCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    unowned var app: AppState
    weak var webView: WKWebView?

    init(app: AppState) { self.app = app }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        DispatchQueue.main.async {
            self.handle(type: type, body: body)
        }
    }

    @MainActor
    private func handle(type: String, body: [String: Any]) {
        switch type {
        case "ready":
            app.webReady = true
            if let id = app.currentDocID { app.open(id) }

        case "loaded":
            break

        case "copy":
            if let t = body["text"] as? String {
                app.copyToPasteboard(t, label: "已复制")
            }

        case "copyWithCite":
            let text = body["text"] as? String ?? ""
            let paraIdx = body["paraIdx"] as? Int ?? 0
            let doc = app.currentDoc
            let paraNumber = app.currentParas.first { $0.idx == paraIdx }?.number ?? 0
            let s = Quoting.withCitation(quote: text, doc: doc, paraNumber: paraNumber)
            app.copyToPasteboard(s, label: "已复制（带引注）")

        case "annotate":
            let paraIdx = body["paraIdx"] as? Int ?? 0
            let loc = body["loc"] as? Int ?? 0
            let len = body["len"] as? Int ?? 0
            let text = body["text"] as? String ?? ""
            let color = body["color"] as? String ?? "黄色"
            app.createHighlight(paraIdx: paraIdx, loc: loc, len: len, text: text, color: color)
            app.toast = "已高亮"

        case "requestNote":
            guard let docID = app.currentDocID else { return }
            let paraIdx = body["paraIdx"] as? Int ?? 0
            let loc = body["loc"] as? Int ?? 0
            let len = body["len"] as? Int ?? 0
            let text = body["text"] as? String ?? ""
            let color = body["color"] as? String ?? "黄色"
            app.beginNote(docID: docID, paraIdx: paraIdx, loc: loc, len: len, text: text, color: color)

        case "askAI":
            let text = body["text"] as? String ?? ""
            let paraIdx = body["paraIdx"] as? Int ?? app.activeParaIdx
            if text.isEmpty {
                app.panel = .ai
                app.showPanel = true
                app.compactInspectorTrigger += 1
            } else {
                app.askAI("请解释这段内容的法律含义，并结合本案裁判要旨说明其在论证中的作用：「\(text)」",
                          selection: text, paraIdx: paraIdx)
            }

        case "focusAI":
            app.panel = .ai
            app.showPanel = true
            app.compactInspectorTrigger += 1

        case "searchLibrary":
            if let q = body["query"] as? String, !q.isEmpty {
                let rawScope = body["scope"] as? String ?? ""
                let sc: CaseSearchScope
                switch rawScope {
                case "statute": sc = .statute
                case "causeAndKeywords": sc = .causeAndKeywords
                case "holding": sc = .holding
                default: sc = .all
                }
                app.triggerLibrarySearch(query: q, scope: sc)
            }

        case "findStatus":
            app.findCount = body["count"] as? Int ?? 0
            app.findCurrent = body["current"] as? Int ?? 0

        case "webSearch":
            if let q = body["query"] as? String {
                let kind = body["kind"] as? String ?? ""
                var target: URL?
                if kind == "caseRef" || kind == "guiding" {
                    target = LawTarget.wenshu(caseNo: q) ?? URL(string: "https://wenshu.court.gov.cn/")
                } else if kind == "statute" || kind == "lawRef" {
                    let law = body["law"] as? String ?? ""
                    let name = q.components(separatedBy: "》").first
                        .map { $0.replacingOccurrences(of: "《", with: "") } ?? q
                    target = LawTarget.flkSearch(lawName: name.isEmpty ? law : name)
                        ?? LawTarget.flkSearch(lawName: law)
                        ?? URL(string: "https://flk.npc.gov.cn/")
                } else {
                    target = URL(string: "https://www.bing.com/search?q="
                                 + (q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
                }
                if let target { app.openExternalURL(target) }
            }

        case "savePosition":
            if let id = app.currentDocID, let idx = body["paraIdx"] as? Int {
                UserDefaults.standard.set(idx, forKey: "pos.\(id)")
            }

        case "active", "scroll":
            if let idx = body["paraIdx"] as? Int { app.activeParaIdx = idx }
            if let n = body["paraNumber"] as? Int { app.activeParaNumber = n }

        case "openNote":
            if let id = body["id"] as? String {
                app.panel = .notes
                app.showPanel = true
                app.selectedAnnotation = id
                app.compactInspectorTrigger += 1
            }

        case "editNote":
            if let id = body["id"] as? String {
                app.beginEditAnnotation(id)
            }

        case "deleteNote":
            if let id = body["id"] as? String {
                app.deleteAnnotation(id)
                app.toast = "已删除批注"
            }

        case "openURL":
            if let s = body["url"] as? String, let u = URL(string: s) {
                app.openExternalURL(u)
            }

        case "pkulawCaseLookup":
            let reqId = body["reqId"] as? Int ?? 0
            let caseNo = body["caseNo"] as? String ?? ""
            Task { @MainActor in
                let resp = await app.pkulaw.lookupCase(caseNo: caseNo)
                let payload: [String: Any] = [
                    "reqId": reqId,
                    "caseNo": caseNo,
                    "totalCount": resp.totalCount,
                    "items": resp.items.map(\.dict),
                    "error": resp.errorMessage ?? "",
                ]
                if let d = try? JSONSerialization.data(withJSONObject: payload),
                   let json = String(data: d, encoding: .utf8) {
                    app.js("CR.onPKULawCaseResult(\(json));")
                }
            }

        case "pkulawOpenFullText":
            let caseNo = body["caseNo"] as? String ?? ""
            let gid = body["gid"] as? String
            app.inspectCaseInPKULaw(caseNo, preferredGid: gid)

        case "pkulawImportCase":
            let caseNo = body["caseNo"] as? String ?? ""
            let gid = body["gid"] as? String
            app.importPKUCaseByCaseNo(caseNo, gid: gid)

        case "pkulawLawLookup":
            let reqId = body["reqId"] as? Int ?? 0
            let law = body["law"] as? String ?? ""
            let article = body["article"] as? String ?? ""
            Task { @MainActor in
                let resp = await app.pkulaw.lookupLawArticle(lawName: law, articleRaw: article)
                var payload = resp.dict
                payload["reqId"] = reqId
                if let d = try? JSONSerialization.data(withJSONObject: payload),
                   let json = String(data: d, encoding: .utf8) {
                    app.js("CR.onPKULawArticleResult(\(json));")
                }
            }

        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.app.webReady = true
            if let id = self.app.currentDocID { self.app.open(id) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.app.autoPickCompare()
            }
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https" {
            app.openExternalURL(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}

extension AppState {
    var settingsBinding: Binding<ReaderSettings> {
        Binding(
            get: { self.settings },
            set: { newValue in
                self.settings = newValue
                self.pushSettings()
            }
        )
    }
}
