import Foundation
import Combine
import SQLite3
import zlib

extension Notification.Name {
    static let caseReaderAnnotationsChanged = Notification.Name("CaseReaderAnnotationsChanged")
    static let caseReaderPushCompare = Notification.Name("CaseReaderPushCompare")
    static let caseReaderCompareScroll = Notification.Name("CaseReaderCompareScroll")
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// MARK: - 轻量 SQLite 封装

final class DB {
    private var handle: OpaquePointer?

    init(path: String, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle != nil ? String(cString: sqlite3_errmsg(handle)) : "未知错误"
            if handle != nil { sqlite3_close(handle) }
            throw NSError(domain: "CaseReaderDB", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法打开数据库：\(msg)"])
        }
        sqlite3_busy_timeout(handle, 4000)
        if !readOnly {
            exec("PRAGMA journal_mode=WAL;")
            exec("PRAGMA synchronous=NORMAL;")
        }
    }

    deinit { if handle != nil { sqlite3_close(handle) } }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            if let err { sqlite3_free(err) }
            return false
        }
        return true
    }

    func prepare(_ sql: String) -> Stmt? {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &s, nil) == SQLITE_OK, let s else {
            return nil
        }
        return Stmt(handle: s)
    }

    func run(_ sql: String, _ bind: [Any?] = []) {
        guard let st = prepare(sql) else { return }
        st.bind(bind)
        st.stepVoid()
    }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    func transaction(_ body: () -> Void) {
        exec("BEGIN IMMEDIATE;")
        body()
        exec("COMMIT;")
    }
}

final class Stmt {
    private let handle: OpaquePointer?
    init(handle: OpaquePointer) { self.handle = handle }
    deinit { sqlite3_finalize(handle) }

    func bind(_ values: [Any?]) {
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case nil:
                sqlite3_bind_null(handle, idx)
            case let s as String:
                sqlite3_bind_text(handle, idx, s, -1, SQLITE_TRANSIENT)
            case let n as Int:
                sqlite3_bind_int64(handle, idx, Int64(n))
            case let n as Int64:
                sqlite3_bind_int64(handle, idx, n)
            case let d as Double:
                sqlite3_bind_double(handle, idx, d)
            case let b as Bool:
                sqlite3_bind_int(handle, idx, b ? 1 : 0)
            default:
                sqlite3_bind_text(handle, idx, String(describing: v!), -1, SQLITE_TRANSIENT)
            }
        }
    }

    @discardableResult
    func step() -> Bool { sqlite3_step(handle) == SQLITE_ROW }
    func stepVoid() { sqlite3_step(handle) }

    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(handle, i)) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(handle, i) }
    func text(_ i: Int32) -> String {
        guard let c = sqlite3_column_text(handle, i) else { return "" }
        return String(cString: c)
    }
    func optText(_ i: Int32) -> String? {
        guard sqlite3_column_type(handle, i) != SQLITE_NULL else { return nil }
        return text(i)
    }
}

// MARK: - 案例资料库与案例级检索引擎

final class Library: ObservableObject {

    static let shared = Library()

    @Published private(set) var docs: [CaseDoc] = []
    @Published private(set) var annotations: [Annotation] = []
    @Published var importProgress: String? = nil

    private var db: DB?
    var dbHandle: DB? { db }
    private var docsByID: [String: CaseDoc] = [:]
    private var parasCache: [String: [Para]] = [:]

