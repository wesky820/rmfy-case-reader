import SwiftUI
import Combine
import PDFKit
import WebKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - 阅读器排版设置（v2 默认跟随系统外观，彻底消除黑白割裂）

struct ReaderSettings: Codable, Equatable {
    var font: String = "songti"       // songti / pingfang / kaiti / fangsong / heiti
    var size: Double = 17
    var leading: Double = 1.92
    var width: Double = 38
    var theme: String = "system"      // system / light / sepia / dark
    var numbers: Bool = true
    var indent: Int = 2

    static let key = "reader.settings.v2"

    static func load() -> ReaderSettings {
        if let d = UserDefaults.standard.data(forKey: Self.key),
           let s = try? JSONDecoder().decode(ReaderSettings.self, from: d) {
            return s
        }
        return ReaderSettings()
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(d, forKey: Self.key)
        }
    }

    func effectiveTheme(systemDark: Bool) -> String {
        if theme == "system" {
            return systemDark ? "dark" : "light"
        }
        return theme
    }

    var preferredColorScheme: ColorScheme? {
        switch theme {
        case "light", "sepia": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    func dict(systemDark: Bool) -> [String: Any] {
        [
            "font": font,
            "size": size,
            "leading": leading,
            "width": width,
            "theme": theme,
            "effectiveTheme": effectiveTheme(systemDark: systemDark),
            "numbers": numbers,
            "indent": indent,
        ]
    }

    var fontNameCN: String {
        switch font {
        case "songti": return "宋体"
        case "pingfang": return "苹方"
        case "kaiti": return "楷体"
        case "fangsong": return "仿宋"
        case "heiti": return "黑体"
        default: return "宋体"
        }
    }
}

enum Panel: String, CaseIterable, Identifiable {
    case guide = "导读"
    case notes = "批注"
    case ai = "AI 研读"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .guide: return "book.pages"
        case .notes: return "highlighter"
        case .ai: return "sparkles"
        }
    }
}

struct NoteDraft: Identifiable {
    let id = UUID()
    var docID: String
    var paraIdx: Int
    var paraNumber: Int
    var loc: Int
    var len: Int
    var text: String
    var note: String
    var color: String
    var existingID: String?
}

/// 按需懒导出的案例 Markdown 文件载体（仅在用户点击分享/导出时才生成磁盘文件，零滚动渲染开销）
struct CaseMarkdownTransferable: Transferable {
    let docID: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { item in
            let url = try await MainActor.run {
                try Library.shared.exportMarkdown(docID: item.docID, includeAnnotations: true)
            }
            return SentTransferredFile(url)
        }
    }
}