    var appSupport: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CaseReaderCN", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private init() {
        openDB()
        migrate()
        reload()
    }

    private func openDB() {
        let dbURL = appSupport.appendingPathComponent("library.sqlite")
        if !FileManager.default.fileExists(atPath: dbURL.path) {
            installBundledSeedDatabaseIfNeeded(to: dbURL)
        }
        do {
            db = try DB(path: dbURL.path)
        } catch {
            NSLog("[CaseReader] 数据库打开失败：\(error)")
        }
    }

    /// 首次启动时若本机尚无数据库，自动流式解压内置的 5,652 篇人民法院案例库种子库（seed_cases.sqlite.gz）
    private func installBundledSeedDatabaseIfNeeded(to destination: URL) {
        let fm = FileManager.default
        var candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("seed_cases.sqlite.gz"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/seed_cases.sqlite.gz"),
        ]
        #if os(macOS)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.insert(repoRoot.appendingPathComponent("Resources/seed_cases.sqlite.gz"), at: 1)
        #endif
        guard let seedGZ = candidates.compactMap({ $0 }).first(where: { fm.fileExists(atPath: $0.path) }) else {
            return
        }
        do {
            try Self.gunzipFile(from: seedGZ, to: destination)
        } catch {
            NSLog("[CaseReader] 种子数据库解压失败：\(error.localizedDescription)")
        }
    }

    /// 使用 Darwin 内置 zlib 流式解压 .gz 文件（64KB 分块，跨平台兼容 macOS 与 iOS）
    static func gunzipFile(from sourceURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        let tmpURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(destinationURL.lastPathComponent + ".tmp")
        try? fm.removeItem(at: tmpURL)
        fm.createFile(atPath: tmpURL.path, contents: nil)

        guard let gz = sourceURL.path.withCString({ ptr in gzopen(ptr, "rb") }) else {
            try? fm.removeItem(at: tmpURL)
            throw NSError(domain: "CaseReaderGzip", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法打开压缩文件 \(sourceURL.lastPathComponent)"])
        }

        let outHandle: FileHandle
        do {
            outHandle = try FileHandle(forWritingTo: tmpURL)
        } catch {
            _ = gzclose(gz)
            try? fm.removeItem(at: tmpURL)
            throw error
        }

        let chunkSize = 65_536
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var readFailed = false
        var writeError: Error?
        var totalWritten = 0

        while true {
            let bytesRead: Int32 = buffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return -1 }
                return gzread(gz, base, uInt(chunkSize))
            }
            if bytesRead > 0 {
                let chunk = Data(bytes: buffer, count: Int(bytesRead))
                do {
                    try outHandle.write(contentsOf: chunk)
                    totalWritten += Int(bytesRead)
                } catch {
                    writeError = error
                    break
                }
            } else if bytesRead == 0 {
                break
            } else {
                readFailed = true
                break
            }
        }

        let closeCode = gzclose(gz)
        try? outHandle.close()

        if let writeError {
            try? fm.removeItem(at: tmpURL)
            throw writeError
        }
        if readFailed || closeCode != Z_OK || totalWritten == 0 {
            try? fm.removeItem(at: tmpURL)
            throw NSError(domain: "CaseReaderGzip", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "gzip 流式解压失败 (code=\(closeCode))"])
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tmpURL, to: destinationURL)
    }

    private func migrate() {
        guard let db else { return }
        db.exec("""
        CREATE TABLE IF NOT EXISTS docs(
            id TEXT PRIMARY KEY,
            title TEXT, file_path TEXT, file_name TEXT, kind TEXT,
            court TEXT, case_no TEXT, cause TEXT, judge_date TEXT,
            imported_at REAL, last_opened REAL, open_count INTEGER DEFAULT 0,
            char_count INTEGER, page_count INTEGER, fingerprint TEXT,
            ref_no TEXT, category TEXT, sub_category TEXT, region TEXT, instance TEXT,
            holding TEXT, keywords TEXT, related_index TEXT, pdf_path TEXT,
            is_guiding INTEGER DEFAULT 0, entry_date TEXT DEFAULT ''
        );
        CREATE TABLE IF NOT EXISTS paras(
            doc_id TEXT, idx INTEGER, kind TEXT, text TEXT, number INTEGER,
            PRIMARY KEY(doc_id, idx)
        );
        CREATE TABLE IF NOT EXISTS annotations(
            id TEXT PRIMARY KEY, doc_id TEXT, para_idx INTEGER, loc INTEGER, len INTEGER,
            text TEXT, note TEXT, kind TEXT, color TEXT, created_at REAL
        );
        CREATE TABLE IF NOT EXISTS folders(path TEXT PRIMARY KEY, added_at REAL);
        CREATE INDEX IF NOT EXISTS idx_paras_doc ON paras(doc_id);
        CREATE INDEX IF NOT EXISTS idx_docs_ref ON docs(ref_no);
        """)
        let textCols = ["ref_no", "category", "sub_category", "region", "instance",
                        "holding", "keywords", "related_index", "pdf_path", "entry_date"]
        for c in textCols {
            db.exec("ALTER TABLE docs ADD COLUMN \(c) TEXT DEFAULT ''")
        }
        db.exec("ALTER TABLE docs ADD COLUMN is_guiding INTEGER DEFAULT 0")

        // 段落级索引（兼容旧逻辑及定位）
        db.exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS para_fts USING fts5(
            text, doc_id UNINDEXED, idx UNINDEXED, number UNINDEXED, tokenize='trigram'
        );
        """)

        // 核心：案例级多字段全文索引（一案一行，支持标题/罪名案由/关键词/要旨/关联法条/正文 BM25 权重排序）
        db.exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS case_fts USING fts5(
            title,
            category_cause,
            keywords,
            meta_info,
            holding,
            related_index,
            body_text,
            doc_id UNINDEXED,
            tokenize='trigram'
        );
        """)

        // 若旧库已有 docs 但 case_fts 为空，或需要升级多条文展开索引（user_version < 3），自动重建 case_fts
        ensureCaseFTSPopulated()
    }

    func ensureCaseFTSPopulated() {
        guard let db else { return }
        var docCount = 0
        var ftsCount = 0
        var userVer = 0
        if let s0 = db.prepare("PRAGMA user_version"), s0.step() { userVer = s0.int(0) }
        if let s1 = db.prepare("SELECT count(*) FROM docs"), s1.step() { docCount = s1.int(0) }
        if let s2 = db.prepare("SELECT count(*) FROM case_fts"), s2.step() { ftsCount = s2.int(0) }
        guard docCount > 0 && (ftsCount < docCount / 2 || userVer < 3) else {
            if userVer < 3 { db.exec("PRAGMA user_version = 3;") }
            return
        }

        NSLog("[CaseReader] 正在升级多条文与案例级全文索引 (\(docCount) 篇)…")
        struct Row {
            let id: String; let title: String; let catCause: String; let kw: String
            let meta: String; let holding: String; let related: String; let body: String
        }
        var rows: [Row] = []
        if let st = db.prepare("""
        SELECT d.id, COALESCE(d.title,''),
               COALESCE(d.category,'') || ' ' || COALESCE(d.sub_category,'') || ' ' || COALESCE(d.cause,''),
               COALESCE(d.keywords,''),
               COALESCE(d.ref_no,'') || ' ' || COALESCE(d.case_no,'') || ' ' || COALESCE(d.court,'') || ' ' || COALESCE(d.region,'') || ' ' || COALESCE(d.instance,''),
               COALESCE(d.holding,''),
               COALESCE(d.related_index,''),
               COALESCE((SELECT group_concat(p.text, char(10)) FROM paras p WHERE p.doc_id = d.id AND p.kind = 'body'), '')
        FROM docs d
        """) {
            while st.step() {
                rows.append(Row(id: st.text(0), title: st.text(1), catCause: st.text(2), kw: st.text(3),
                                meta: st.text(4), holding: st.text(5), related: st.text(6), body: st.text(7)))
            }
        }

        db.transaction {
            db.exec("DELETE FROM case_fts;")
            for r in rows {
                let expanded = CitationEngine.expandedStatuteSearchIndex(for: r.related)
                let relIndexed = expanded.isEmpty ? r.related : (r.related + "\n" + expanded)
                db.run("""
                INSERT INTO case_fts(title, category_cause, keywords, meta_info, holding, related_index, body_text, doc_id)
                VALUES(?,?,?,?,?,?,?,?)
                """, [r.title, r.catCause, r.kw, r.meta, r.holding, relIndexed, r.body, r.id])
            }
            db.exec("PRAGMA user_version = 3;")
        }
    }

    func clearCache() {
        parasCache.removeAll()
    }

    // MARK: - 读取

    func reload() {
        guard let db else { return }
        var out: [CaseDoc] = []
        var map: [String: CaseDoc] = [:]
        let st = db.prepare("""
        SELECT id,title,file_path,file_name,kind,court,case_no,cause,judge_date,
               imported_at,char_count,page_count,fingerprint,
               COALESCE(ref_no,''),COALESCE(category,''),COALESCE(sub_category,''),
               COALESCE(region,''),COALESCE(instance,''),COALESCE(holding,''),
               COALESCE(keywords,''),COALESCE(related_index,''),COALESCE(pdf_path,''),
               COALESCE(is_guiding,0),COALESCE(entry_date,'')
        FROM docs
        ORDER BY CASE WHEN last_opened IS NOT NULL THEN 0 ELSE 1 END,
                 last_opened DESC,
                 CASE WHEN COALESCE(entry_date,'') != '' THEN entry_date ELSE COALESCE(ref_no,'') END DESC,
                 imported_at DESC
        """)
        if let st {
            while st.step() {
                let rawTitle = st.text(1)
                let refNo = st.text(13)
                let rawCat = st.text(14)
                let subCat = st.text(15)
                let isGuiding = st.int(22) != 0 || rawTitle.contains("指导性案例")
                let doc = CaseDoc(
                    id: st.text(0),
                    title: rawTitle,
                    filePath: st.text(2),
                    fileName: st.text(3),
                    kind: DocKind.detect(from: st.text(4) == "其他" ? rawTitle : st.text(4),
                                         isCaseLibrary: !refNo.isEmpty,
                                         isGuiding: isGuiding),
                    court: st.text(5),
                    caseNo: st.text(6),
                    cause: st.text(7),
                    judgeDate: st.text(8),
                    importedAt: Date(timeIntervalSince1970: st.double(9)),
                    charCount: st.int(10),
                    pageCount: st.int(11),
                    fingerprint: st.text(12),
                    refNo: refNo,
                    category: rawCat,
                    subCategory: subCat,
                    region: st.text(16),
                    instance: st.text(17),
                    holding: st.text(18),
                    keywords: st.text(19),
                    relatedIndex: st.text(20),
                    pdfPath: st.text(21),
                    isGuiding: isGuiding,
                    entryDate: st.text(23)
                )
                out.append(doc)
                map[doc.id] = doc
            }
        }
        docs = out
        docsByID = map
        loadAnnotations()
    }

    func loadAnnotations() {
        guard let db else { return }
        var out: [Annotation] = []
        let st = db.prepare("""
        SELECT id,doc_id,para_idx,loc,len,text,note,kind,color,created_at
        FROM annotations ORDER BY created_at DESC
        """)
        if let st {
            while st.step() {
                out.append(Annotation(
                    id: st.text(0), docID: st.text(1), paraIdx: st.int(2),
                    loc: st.int(3), len: st.int(4), text: st.text(5), note: st.text(6),
                    kind: AnnotationKind(rawValue: st.text(7)) ?? .highlight,
                    color: st.text(8), createdAt: Date(timeIntervalSince1970: st.double(9))
                ))
            }
        }
        annotations = out
        NotificationCenter.default.post(name: .caseReaderAnnotationsChanged, object: nil)
    }

    func doc(id: String) -> CaseDoc? { docsByID[id] }

    func paras(for docID: String) -> [Para] {
        if let cached = parasCache[docID] { return cached }
        guard let db else { return [] }
        var out: [Para] = []
        let st = db.prepare("SELECT idx,kind,text,number FROM paras WHERE doc_id=? ORDER BY idx")
        st?.bind([docID])
        if let st {
            while st.step() {
                out.append(Para(docID: docID, idx: st.int(0),
                                kind: ParaKind(rawValue: st.text(1)) ?? .body,
                                text: st.text(2), number: st.int(3)))
            }
        }
        parasCache[docID] = out
        return out
    }

    func annotations(for docID: String) -> [Annotation] {
        annotations.filter { $0.docID == docID }
    }

    // MARK: - 单篇导入

    @discardableResult
    func importFile(_ url: URL) throws -> CaseDoc {
        // 忽略案例库配套 _pdf 目录下的样张 PDF，防止将样张 PDF 误当作独立文书入库
        if url.pathExtension.lowercased() == "pdf",
           url.deletingLastPathComponent().lastPathComponent.hasSuffix("_pdf") {
            throw IngestError.unsupported("案例库配套样张 PDF 已自动关联至对应案例，无需单独导入")
        }

        let result = try Ingest.load(url: url)
        guard let db else {
            throw NSError(domain: "CaseReader", code: 2, userInfo: [NSLocalizedDescriptionKey: "数据库未就绪"])
        }
        if !result.doc.refNo.isEmpty,
           let existing = docs.first(where: { $0.refNo == result.doc.refNo }) {
            return existing
        }
        if let existing = docs.first(where: { $0.fingerprint == result.doc.fingerprint && $0.filePath == url.path }) {
            return existing
        }

        let d = result.doc
        let bodyText = result.paras.filter { $0.kind == .body }.map(\.text).joined(separator: "\n")
        db.transaction {
            db.run("""
            INSERT OR REPLACE INTO docs(
                id,title,file_path,file_name,kind,court,case_no,cause,
                judge_date,imported_at,char_count,page_count,fingerprint,open_count,
                ref_no,category,sub_category,region,instance,holding,keywords,related_index,pdf_path,
                is_guiding,entry_date
            ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?,?,?,?,?,?,?,?,?,?)
            """, [
                d.id, d.title, d.filePath, d.fileName, d.kind.rawValue,
                d.court, d.caseNo, d.cause, d.judgeDate, d.importedAt.timeIntervalSince1970,
                d.charCount, d.pageCount, d.fingerprint,
                d.refNo, d.category, d.subCategory, d.region, d.instance,
                d.holding, d.keywords, d.relatedIndex, d.pdfPath,
                d.isGuiding ? 1 : 0, d.entryDate
            ])
            db.run("DELETE FROM paras WHERE doc_id=?", [d.id])
            db.run("DELETE FROM para_fts WHERE doc_id=?", [d.id])
            db.run("DELETE FROM case_fts WHERE doc_id=?", [d.id])
            for p in result.paras {
                db.run("INSERT INTO paras(doc_id,idx,kind,text,number) VALUES(?,?,?,?,?)",
                       [d.id, p.idx, p.kind.rawValue, p.text, p.number])
                db.run("INSERT INTO para_fts(text,doc_id,idx,number) VALUES(?,?,?,?)",
                       [p.text, d.id, p.idx, p.number])
            }
            let catCause = "\(d.categoryBadge) \(d.subCategory) \(d.cause)"
            let metaInfo = "\(d.refNo) \(d.caseNo) \(d.court) \(d.region) \(d.instance)"
            db.run("""
            INSERT INTO case_fts(title,category_cause,keywords,meta_info,holding,related_index,body_text,doc_id)
            VALUES(?,?,?,?,?,?,?,?)
            """, [d.title, catCause, d.keywords, metaInfo, d.holding, d.relatedIndex, bodyText, d.id])
        }
        parasCache[d.id] = result.paras
        reload()
        return d
    }

    /// 将北大法宝 MCP 检索到的案例正文直接入库为本机精读文书（支持段落编号、法条高亮、边注与 AI 问答）
    @discardableResult
    func importPKULawCase(_ item: PKULawCaseItem) throws -> CaseDoc {
        guard let db else {
            throw NSError(domain: "CaseReader", code: 2, userInfo: [NSLocalizedDescriptionKey: "数据库未就绪"])
        }
        let seed = item.gid.isEmpty ? "pku:\(item.caseNumber)#\(item.title)" : "pku:\(item.gid)"
        let docID = "pku_" + CaseLibraryImporter.stableID(for: seed)

        let dir = appSupport.appendingPathComponent("PKULawCases", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeFileBase = (item.caseNumber.isEmpty ? item.title : "\(item.caseNumber)_\(item.title)")
            .replacingOccurrences(of: "/", with: "·")
            .replacingOccurrences(of: ":", with: "·")
        let fileName = String(safeFileBase.prefix(90)) + ".txt"
        let fileURL = dir.appendingPathComponent(fileName)
        let fullText = item.assembledFullText
        try fullText.write(to: fileURL, atomically: true, encoding: .utf8)

        var paras: [Para] = []
        var idx = 0
        var bodyNum = 0

        func addPara(_ kind: ParaKind, _ text: String) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            if kind == .body { bodyNum += 1 }
            paras.append(Para(docID: docID, idx: idx, kind: kind, text: t, number: kind == .body ? bodyNum : 0))
            idx += 1
        }

        if !item.parties.isEmpty {
            for p in item.parties.components(separatedBy: CharacterSet(charactersIn: ";；\n")) {
                addPara(.meta, p)
            }
        }
        if !item.agents.isEmpty {
            addPara(.meta, "诉讼代理人：\(item.agents.joined(separator: "；"))")
        }

        let effectiveSections: [PKULawCaseSection] = !item.sections.isEmpty
            ? item.sections
            : PKULawClient.splitRawJudgmentIntoSections(item.rawFullText)

        for sec in effectiveSections {
            addPara(.h2, sec.title)
            for line in sec.content.components(separatedBy: "\n") {
                addPara(.body, line)
            }
        }

        if paras.filter({ $0.kind == .body }).isEmpty, !fullText.isEmpty {
            for line in fullText.components(separatedBy: "\n") {
                addPara(.body, line)
            }
        }

        if !item.judges.isEmpty {
            addPara(.signature, "合议庭 / 审理法官：\(item.judges.joined(separator: "  "))")
        }
        if !item.date.isEmpty {
            addPara(.signature, item.date)
        }

        let charCount = paras.reduce(0) { $0 + ($1.kind == .body ? $1.text.count : 0) }
        let isGuiding = item.grades.contains(where: { $0.contains("指导") }) || item.title.contains("指导性案例")
        let resolvedCat = CaseCategory.resolve(
            rawCategory: item.category,
            caseNo: item.caseNumber,
            title: item.title,
            subCategory: item.cause,
            keywords: item.grades.joined(separator: ",")
        )
        let relatedLines = [item.refereeBasis, item.url.isEmpty ? "" : "北大法宝来源：\(item.url)"]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let kwList = (["北大法宝"] + item.grades + (item.cause.isEmpty ? [] : [item.cause]))
            .filter { !$0.isEmpty }
            .joined(separator: "，")

        let doc = CaseDoc(
            id: docID,
            title: item.title.isEmpty ? item.caseNumber : item.title,
            filePath: fileURL.path,
            fileName: fileName,
            kind: DocKind.detect(from: item.docType.isEmpty ? item.title : item.docType, isCaseLibrary: false, isGuiding: isGuiding),
            court: item.court,
            caseNo: item.caseNumber,
            cause: item.cause,
            judgeDate: item.date,
            importedAt: Date(),
            charCount: max(charCount, fullText.count),
            pageCount: 0,
            fingerprint: "\(seed)#\(charCount)",
            refNo: item.grades.first ?? "北大法宝",
            category: resolvedCat.rawValue,
            subCategory: item.cause,
            region: "",
            instance: item.instance,
            holding: item.gist,
            keywords: kwList,
            relatedIndex: relatedLines,
            pdfPath: "",
            isGuiding: isGuiding,
            entryDate: item.date
        )

        let bodyText = paras.filter { $0.kind == .body }.map(\.text).joined(separator: "\n")
        db.transaction {
            db.run("""
            INSERT OR REPLACE INTO docs(
                id,title,file_path,file_name,kind,court,case_no,cause,
                judge_date,imported_at,last_opened,char_count,page_count,fingerprint,open_count,
                ref_no,category,sub_category,region,instance,holding,keywords,related_index,pdf_path,
                is_guiding,entry_date
            ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?,?,?,?,?,?,?,?,?,?,?)
            """, [
                doc.id, doc.title, doc.filePath, doc.fileName, doc.kind.rawValue,
                doc.court, doc.caseNo, doc.cause, doc.judgeDate,
                doc.importedAt.timeIntervalSince1970, Date().timeIntervalSince1970,
                doc.charCount, doc.pageCount, doc.fingerprint,
                doc.refNo, doc.category, doc.subCategory, doc.region, doc.instance,
                doc.holding, doc.keywords, doc.relatedIndex, doc.pdfPath,
                doc.isGuiding ? 1 : 0, doc.entryDate
            ])
            db.run("DELETE FROM paras WHERE doc_id=?", [doc.id])
            db.run("DELETE FROM para_fts WHERE doc_id=?", [doc.id])
            db.run("DELETE FROM case_fts WHERE doc_id=?", [doc.id])
            for p in paras {
                db.run("INSERT INTO paras(doc_id,idx,kind,text,number) VALUES(?,?,?,?,?)",
                       [doc.id, p.idx, p.kind.rawValue, p.text, p.number])
                db.run("INSERT INTO para_fts(text,doc_id,idx,number) VALUES(?,?,?,?)",
                       [p.text, doc.id, p.idx, p.number])
            }
            let catCause = "\(doc.categoryBadge) \(doc.subCategory) \(doc.cause)"
            let metaInfo = "\(doc.refNo) \(doc.caseNo) \(doc.court) \(doc.region) \(doc.instance)"
            db.run("""
            INSERT INTO case_fts(title,category_cause,keywords,meta_info,holding,related_index,body_text,doc_id)
            VALUES(?,?,?,?,?,?,?,?)
            """, [doc.title, catCause, doc.keywords, metaInfo, doc.holding, doc.relatedIndex, bodyText, doc.id])
        }
        parasCache[doc.id] = paras
        reload()
        return doc
    }

    func remove(docID: String) {
        guard let db else { return }
        db.transaction {
            db.run("DELETE FROM docs WHERE id=?", [docID])
            db.run("DELETE FROM paras WHERE doc_id=?", [docID])
            db.run("DELETE FROM para_fts WHERE doc_id=?", [docID])
            db.run("DELETE FROM case_fts WHERE doc_id=?", [docID])
            db.run("DELETE FROM annotations WHERE doc_id=?", [docID])
        }
        parasCache[docID] = nil
        reload()
    }

    func touch(docID: String) {
        db?.run("UPDATE docs SET last_opened=?, open_count=COALESCE(open_count,0)+1 WHERE id=?",
                [Date().timeIntervalSince1970, docID])
    }

    // MARK: - 案例级多维度检索引擎（按案例聚合、多词 AND、BM25 字段加权、短词精确兜底）

    func searchCases(
        query: String,
        categoryFilter: CaseCategoryFilter = .all,
        subCategoryFilter: String = "",
        scope: CaseSearchScope = .all,
        sort: CaseSortOrder = .relevance,
        limit: Int = 250
    ) -> [CaseSearchResult] {
        let terms = Self.tokenizeQuery(query)
        guard !terms.isEmpty, let db else { return [] }

        let longTerms = terms.filter { $0.count >= 3 }
        let shortTerms = terms.filter { $0.count < 3 }

        var candidates: [(docID: String, rankScore: Double, bodySample: String)] = []

        if !longTerms.isEmpty {
            // 使用 case_fts trigram 极速召回并按字段权重计算 BM25
            let ftsCols = Self.ftsColumns(for: scope)
            let expr = longTerms.map { term -> String in
                let esc = term.replacingOccurrences(of: "\"", with: "\"\"")
                return ftsCols.isEmpty ? "\"\(esc)\"" : "{\(ftsCols)} : \"\(esc)\""
            }.joined(separator: " AND ")

            let sql = """
            SELECT doc_id,
                   -bm25(case_fts, 14.0, 11.0, 10.0, 9.0, 7.0, 6.0, 1.2) AS score,
                   snippet(case_fts, 6, '【', '】', '…', 34) AS body_snip
            FROM case_fts
            WHERE case_fts MATCH ?
            ORDER BY score DESC
            LIMIT 1200
            """
            if let st = db.prepare(sql) {
                st.bind([expr])
                while st.step() {
                    candidates.append((st.text(0), st.double(1), st.text(2)))
                }
            }
        } else {
            // 纯 1-2 字短词查询（如 “自首”、“立功”、“缓刑”、“代持”、“二审”）
            for d in docs {
                if !categoryFilter.matches(d) { continue }
                if !subCategoryFilter.isEmpty && d.displayCause != subCategoryFilter { continue }
                candidates.append((d.id, 1.0, ""))
            }
        }

        // 精细过滤（分类、案由、短词 AND 命中）并生成最佳案例摘要
        var results: [CaseSearchResult] = []
        for cand in candidates {
            guard let doc = docsByID[cand.docID] else { continue }
            if !categoryFilter.matches(doc) { continue }
            if !subCategoryFilter.isEmpty && doc.displayCause != subCategoryFilter { continue }

            // 校验短词命中（及 scope 约束）
            var bodyCache: String? = nil
            func loadBody() -> String {
                if let b = bodyCache { return b }
                let b = paras(for: doc.id).filter { $0.kind == .body }.map(\.text).joined(separator: "\n")
                bodyCache = b
                return b
            }

            if !shortTerms.isEmpty {
                let hay = Self.scopedText(for: doc, scope: scope, bodyLoader: loadBody)
                let allMatched = shortTerms.allSatisfy { hay.localizedCaseInsensitiveContains($0) }
                if !allMatched { continue }
            }

            // 计算最佳命中字段、摘要与加分
            let (fieldLabel, snippet, bonus) = Self.bestCaseSnippet(
                doc: doc,
                terms: terms,
                scope: scope,
                ftsBodySnippet: cand.bodySample,
                bodyLoader: shortTerms.isEmpty ? nil : loadBody
            )

            // 若在正文中命中，可定位首个命中的段落
            var targetIdx: Int? = nil
            if fieldLabel == "裁判理由 / 案情" {
                let ps = paras(for: doc.id)
                targetIdx = ps.first(where: { p in p.kind == .body && terms.contains(where: { p.text.contains($0) }) })?.idx
            }

            results.append(CaseSearchResult(
                doc: doc,
                matchedField: fieldLabel,
                snippet: snippet,
                targetParaIdx: targetIdx,
                score: cand.rankScore + bonus
            ))
        }

        // 排序
        switch sort {
        case .relevance:
            results.sort {
                if abs($0.score - $1.score) > 0.01 { return $0.score > $1.score }
                return $0.doc.entryDate > $1.doc.entryDate
            }
        case .entryDateDesc:
            results.sort { ($0.doc.entryDate, $0.score) > ($1.doc.entryDate, $1.score) }
        case .judgeDateDesc:
            results.sort { ($0.doc.judgeDate, $0.score) > ($1.doc.judgeDate, $1.score) }
        }

        return Array(results.prefix(limit))
    }

    static func tokenizeQuery(_ query: String) -> [String] {
        let cleaned = query
            .replacingOccurrences(of: "《", with: " ")
            .replacingOccurrences(of: "》", with: " ")
        let sep = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,；;、"))
        let rawTokens = cleaned.components(separatedBy: sep)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // 智能拆解连写法条查询：如「民法典第465条」「民法典465条」「刑法第二百六十四条」→ ["民法典", "第465条"]
        let fusedLawArt = try? NSRegularExpression(pattern: #"^([\u4e00-\u9fa5]{2,24}?)(?:第\s*([0-9〇零一二三四五六七八九十百千]{1,10})\s*条(之[一二三四五六七八九十0-9]{1,3})?|([0-9]{1,4})\s*条)$"#)
        let standaloneArt = try? NSRegularExpression(pattern: #"^第?\s*([0-9〇零一二三四五六七八九十百千]{1,10})\s*条(之[一二三四五六七八九十0-9]{1,3})?$"#)

        var expanded: [String] = []
        for tok in rawTokens {
            let ns = tok as NSString
            let full = NSRange(location: 0, length: ns.length)
            if let m = fusedLawArt?.firstMatch(in: tok, range: full) {
                let lawPart = ns.substring(with: m.range(at: 1))
                if m.range(at: 2).location != NSNotFound {
                    let rawNum = ns.substring(with: m.range(at: 2))
                    let zhi = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : ""
                    let normNum = CitationEngine.chineseToInt(rawNum).map { String($0) } ?? rawNum
                    expanded.append(lawPart)
                    expanded.append("第\(normNum)条\(zhi)")
                    continue
                } else if m.range(at: 4).location != NSNotFound {
                    let num = ns.substring(with: m.range(at: 4))
                    expanded.append(lawPart)
                    expanded.append("第\(num)条")
                    continue
                }
            }
            if let m = standaloneArt?.firstMatch(in: tok, range: full), tok.hasPrefix("第") || tok.hasSuffix("条") {
                let rawNum = ns.substring(with: m.range(at: 1))
                let zhi = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
                if let n = CitationEngine.chineseToInt(rawNum) {
                    expanded.append("第\(n)条\(zhi)")
                    continue
                }
            }
            expanded.append(tok)
        }

        var seen = Set<String>()
        return expanded.filter { seen.insert($0).inserted }
    }

    private static func ftsColumns(for scope: CaseSearchScope) -> String {
        switch scope {
        case .all: return ""
        case .holding: return "holding"
        case .causeAndKeywords: return "category_cause keywords"
        case .statute: return "related_index"
        case .titleAndMeta: return "title meta_info"
        }
    }

    private static func scopedText(for doc: CaseDoc, scope: CaseSearchScope, bodyLoader: () -> String) -> String {
        let expandedRel = doc.relatedIndex + " " + CitationEngine.expandedStatuteSearchIndex(for: doc.relatedIndex)
        switch scope {
        case .holding:
            return doc.holding
        case .causeAndKeywords:
            return "\(doc.categoryBadge) \(doc.subCategory) \(doc.cause) \(doc.keywords)"
        case .statute:
            return expandedRel
        case .titleAndMeta:
            return "\(doc.title) \(doc.refNo) \(doc.caseNo) \(doc.court) \(doc.region) \(doc.instance)"
        case .all:
            let head = "\(doc.title) \(doc.categoryBadge) \(doc.subCategory) \(doc.keywords) \(doc.refNo) \(doc.caseNo) \(doc.court) \(doc.holding) \(expandedRel)"
            return head + "\n" + bodyLoader()
        }
    }

    private static func bestCaseSnippet(
        doc: CaseDoc,
        terms: [String],
        scope: CaseSearchScope,
        ftsBodySnippet: String,
        bodyLoader: (() -> String)?
    ) -> (field: String, snippet: String, bonus: Double) {
        func hasAny(_ s: String) -> Bool {
            !s.isEmpty && terms.contains(where: { s.localizedCaseInsensitiveContains($0) })
        }
        func countMatches(_ s: String) -> Double {
            Double(terms.filter { s.localizedCaseInsensitiveContains($0) }.count)
        }

        var bonus = 0.0
        let expandedRel = doc.relatedIndex + " " + CitationEngine.expandedStatuteSearchIndex(for: doc.relatedIndex)
        if hasAny(doc.title) { bonus += 25.0 * countMatches(doc.title) }
        if hasAny(doc.displayCause) { bonus += 22.0 * countMatches(doc.displayCause) }
        if hasAny(doc.keywords) { bonus += 16.0 * countMatches(doc.keywords) }
        if hasAny(doc.holding) { bonus += 14.0 * countMatches(doc.holding) }
        if hasAny(expandedRel) { bonus += 12.0 * countMatches(expandedRel) }
        if hasAny(doc.refNo) || hasAny(doc.caseNo) { bonus += 30.0 }
        if doc.isGuiding { bonus += 2.0 }

        // 1. 裁判要旨命中优先展示要旨片段
        if (scope == .all || scope == .holding), hasAny(doc.holding) {
            return ("裁判要旨", highlightSnippet(doc.holding, terms: terms, maxLen: 96), bonus)
        }
        // 2. 关联法条命中展示关联法条，并附上一句要旨概览
        if (scope == .all || scope == .statute), hasAny(expandedRel) {
            let rel = highlightSnippet(doc.relatedIndex.replacingOccurrences(of: "\n", with: " · "), terms: terms, maxLen: 92)
            return ("关联法条", rel, bonus)
        }
        // 3. 罪名/案由/关键词/标题命中时，直接展示本案【裁判要旨】首句（案例检索最实用的预览）
        if hasAny(doc.displayCause) || hasAny(doc.keywords) || hasAny(doc.title) || hasAny(doc.caseNo) || hasAny(doc.refNo) || hasAny(doc.court) {
            let tag = hasAny(doc.displayCause) || hasAny(doc.keywords) ? "案由·关键词" : "标题·案号"
            if !doc.holding.isEmpty {
                return (tag, highlightSnippet(doc.holding, terms: terms, maxLen: 96), bonus)
            }
        }
        // 4. 正文（裁判理由/基本案情）命中
        if !ftsBodySnippet.isEmpty {
            let cleaned = ftsBodySnippet.replacingOccurrences(of: "\n", with: " ")
            return ("裁判理由 / 案情", cleaned, bonus)
        }
        if let body = bodyLoader?(), hasAny(body) {
            return ("裁判理由 / 案情", highlightSnippet(body, terms: terms, maxLen: 96), bonus)
        }
        if !doc.holding.isEmpty {
            return ("案例要旨", highlightSnippet(doc.holding, terms: terms, maxLen: 96), bonus)
        }
        return ("案例命中", doc.subtitle, bonus)
    }

    static func highlightSnippet(_ text: String, terms: [String], maxLen: Int = 92) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return "" }

        var anchorRange: Range<String.Index>? = nil
        for t in terms {
            if let r = flat.range(of: t, options: .caseInsensitive) {
                anchorRange = r
                break
            }
        }

        let slice: String
        if let r = anchorRange {
            let back = min(28, flat.distance(from: flat.startIndex, to: r.lowerBound))
            let start = flat.index(r.lowerBound, offsetBy: -back)
            let forward = min(maxLen, flat.distance(from: start, to: flat.endIndex))
            let end = flat.index(start, offsetBy: forward)
            var s = String(flat[start..<end])
            if start > flat.startIndex { s = "…" + s }
            if end < flat.endIndex { s += "…" }
            slice = s
        } else {
            slice = flat.count > maxLen ? String(flat.prefix(maxLen)) + "…" : flat
        }

        var marked = slice
        for t in terms.sorted(by: { $0.count > $1.count }) where !t.isEmpty {
            marked = marked.replacingOccurrences(of: "【\(t)】", with: t)
            marked = marked.replacingOccurrences(of: t, with: "【\(t)】")
        }
        return marked
    }

    func citeUsage(docID: String, canonical: String) -> Int {
        let paras = paras(for: docID)
        var n = 0
        for p in paras {
            for c in CitationEngine.scan(p.text) where c.canonical == canonical { n += 1 }
        }
        return n
    }

    // MARK: - 批注

    func addAnnotation(_ a: Annotation) {
        guard let db else { return }
        db.run("""
        INSERT OR REPLACE INTO annotations(id,doc_id,para_idx,loc,len,text,note,kind,color,created_at)
        VALUES(?,?,?,?,?,?,?,?,?,?)
        """, [a.id, a.docID, a.paraIdx, a.loc, a.len, a.text, a.note,
              a.kind.rawValue, a.color, a.createdAt.timeIntervalSince1970])
        loadAnnotations()
    }

    func updateAnnotation(id: String, note: String) {
        db?.run("UPDATE annotations SET note=? WHERE id=?", [note, id])
        loadAnnotations()
    }

    func updateAnnotationColor(id: String, color: String) {
        db?.run("UPDATE annotations SET color=? WHERE id=?", [color, id])
        loadAnnotations()
    }

    func deleteAnnotation(id: String) {
        db?.run("DELETE FROM annotations WHERE id=?", [id])
        loadAnnotations()
    }

    // MARK: - 导出

    func exportMarkdown(docID: String, includeAnnotations: Bool) throws -> URL {
        guard let doc = doc(id: docID) else { throw NSError(domain: "CaseReader", code: 3) }
        var md = "# \(doc.title)\n\n"
        md += "- **案件分类**：\(doc.categoryBadge)\(doc.displayCause.isEmpty ? "" : " · \(doc.displayCause)")\(doc.isGuiding ? "（指导性案例）" : "")\n"
        if !doc.refNo.isEmpty { md += "- **入库编号**：\(doc.refNo)\n" }
        if !doc.caseNo.isEmpty { md += "- **审理案号**：\(doc.caseNo)\n" }
        if !doc.court.isEmpty { md += "- **审理法院**：\(doc.court)\n" }
        if !doc.judgeDate.isEmpty { md += "- **裁判日期**：\(doc.judgeDate)\n" }
        if !doc.keywords.isEmpty { md += "- **关键词**：\(doc.keywords)\n" }
        md += "\n---\n\n"

        let paras = paras(for: docID)
        let notes = includeAnnotations ? annotations(for: docID) : []
        let notesByPara = Dictionary(grouping: notes, by: \.paraIdx)

        for p in paras {
            switch p.kind {
            case .h1: md += "## \(p.text)\n\n"
            case .h2: md += "## \(p.text)\n\n"
            case .h3: md += "### \(p.text)\n\n"
            case .h4: md += "#### \(p.text)\n\n"
            case .body, .meta, .signature: md += "\(p.text)\n\n"
            }
            for a in notesByPara[p.idx] ?? [] {
                md += "> **批注（第\(p.number)段）**：\(a.note.isEmpty ? a.text : a.note)\n\n"
            }
        }
        let safeName = doc.title.replacingOccurrences(of: "/", with: "·")
        let out = appSupport.appendingPathComponent("\(safeName).md")
        try md.write(to: out, atomically: true, encoding: .utf8)
        return out
    }
}