// MARK: - 应用全局状态

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    let library = Library.shared
    let ai = AIClient()
    let pkulaw = PKULawClient.shared
    let compare = CompareState()

    @Published var currentDocID: String?
    @Published var toc: [TocNode] = []
    @Published var citeCount = 0
    @Published var activeParaIdx = 0
    @Published var activeParaNumber = 0

    // 侧边栏与检查器开关
    @Published var showSidebar = true
    @Published var panel: Panel = .guide
    @Published var showPanel = true

    // 案例库多维检索与筛选状态（核心：搜案例，而非搜 PDF 碎片）
    @Published var caseQuery: String = ""
    @Published var categoryFilter: CaseCategoryFilter = .all
    @Published var subCategoryFilter: String = ""
    @Published var searchScope: CaseSearchScope = .all
    @Published var sortOrder: CaseSortOrder = .relevance
    @Published var caseResults: [CaseSearchResult] = []
    @Published var focusCaseSearchTrigger: Int = 0

    // 当前案例文内查找状态（⌘F）
    @Published var showFindBar = false
    @Published var findText: String = ""
    @Published var findCount: Int = 0
    @Published var findCurrent: Int = 0
    @Published var focusFindTrigger: Int = 0

    // 阅读与系统状态
    @Published var settings = ReaderSettings.load()
    @Published var systemIsDark: Bool = false
    @Published var noteDraft: NoteDraft?
    @Published var showSettings = false
    @Published var toast: String?
    @Published var importing = false
    @Published var importStatus = ""
    @Published var selectedAnnotation: String?
    @Published var webReady = false
    @Published var showCompare = false
    @Published var showPDF = false
    @Published var showFileImporter = false
    @Published var compactPopToLibraryTrigger = 0
    @Published var compactInspectorTrigger = 0

    // 北大法宝全文检索与精读工作台状态
    @Published var showPKUSheet: Bool = false
    @Published var pkuQuery: String = ""
    @Published var pkuSheetCaseNo: String? = nil
    @Published var pkuSheetLoading: Bool = false
    @Published var pkuSheetResult: PKULawCaseResponse? = nil
    @Published var pkuSelectedItem: PKULawCaseItem? = nil
    @Published var pkuFullTextLoading: Bool = false
    @Published var pkuFullTextSource: String = ""
    @Published var pkuFullTextNote: String? = nil

    private var searchDebounceTask: Task<Void, Never>?

    var currentPDFURL: URL? {
        guard let p = currentDoc?.pdfPath, !p.isEmpty else { return nil }
        return FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
    }

    func togglePDF() {
        guard currentPDFURL != nil else {
            toast = "本篇未附官方样张 PDF"
            return
        }
        showPDF.toggle()
    }

    weak var webView: WKWebView?
    private(set) var loadedDocID: String?
    private var pendingTargetParaIdx: Int?
    private var pendingHighlightQuery: String?

    private init() {
        if ProcessInfo.processInfo.environment["CR_COMPARE"] == "1" {
            showCompare = true
        }
        if ProcessInfo.processInfo.environment["CR_PDF"] == "1" {
            showPDF = true
        }
        if let p = ProcessInfo.processInfo.environment["CR_THEME"], !p.isEmpty {
            settings.theme = p
        }
        if let p = ProcessInfo.processInfo.environment["CR_PANEL"] {
            showPanel = (p != "none")
            switch p {
            case "ai": panel = .ai
            case "notes": panel = .notes
            case "none": showPanel = false
            default: panel = .guide
            }
        }
        NotificationCenter.default.addObserver(forName: .caseReaderAnnotationsChanged,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.objectWillChange.send()
                self.pushAnnotations()
            }
        }
        if let last = UserDefaults.standard.string(forKey: "lastDoc"),
           library.doc(id: last) != nil {
            currentDocID = last
        } else if let first = library.docs.first {
            currentDocID = first.id
        }
    }

    var currentDoc: CaseDoc? { currentDocID.flatMap { library.doc(id: $0) } }
    var currentParas: [Para] { currentDocID.map { library.paras(for: $0) } ?? [] }
    var currentAnnotations: [Annotation] { currentDocID.map { library.annotations(for: $0) } ?? [] }

    // MARK: - 案例库检索与多维筛选

    var isCaseSearchActive: Bool {
        !caseQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 浏览模式下按分类、案由、排序筛选后的案例列表
    var browsedDocs: [CaseDoc] {
        var list = library.docs.filter { doc in
            guard categoryFilter.matches(doc) else { return false }
            if !subCategoryFilter.isEmpty && doc.displayCause != subCategoryFilter { return false }
            return true
        }
        switch sortOrder {
        case .relevance:
            break
        case .entryDateDesc:
            list.sort { ($0.entryDate, $0.refNo) > ($1.entryDate, $1.refNo) }
        case .judgeDateDesc:
            list.sort { ($0.judgeDate, $0.refNo) > ($1.judgeDate, $1.refNo) }
        }
        return list
    }

    /// 当前一级分类下的高频案由/罪名统计（供侧边栏二级筛选）
    var availableSubCategories: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for d in library.docs where categoryFilter.matches(d) {
            let sub = d.displayCause
            if !sub.isEmpty { counts[sub, default: 0] += 1 }
        }
        return counts.map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    func countForCategory(_ filter: CaseCategoryFilter) -> Int {
        library.docs.reduce(0) { $0 + (filter.matches($1) ? 1 : 0) }
    }

    func scheduleCaseSearch(immediate: Bool = false) {
        searchDebounceTask?.cancel()
        let q = caseQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            caseResults = []
            return
        }
        if immediate {
            executeCaseSearch()
        } else {
            searchDebounceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled else { return }
                self.executeCaseSearch()
            }
        }
    }

    func executeCaseSearch() {
        let q = caseQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            caseResults = []
            return
        }
        caseResults = library.searchCases(
            query: q,
            categoryFilter: categoryFilter,
            subCategoryFilter: subCategoryFilter,
            scope: searchScope,
            sort: sortOrder,
            limit: 300
        )
    }

    /// 从正文关键词、法条浮层或导读面板一键发起本案例库检索
    func triggerLibrarySearch(query: String, scope: CaseSearchScope = .all, resetCategory: Bool = true) {
        showSidebar = true
        if resetCategory {
            categoryFilter = .all
            subCategoryFilter = ""
        }
        searchScope = scope
        caseQuery = query
        executeCaseSearch()
        compactPopToLibraryTrigger += 1
    }

    func filterBySubCategory(_ cause: String) {
        showSidebar = true
        subCategoryFilter = (subCategoryFilter == cause) ? "" : cause
        if isCaseSearchActive { executeCaseSearch() }
        compactPopToLibraryTrigger += 1
    }

    // MARK: - 打开案例

    func open(_ docID: String, targetParaIdx: Int? = nil, highlightQuery: String? = nil) {
        guard let doc = library.doc(id: docID) else { return }
        if showPDF && doc.pdfPath.isEmpty { showPDF = false }
        currentDocID = docID
        UserDefaults.standard.set(docID, forKey: "lastDoc")
        library.touch(docID: docID)
        let paras = library.paras(for: docID)
        let built = HTMLBuilder.render(doc: doc, paras: paras)
        toc = built.toc
        citeCount = built.citeCount
        loadedDocID = docID
        if let targetParaIdx { pendingTargetParaIdx = targetParaIdx }
        if let highlightQuery { pendingHighlightQuery = highlightQuery }
        pushDocToWeb(targetParaIdx: targetParaIdx ?? pendingTargetParaIdx,
                     highlightQuery: highlightQuery ?? pendingHighlightQuery)
    }

    func openSearchResult(_ res: CaseSearchResult) {
        let q = caseQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        open(res.doc.id, targetParaIdx: res.targetParaIdx, highlightQuery: q.isEmpty ? nil : q)
    }

    func reloadCurrent() {
        guard let id = currentDocID else { return }
        open(id)
    }

    func autoPickCompare() {
        guard showCompare, compare.rightDocID == nil else { return }
        let cur = currentDoc
        let others = library.docs.filter { $0.id != currentDocID }
        let pick = others.first { !$0.displayCause.isEmpty && $0.displayCause == cur?.displayCause }
            ?? others.first { !$0.court.isEmpty && $0.court == cur?.court }
            ?? others.first
        if let pick {
            compare.rightDocID = pick.id
            pushRight()
        }
    }

    private func pushDocToWeb(targetParaIdx: Int? = nil, highlightQuery: String? = nil) {
        guard let doc = currentDoc, webView != nil, webReady else { return }
        pendingTargetParaIdx = nil
        pendingHighlightQuery = nil
        let paras = currentParas
        let built = HTMLBuilder.render(doc: doc, paras: paras)
        var payload: [String: Any] = [
            "meta": [
                "id": doc.id, "title": doc.title, "caseNo": doc.caseNo,
                "court": doc.court, "cause": doc.displayCause, "kind": doc.kind.rawValue,
                "refNo": doc.refNo, "category": doc.categoryBadge, "subCategory": doc.subCategory,
                "region": doc.region, "instance": doc.instance, "keywords": doc.keywords,
                "holding": doc.holding, "relatedIndex": doc.relatedIndex, "pdfPath": doc.pdfPath,
                "judgeDate": doc.judgeDate, "charCount": doc.charCount, "pageCount": doc.pageCount,
            ],
            "html": built.html,
            "toc": built.toc.map { ["idx": $0.idx, "level": $0.level, "title": $0.title] },
            "settings": settings.dict(systemDark: systemIsDark),
            "annotations": currentAnnotations.map {
                ["id": $0.id, "paraIdx": $0.paraIdx, "loc": $0.loc, "len": $0.len,
                 "text": $0.text, "note": $0.note, "color": $0.color, "kind": $0.kind.rawValue]
            },
        ]
        payload["docID"] = doc.id
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              var json = String(data: data, encoding: .utf8) else { return }
        json = json.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        js("CR.setDoc(\(json));")

        if let q = highlightQuery ?? (showFindBar && !findText.isEmpty ? findText : nil), !q.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.js("CR.findInDoc(\(self.jsString(q)));")
                if let targetParaIdx {
                    self.js("CR.gotoParaIdx(\(targetParaIdx), true);")
                }
            }
        } else if let targetParaIdx {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.js("CR.gotoParaIdx(\(targetParaIdx), true);")
            }
        } else {
            let key = "pos.\(doc.id)"
            let pos = UserDefaults.standard.integer(forKey: key)
            if pos > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self.js("CR.gotoParaIdx(\(pos), false);")
                }
            }
        }
    }

    // MARK: - 文内精确查找（⌘F）

    func openFindBar() {
        showFindBar = true
        if findText.isEmpty, isCaseSearchActive {
            findText = caseQuery
        }
        focusFindTrigger += 1
        if !findText.isEmpty { runInDocFind() }
    }

    func closeFindBar() {
        showFindBar = false
        findCount = 0
        findCurrent = 0
        js("CR.clearFind();")
    }

    func runInDocFind() {
        let q = findText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            findCount = 0
            findCurrent = 0
            js("CR.clearFind();")
        } else {
            js("CR.findInDoc(\(jsString(q)));")
        }
    }

    func findNext() { js("CR.findStep(1);") }
    func findPrev() { js("CR.findStep(-1);") }

    // MARK: - JS 桥接

    func js(_ code: String) {
        webView?.evaluateJavaScript(code, completionHandler: nil)
    }

    func pushRight() {
        guard let id = compare.rightDocID else { return }
        NotificationCenter.default.post(name: .caseReaderPushCompare, object: id)
    }

    func jsString(_ s: String) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: [s]),
           let str = String(data: d, encoding: .utf8) {
            return String(str.dropFirst().dropLast())
        }
        return "\"\""
    }

    func pushSettings() {
        settings.save()
        if let d = try? JSONSerialization.data(withJSONObject: settings.dict(systemDark: systemIsDark)),
           let s = String(data: d, encoding: .utf8) {
            js("CR.setSettings(\(s));")
            compare.rightWebView?.evaluateJavaScript("CR.setSettings(\(s));", completionHandler: nil)
        }
    }

    func updateSystemAppearance(isDark: Bool) {
        guard systemIsDark != isDark else { return }
        systemIsDark = isDark
        if settings.theme == "system" {
            pushSettings()
        }
    }

    func pushAnnotations() {
        guard let docID = currentDocID else { return }
        let arr = library.annotations(for: docID).map {
            ["id": $0.id, "paraIdx": $0.paraIdx, "loc": $0.loc, "len": $0.len,
             "text": $0.text, "note": $0.note, "color": $0.color, "kind": $0.kind.rawValue] as [String: Any]
        }
        if let d = try? JSONSerialization.data(withJSONObject: arr),
           let s = String(data: d, encoding: .utf8) {
            js("CR.setAnnotations(\(s));")
        }
    }

    func gotoPara(idx: Int) {
        if showPDF { showPDF = false }
        js("CR.gotoParaIdx(\(idx), true);")
    }

    // MARK: - 导入（自动识别案例库结构，绝不将 _pdf 误导入）

    func pickFiles() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.pdf, .plainText, .rtf, UTType("org.openxmlformats.wordprocessingml.document") ?? .data]
        panel.message = "选择要导入的法律文书（PDF / DOCX / DOC / TXT / MD）"
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
        #elseif os(iOS)
        showFileImporter = true
        #endif
    }

    #if os(macOS)
    func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择人民法院案例库目录（含 law2.db 或分类目录）或文书文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFolder(url)
    }
    #endif

    func importSecurityScopedURLs(_ urls: [URL]) {
        importURLs(urls, securityScoped: true)
    }

    func importURLs(_ urls: [URL], securityScoped: Bool = false) {
        guard !urls.isEmpty else { return }
        importing = true
        importStatus = "正在解析 0/\(urls.count)…"
        Task.detached(priority: .userInitiated) {
            var lastDoc: String?
            var lastError: String?
            for (i, u) in urls.enumerated() {
                let accessed = securityScoped ? u.startAccessingSecurityScopedResource() : false
                defer {
                    if accessed { u.stopAccessingSecurityScopedResource() }
                }
                do {
                    let doc = try Library.shared.importFile(u)
                    lastDoc = doc.id
                } catch {
                    lastError = error.localizedDescription
                    NSLog("[CaseReader] 导入失败 \(u.lastPathComponent): \(error.localizedDescription)")
                }
                let msg = "正在解析 \(i + 1)/\(urls.count)…"
                await MainActor.run { self.importStatus = msg }
            }
            let final = lastDoc
            let errMsg = lastError
            await MainActor.run {
                self.importing = false
                self.importStatus = ""
                if let f = final {
                    self.open(f)
                    self.toast = "已导入文书"
                } else if let errMsg {
                    self.toast = errMsg
                }
            }
        }
    }

    func importFolder(_ url: URL) {
        importing = true
        if CaseLibraryImporter.isCaseLibraryDirectory(url) {
            importStatus = "正在导入案例库…"
            Task { @MainActor in
                let importer = CaseLibraryImporter(library: Library.shared)
                let stats = importer.importTree(root: url, cleanDuplicates: false) { done, total in
                    self.importStatus = "已入库 \(done)/\(total)…"
                }
                self.importing = false
                self.importStatus = ""
                self.toast = "案例库同步完成：新增/更新 \(stats.imported) 篇（自动去重 \(stats.deduplicated) 篇）"
                if self.currentDocID == nil, let first = self.library.docs.first {
                    self.open(first.id)
                }
            }
            return
        }

        importStatus = "正在扫描文件夹…"
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
            let allItems = (en.allObjects as? [URL]) ?? []
            let files = allItems.filter { f in
                !f.deletingLastPathComponent().lastPathComponent.hasSuffix("_pdf")
                    && Ingest.supportedExtensions.contains(f.pathExtension.lowercased())
            }
            var ok = 0
            for (i, f) in files.enumerated() {
                if (try? Library.shared.importFile(f)) != nil { ok += 1 }
                let msg = "正在导入 \(i + 1)/\(files.count)"
                await MainActor.run { self.importStatus = msg }
            }
            let importedCount = ok
            await MainActor.run {
                self.importing = false
                self.importStatus = ""
                self.toast = "已导入 \(importedCount) 份文书"
            }
        }
    }

    // MARK: - 批注

    func createHighlight(paraIdx: Int, loc: Int, len: Int, text: String, color: String, note: String = "") {
        guard let docID = currentDocID else { return }
        let a = Annotation(docID: docID, paraIdx: paraIdx, loc: loc, len: len,
                           text: text, note: note, kind: note.isEmpty ? .highlight : .note,
                           color: color)
        library.addAnnotation(a)
        pushAnnotations()
        if !note.isEmpty { selectedAnnotation = a.id }
    }

    func beginNote(docID: String, paraIdx: Int, loc: Int, len: Int, text: String, color: String) {
        let paraNumber = library.paras(for: docID).first { $0.idx == paraIdx }?.number ?? 0
        noteDraft = NoteDraft(docID: docID, paraIdx: paraIdx, paraNumber: paraNumber,
                              loc: loc, len: len, text: text, note: "", color: color, existingID: nil)
    }

    func beginEditAnnotation(_ id: String) {
        guard let docID = currentDocID,
              let ann = library.annotations(for: docID).first(where: { $0.id == id }) else { return }
        let paraNumber = library.paras(for: docID).first { $0.idx == ann.paraIdx }?.number ?? 0
        noteDraft = NoteDraft(docID: docID, paraIdx: ann.paraIdx, paraNumber: paraNumber,
                              loc: ann.loc, len: ann.len, text: ann.text, note: ann.note,
                              color: ann.color, existingID: ann.id)
    }

    func openPKUSheet(initialQuery: String = "") {
        let clean = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        showPKUSheet = true
        if !clean.isEmpty {
            runPKUSearch(clean)
        }
    }

    func inspectCaseInPKULaw(_ caseNo: String, preferredGid: String? = nil) {
        let clean = caseNo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            showPKUSheet = true
            return
        }
        showPKUSheet = true
        runPKUSearch(clean, preferredGid: preferredGid)
    }

    func runPKUSearch(_ query: String, preferredGid: String? = nil) {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        pkuQuery = clean
        pkuSheetCaseNo = clean
        pkuSheetLoading = true
        pkuSheetResult = nil
        pkuSelectedItem = nil
        pkuFullTextSource = ""
        pkuFullTextNote = nil
        Task { @MainActor in
            let resp = await pkulaw.searchCasesUniversal(query: clean)
            guard self.pkuQuery == clean else { return }
            self.pkuSheetResult = resp
            self.pkuSheetLoading = false
            if let gid = preferredGid, !gid.isEmpty,
               let target = resp.items.first(where: { $0.gid == gid }) {
                self.selectPKUCase(target)
            } else if let first = resp.items.first {
                self.selectPKUCase(first)
            }
        }
    }

    func selectPKUCase(_ item: PKULawCaseItem) {
        pkuSelectedItem = item
        pkuFullTextLoading = true
        pkuFullTextSource = ""
        pkuFullTextNote = nil
        Task { @MainActor in
            let full = await pkulaw.fetchFullText(for: item)
            guard self.pkuSelectedItem?.id == item.id else { return }
            self.pkuSelectedItem = full.item
            self.pkuFullTextSource = full.sourceLabel
            self.pkuFullTextNote = full.note ?? full.errorMessage
            self.pkuFullTextLoading = false
        }
    }

    func importPKUCaseToLibrary(_ item: PKULawCaseItem) {
        Task { @MainActor in
            self.toast = "正在拉取北大法宝全文并导入本库…"
            let full = await pkulaw.fetchFullText(for: item)
            do {
                let doc = try library.importPKULawCase(full.item)
                self.showPKUSheet = false
                self.pkuSheetCaseNo = nil
                self.open(doc.id)
                self.toast = "已导入本库精读：\(doc.title)"
            } catch {
                self.toast = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    func importPKUCaseByCaseNo(_ caseNo: String, gid: String?) {
        let clean = caseNo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        Task { @MainActor in
            self.toast = "正在从北大法宝获取 \(clean) 全文…"
            let resp = await pkulaw.searchCasesUniversal(query: clean)
            guard let target = resp.items.first(where: { gid != nil && !gid!.isEmpty && $0.gid == gid }) ?? resp.items.first else {
                self.toast = resp.errorMessage ?? "未在北大法宝检索到该案号正文"
                return
            }
            let full = await pkulaw.fetchFullText(for: target)
            do {
                let doc = try library.importPKULawCase(full.item)
                self.open(doc.id)
                self.toast = "已导入本库精读：\(doc.title)"
            } catch {
                self.toast = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    func saveDraft(_ draft: NoteDraft) {
        if let existing = draft.existingID {
            library.updateAnnotation(id: existing, note: draft.note)
            library.updateAnnotationColor(id: existing, color: draft.color)
            pushAnnotations()
        } else {
            let a = Annotation(docID: draft.docID, paraIdx: draft.paraIdx, loc: draft.loc,
                               len: draft.len, text: draft.text, note: draft.note,
                               kind: .note, color: draft.color)
            library.addAnnotation(a)
            pushAnnotations()
        }
        noteDraft = nil
    }

    func demoAnnotations() {
        guard let docID = currentDocID, !currentParas.isEmpty else { return }
        guard library.annotations(for: docID).isEmpty else { return }
        let body = currentParas.filter { $0.kind == .body }
        guard body.count >= 3 else { return }
        let p1 = body[1], p2 = body[2]
        let a1 = Annotation(docID: docID, paraIdx: p1.idx, loc: 0, len: min(12, p1.text.count),
                            text: String(p1.text.prefix(12)),
                            note: "核心争议焦点与裁判规则提炼。",
                            kind: .note, color: "黄色")
        let a2 = Annotation(docID: docID, paraIdx: p2.idx, loc: 4, len: min(10, max(1, p2.text.count - 4)),
                            text: String(p2.text.dropFirst(4).prefix(10)), note: "",
                            kind: .highlight, color: "绿色")
        library.addAnnotation(a1)
        library.addAnnotation(a2)
        pushAnnotations()
    }

    func deleteAnnotation(_ id: String) {
        library.deleteAnnotation(id: id)
        pushAnnotations()
    }

    // MARK: - AI

    func askAI(_ question: String, selection: String? = nil, paraIdx: Int? = nil) {
        panel = .ai
        showPanel = true
        compactInspectorTrigger += 1
        ai.ask(question, doc: currentDoc, paras: currentParas,
               focusedPara: paraIdx ?? activeParaIdx, selection: selection)
    }

    func jumpToParaNumber(_ n: Int) {
        if showPDF { showPDF = false }
        js("CR.gotoParaNumber(\(n));")
    }

    // MARK: - 导出 / 打印 / 跨平台系统交互

    func prepareMarkdownExportURL() -> URL? {
        guard let doc = currentDoc else { return nil }
        return try? library.exportMarkdown(docID: doc.id, includeAnnotations: true)
    }

    #if os(macOS)
    func exportMarkdown() {
        guard let doc = currentDoc else { return }
        do {
            let url = try library.exportMarkdown(docID: doc.id, includeAnnotations: true)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(doc.title).md"
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
            panel.message = "导出为 Markdown（含案例信息与批注）"
            if panel.runModal() == .OK, let dest = panel.url {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: url, to: dest)
                toast = "已导出：\(dest.lastPathComponent)"
            }
        } catch {
            toast = "导出失败：\(error.localizedDescription)"
        }
    }

    func printDoc() {
        guard let wv = webView else { return }
        let op = NSPrintOperation(view: wv, printInfo: {
            let info = NSPrintInfo()
            info.topMargin = 48; info.bottomMargin = 48
            info.leftMargin = 56; info.rightMargin = 56
            info.horizontalPagination = .fit
            info.verticalPagination = .automatic
            return info
        }())
        op.run()
    }
    #elseif os(iOS)
    func printDoc() {
        guard let wv = webView else { return }
        let controller = UIPrintInteractionController.shared
        let printInfo = UIPrintInfo(dictionary: nil)
        printInfo.jobName = currentDoc?.title ?? "人民法院案例库"
        printInfo.outputType = .general
        controller.printInfo = printInfo
        controller.printFormatter = wv.viewPrintFormatter()
        if UIDevice.current.userInterfaceIdiom == .pad {
            let anchor = CGRect(x: wv.bounds.midX, y: 16, width: 1, height: 1)
            controller.present(from: anchor, in: wv, animated: true, completionHandler: nil)
        } else {
            controller.present(animated: true, completionHandler: nil)
        }
    }
    #endif

    func openExternalURL(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #elseif os(iOS)
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        #endif
    }

    func copyToPasteboard(_ s: String, label: String = "已复制") {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = s
        #endif
        toast = label
    }
}

#if os(macOS)
// MARK: - macOS 应用入口

@main
struct CaseReaderApp: App {
    @StateObject private var app = AppState.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("人民法院案例库阅读器") {
            ContentView()
                .environmentObject(app)
                .environmentObject(MenuBarController.shared)
                .background(MainWindowAccessor())
                .preferredColorScheme(app.settings.preferredColorScheme)
                .frame(minWidth: 1080, minHeight: 720)
        }
        .defaultSize(width: 1560, height: 980)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入案例库目录 / 文件夹…") { app.pickFolder() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("导入单篇文书…") { app.pickFiles() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .saveItem) {
                Button("导出为 Markdown…") { app.exportMarkdown() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("打印…") { app.printDoc() }
                    .keyboardShortcut("p")
            }
            CommandMenu("检索与阅读") {
                Button("全局速查浮窗") {
                    MenuBarController.shared.toggleFloatingSearchPanel()
                }
                .keyboardShortcut("k", modifiers: [.command, .option])

                Button("检索全库案例") {
                    app.showSidebar = true
                    app.focusCaseSearchTrigger += 1
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Button("在北大法宝检索全文案例…") {
                    app.openPKUSheet(initialQuery: app.caseQuery)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("在当前案例内查找") {
                    app.openFindBar()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("查找下一个") { app.findNext() }
                    .keyboardShortcut("g", modifiers: .command)

                Button("查找上一个") { app.findPrev() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])

                Divider()
                Button("切换左侧案例导航") { app.showSidebar.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                Button("切换右侧导读栏") { app.showPanel.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Divider()
                Button("放大字号") {
                    app.settings.size = min(30, app.settings.size + 1); app.pushSettings()
                }.keyboardShortcut("+", modifiers: .command)
                Button("缩小字号") {
                    app.settings.size = max(12, app.settings.size - 1); app.pushSettings()
                }.keyboardShortcut("-", modifiers: .command)
                Button("打开设置…") { app.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !MenuBarController.shared.showInMenuBar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MenuBarController.shared.openMainReaderWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MenuBarController.shared.allowTermination = true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 命令行：CR_IMPORT_CASES=<根目录> 一键导入案例库（含 law2.db 与配套样张，自动按 ref_no 去重）
        if let root = ProcessInfo.processInfo.environment["CR_IMPORT_CASES"] {
            let lib = Library.shared
            let importer = CaseLibraryImporter(library: lib)
            let clean = ProcessInfo.processInfo.environment["CR_KEEP_EXISTING"] != "1"
            print("正在扫描并同步案例库：\(root) (去重重建=\(clean)) …")
            let t0 = Date()
            let stats = importer.importTree(root: URL(fileURLWithPath: root), cleanDuplicates: clean) { done, total in
                if done % 1000 == 0 || done == total {
                    let el = Date().timeIntervalSince(t0)
                    print("  \(done)/\(total)  \(String(format: "%.1f", el))s")
                    fflush(stdout)
                }
            }
            print("同步完成：唯一入库 \(stats.imported) 篇 / 候选 \(stats.total) 篇，过滤重复 \(stats.deduplicated) 篇")
            print("匹配官方样张 PDF \(stats.withPdf) 篇；抽取法条引用 \(stats.lawRefs) 处；关联案号 \(stats.caseRefs) 处")
            print("耗时 \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
            exit(0)
        }
        if let t = ProcessInfo.processInfo.environment["CR_CITE_TEST"] {
            for c in CitationEngine.scan(t) {
                print("HIT [\(c.kind.rawValue)] \(c.display) -> canonical=\(c.canonical)")
            }
            print("HTML:", CiteRenderer.render(t).html)
            exit(0)
        }
        if let dumpPath = ProcessInfo.processInfo.environment["CR_DUMP"] {
            let url = URL(fileURLWithPath: dumpPath)
            do {
                let r = try Ingest.load(url: url)
                print("TITLE: \(r.doc.title)")
                print("CAT: \(r.doc.categoryBadge) | CAUSE: \(r.doc.displayCause) | CASE: \(r.doc.caseNo)")
                print("PARAS: \(r.paras.count)  TOC: \(r.toc.count)")
            } catch {
                print("ERR: \(error.localizedDescription)")
            }
            exit(0)
        }
        MenuBarController.shared.start()
        if !MenuBarController.shared.hideDockIcon {
            NSApp.activate(ignoringOtherApps: true)
        }
        let args = CommandLine.arguments.dropFirst()
        let urls = args.compactMap { arg -> URL? in
            let u = URL(fileURLWithPath: arg)
            return FileManager.default.fileExists(atPath: u.path) ? u : nil
        }
        if !urls.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                AppState.shared.importURLs(urls)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        DispatchQueue.main.async {
            let files = urls.filter { Ingest.supportedExtensions.contains($0.pathExtension.lowercased()) }
            let dirs = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            if !files.isEmpty { AppState.shared.importURLs(files) }
            for d in dirs { AppState.shared.importFolder(d) }
        }
    }
}
#endif
