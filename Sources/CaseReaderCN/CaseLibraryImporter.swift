import Foundation
import SQLite3

// MARK: - 人民法院案例库智能导入引擎
//
// 支持两类数据源自动融合与按「入库编号 (ref_no)」严格去重：
//   1. 案例库目录下的官方 SQLite 库 `law2.db`（保留原始 HTML 分段、终审日期、入库时间、指导性案例标记）
//   2. `<分类>/*.txt` 文本与 `<分类>_pdf/*.pdf` 配套样张
// 导入或升级时自动保留并重锚定用户已有的高亮与批注。

@MainActor
final class CaseLibraryImporter {

    struct Stats {
        var total = 0
        var imported = 0
        var deduplicated = 0
        var skipped = 0
        var failed = 0
        var withPdf = 0
        var lawRefs = 0
        var caseRefs = 0
    }

    private struct SavedAnnotation {
        let annotation: Annotation
        let refNo: String
        let docTitle: String
    }

    private let library: Library

    init(library: Library = .shared) {
        self.library = library
    }

    /// 判断某个目录是否属于人民法院案例库目录结构
    nonisolated static func isCaseLibraryDirectory(_ root: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: root.appendingPathComponent("law2.db").path) { return true }
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return false
        }
        for c in children {
            let name = c.lastPathComponent
            if name.hasSuffix("_pdf") { return true }
            if fm.fileExists(atPath: c.appendingPathComponent("law2.db").path) { return true }
            if ["刑事", "民事", "行政", "执行", "国家赔偿", "调解"].contains(name) { return true }
        }
        return false
    }

    /// 扫描根目录下所有 `law2.db` 与 `.txt` 案例，按 `ref_no` 唯一去重入库，并关联 `_pdf` 样张
    @discardableResult
    func importTree(root: URL, cleanDuplicates: Bool = true, progress: ((Int, Int) -> Void)? = nil) -> Stats {
        var stats = Stats()
        let fm = FileManager.default
        guard let db = library.dbHandle else { return stats }

        // 0) 备份现有案例批注（按 ref_no / title 映射），以便去重升级后无损重锚定
        let savedAnnotations = backupCaseAnnotations(db: db)

        // 若开启去重清理，先移除旧库中按文件路径散落重复的案例库条目（保留用户单独导入的外部文书）
        if cleanDuplicates {
            db.transaction {
                db.exec("""
                DELETE FROM paras WHERE doc_id IN (SELECT id FROM docs WHERE COALESCE(ref_no,'') != '');
                DELETE FROM para_fts WHERE doc_id IN (SELECT id FROM docs WHERE COALESCE(ref_no,'') != '');
                DELETE FROM case_fts WHERE doc_id IN (SELECT id FROM docs WHERE COALESCE(ref_no,'') != '');
                DELETE FROM docs WHERE COALESCE(ref_no,'') != '';
                """)
            }
        }

        // 1) 扫描全部 _pdf 样张与 .txt 路径索引（搜索 root 及其父级同批目录）
        var pdfIndex: [String: String] = [:]
        var txtIndex: [String: String] = [:]
        var lawDBFiles: [URL] = []
        var looseTxtFiles: [URL] = []

        let searchRoots = collectSearchRoots(for: root)
        for sRoot in searchRoots {
            guard let en = fm.enumerator(at: sRoot, includingPropertiesForKeys: [.isRegularFileKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in en {
                let name = u.lastPathComponent
                let ext = u.pathExtension.lowercased()
                if name == "law2.db" {
                    if u.path.hasPrefix(root.path) { lawDBFiles.append(u) }
                } else if ext == "pdf", u.deletingLastPathComponent().lastPathComponent.hasSuffix("_pdf") {
                    let key = Self.normalizeTitleKey(u.deletingPathExtension().lastPathComponent)
                    pdfIndex[key] = u.path
                } else if ext == "txt" {
                    let key = Self.normalizeTitleKey(u.deletingPathExtension().lastPathComponent)
                    txtIndex[key] = u.path
                    if u.path.hasPrefix(root.path) { looseTxtFiles.append(u) }
                }
            }
        }

        // 按路径逆序排列 law2.db，使最新批次（如 20261019/law2.db）优先入库
        lawDBFiles.sort { $0.path > $1.path }

        var seenRefNos = Set<String>()
        var casesToWrite: [(parsed: CaseLibraryParser.ParsedCase, filePath: String, pdfPath: String)] = []

        // 2) 优先从 law2.db 读取完整结构化记录（保留分段、日期、指导性案例标识）
        for dbURL in lawDBFiles {
            let extracted = readCasesFromLawDB(url: dbURL)
            for item in extracted {
                let key = item.refNo.isEmpty ? "title:\(item.title)" : item.refNo
                if seenRefNos.contains(key) {
                    stats.deduplicated += 1
                    continue
                }
                seenRefNos.insert(key)
                let titleKey = Self.normalizeTitleKey(item.title)
                let pdfPath = pdfIndex[titleKey] ?? ""
                let filePath = txtIndex[titleKey] ?? dbURL.path
                casesToWrite.append((item, filePath, pdfPath))
            }
        }

        // 3) 补充任何不在 law2.db 中的独立 .txt 案例
        for txtURL in looseTxtFiles {
            guard let text = try? String(contentsOf: txtURL, encoding: .utf8),
                  CaseLibraryParser.looksLikeCaseLibrary(text) else { continue }
            let parsed = CaseLibraryParser.parse(text)
            guard !parsed.title.isEmpty else { continue }
            let key = parsed.refNo.isEmpty ? "title:\(parsed.title)" : parsed.refNo
            if seenRefNos.contains(key) {
                stats.deduplicated += 1
                continue
            }
            seenRefNos.insert(key)
            let titleKey = Self.normalizeTitleKey(parsed.title)
            let pdfPath = siblingPDF(for: txtURL)?.path ?? pdfIndex[titleKey] ?? ""
            casesToWrite.append((parsed, txtURL.path, pdfPath))
        }

        stats.total = casesToWrite.count
        guard !casesToWrite.isEmpty else {
            library.reload()
            return stats
        }

        // 4) 分批事务入库（同时构建 case_fts 案例级索引与 para_fts 段落索引）
        let batchSize = 250
        var i = 0
        while i < casesToWrite.count {
            let slice = Array(casesToWrite[i..<min(i + batchSize, casesToWrite.count)])
            writeBatch(slice, db: db, stats: &stats)
            i += batchSize
            progress?(min(i, casesToWrite.count), casesToWrite.count)
        }

        // 5) 恢复并重锚定批注
        restoreAnnotations(savedAnnotations, db: db)

        library.clearCache()
        library.reload()
        return stats
    }

    // MARK: - 读取 law2.db

    private func readCasesFromLawDB(url: URL) -> [CaseLibraryParser.ParsedCase] {
        guard let extDB = try? DB(path: url.path, readOnly: true) else { return [] }
        var out: [CaseLibraryParser.ParsedCase] = []
        let st = extDB.prepare("""
        SELECT COALESCE(l.cpws_al_no,''),
               COALESCE(l.cpws_al_case_sort_name,''),
               COALESCE(l.cpws_al_sort_name,''),
               COALESCE(l.cpws_al_title,''),
               COALESCE(l.cpws_al_slfy_name,''),
               COALESCE(l.cpws_al_zs_date,''),
               COALESCE(l.cpws_al_ajzh,''),
               COALESCE(l.cpws_al_slcx_name,''),
               COALESCE(l.cpws_al_rk_time,''),
               COALESCE(l.cpws_al_sf,''),
               COALESCE(l.cpws_al_new_zdxal,''),
               COALESCE(d.cpws_al_keyword,''),
               COALESCE(d.cpws_al_cpyz, l.cpws_al_cpyz, ''),
               COALESCE(d.cpws_al_jbaq,''),
               COALESCE(d.cpws_al_cpjg,''),
               COALESCE(d.cpws_al_cply,''),
               COALESCE(d.cpws_al_glsy,'')
        FROM law l
        LEFT JOIN lawdetail d ON l.source_id = d.source_id
        """)
        guard let st else { return [] }
        while st.step() {
            let parsed = CaseLibraryParser.parseFromDB(
                refNo: st.text(0),
                category: st.text(1),
                subCategory: st.text(2),
                title: st.text(3),
                court: st.text(4),
                judgeDateRaw: st.text(5),
                caseNo: st.text(6),
                instance: st.text(7),
                entryDateRaw: st.text(8),
                region: st.text(9),
                guidingRaw: st.text(10),
                keywordsRaw: st.text(11),
                holdingHTML: st.text(12),
                factsHTML: st.text(13),
                resultHTML: st.text(14),
                reasoningHTML: st.text(15),
                relatedHTML: st.text(16)
            )
            if !parsed.title.isEmpty {
                out.append(parsed)
            }
        }
        return out
    }

    // MARK: - 写入数据库

    private func writeBatch(
        _ items: [(parsed: CaseLibraryParser.ParsedCase, filePath: String, pdfPath: String)],
        db: DB,
        stats: inout Stats
    ) {
        let now = Date().timeIntervalSince1970
        db.transaction {
            for (parsed, filePath, pdfPath) in items {
                let idSeed = parsed.refNo.isEmpty ? "title:\(parsed.title)" : "ref:\(parsed.refNo)"
                let docID = Self.stableID(for: idSeed)
                if !pdfPath.isEmpty { stats.withPdf += 1 }

                let charCount = parsed.paragraphs.reduce(0) { $0 + ($1.kind == .body ? $1.text.count : 0) }
                let fp = "\(idSeed)#\(charCount)"
                let kind = DocKind.detect(from: parsed.title, isCaseLibrary: true, isGuiding: parsed.isGuiding)
                let fileName = URL(fileURLWithPath: filePath).lastPathComponent

                db.run("""
                INSERT OR REPLACE INTO docs(
                    id,title,file_path,file_name,kind,court,case_no,cause,
                    judge_date,imported_at,char_count,page_count,fingerprint,open_count,
                    ref_no,category,sub_category,region,instance,holding,keywords,related_index,pdf_path,
                    is_guiding,entry_date
                ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?,?,?,?,?,?,?,?,?,?)
                """, [
                    docID, parsed.title, filePath, fileName,
                    kind.rawValue, parsed.court, parsed.caseNo, parsed.subCategory,
                    parsed.judgeDate, now, charCount, 0, fp,
                    parsed.refNo, parsed.category, parsed.subCategory, parsed.region,
                    parsed.instance, parsed.holding, parsed.keywords, parsed.relatedIndex, pdfPath,
                    parsed.isGuiding ? 1 : 0, parsed.entryDate
                ])

                db.run("DELETE FROM paras WHERE doc_id=?", [docID])
                db.run("DELETE FROM para_fts WHERE doc_id=?", [docID])
                db.run("DELETE FROM case_fts WHERE doc_id=?", [docID])

                var bodyNum = 0
                for (idx, p) in parsed.paragraphs.enumerated() {
                    if p.kind == .body { bodyNum += 1 }
                    let num = p.kind == .body ? bodyNum : 0
                    db.run("INSERT INTO paras(doc_id,idx,kind,text,number) VALUES(?,?,?,?,?)",
                           [docID, idx, p.kind.rawValue, p.text, num])
                    db.run("INSERT INTO para_fts(text,doc_id,idx,number) VALUES(?,?,?,?)",
                           [p.text, docID, idx, num])
                }

                let catCause = "\(parsed.category) \(parsed.subCategory) \(parsed.isGuiding ? "指导性案例" : "参考案例")"
                let metaInfo = "\(parsed.refNo) \(parsed.caseNo) \(parsed.court) \(parsed.region) \(parsed.instance)"
                let expandedLaws = CitationEngine.expandedStatuteSearchIndex(for: parsed.relatedIndex + "\n" + parsed.reasoning)
                let indexedRelated = expandedLaws.isEmpty ? parsed.relatedIndex : (parsed.relatedIndex + "\n" + expandedLaws)
                db.run("""
                INSERT INTO case_fts(title,category_cause,keywords,meta_info,holding,related_index,body_text,doc_id)
                VALUES(?,?,?,?,?,?,?,?)
                """, [
                    parsed.title, catCause, parsed.keywords, metaInfo,
                    parsed.holding, indexedRelated, parsed.fullBodyText, docID
                ])

                stats.lawRefs += parsed.lawRefs.count
                stats.caseRefs += parsed.caseRefs.count
                stats.imported += 1
            }
        }
    }

    // MARK: - 批注无损重锚定

    private func backupCaseAnnotations(db: DB) -> [SavedAnnotation] {
        var out: [SavedAnnotation] = []
        let st = db.prepare("""
        SELECT a.id, a.doc_id, a.para_idx, a.loc, a.len, a.text, a.note, a.kind, a.color, a.created_at,
               COALESCE(d.ref_no,''), COALESCE(d.title,'')
        FROM annotations a
        LEFT JOIN docs d ON a.doc_id = d.id
        """)
        guard let st else { return [] }
        while st.step() {
            let ann = Annotation(
                id: st.text(0),
                docID: st.text(1),
                paraIdx: st.int(2),
                loc: st.int(3),
                len: st.int(4),
                text: st.text(5),
                note: st.text(6),
                kind: AnnotationKind(rawValue: st.text(7)) ?? .highlight,
                color: st.text(8),
                createdAt: Date(timeIntervalSince1970: st.double(9))
            )
            let refNo = st.text(10)
            let title = st.text(11)
            if !refNo.isEmpty || !title.isEmpty {
                out.append(SavedAnnotation(annotation: ann, refNo: refNo, docTitle: title))
            }
        }
        return out
    }

    private func restoreAnnotations(_ saved: [SavedAnnotation], db: DB) {
        guard !saved.isEmpty else { return }
        for item in saved {
            // 找新的 doc_id
            var newDocID: String?
            if !item.refNo.isEmpty, let st = db.prepare("SELECT id FROM docs WHERE ref_no=? LIMIT 1") {
                st.bind([item.refNo])
                if st.step() { newDocID = st.text(0) }
            }
            if newDocID == nil, !item.docTitle.isEmpty, let st = db.prepare("SELECT id FROM docs WHERE title=? LIMIT 1") {
                st.bind([item.docTitle])
                if st.step() { newDocID = st.text(0) }
            }
            guard let targetDocID = newDocID else { continue }

            // 在新段落里定位原文，计算精确 UTF-16 偏移
            let needle = item.annotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var matchedParaIdx = item.annotation.paraIdx
            var matchedLoc = item.annotation.loc
            var matchedLen = item.annotation.len

            if !needle.isEmpty, let st = db.prepare("SELECT idx, text FROM paras WHERE doc_id=? ORDER BY idx") {
                st.bind([targetDocID])
                let shortProbe = String(needle.suffix(min(needle.count, 24)))
                while st.step() {
                    let pIdx = st.int(0)
                    let pText = st.text(1)
                    let ns = pText as NSString
                    let exact = ns.range(of: needle)
                    if exact.location != NSNotFound {
                        matchedParaIdx = pIdx
                        matchedLoc = exact.location
                        matchedLen = exact.length
                        break
                    }
                    let probe = ns.range(of: shortProbe)
                    if probe.location != NSNotFound {
                        matchedParaIdx = pIdx
                        matchedLoc = max(0, probe.location - max(0, (needle as NSString).length - probe.length))
                        matchedLen = min((needle as NSString).length, ns.length - matchedLoc)
                        break
                    }
                }
            }

            db.run("""
            INSERT OR REPLACE INTO annotations(id,doc_id,para_idx,loc,len,text,note,kind,color,created_at)
            VALUES(?,?,?,?,?,?,?,?,?,?)
            """, [
                item.annotation.id, targetDocID, matchedParaIdx, matchedLoc, matchedLen,
                item.annotation.text, item.annotation.note, item.annotation.kind.rawValue,
                item.annotation.color, item.annotation.createdAt.timeIntervalSince1970
            ])
        }
    }

    // MARK: - 辅助

    private func collectSearchRoots(for root: URL) -> [URL] {
        var roots: [URL] = [root]
        let parent = root.deletingLastPathComponent()
        if parent.lastPathComponent.contains("案例库") {
            if let siblings = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for s in siblings where s.path != root.path {
                    roots.append(s)
                }
            }
        }
        return roots
    }

    nonisolated static func normalizeTitleKey(_ s: String) -> String {
        s.replacingOccurrences(of: ":", with: "：")
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func stableID(for seed: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in seed.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return String(format: "%016llx", h)
    }

    private func siblingPDF(for txt: URL) -> URL? {
        let fm = FileManager.default
        let dir = txt.deletingLastPathComponent()
        let parent = dir.deletingLastPathComponent()
        let name = dir.lastPathComponent
        let pdfDir = parent.appendingPathComponent(name + "_pdf")
        let candidate = pdfDir.appendingPathComponent(txt.deletingPathExtension().lastPathComponent + ".pdf")
        return fm.fileExists(atPath: candidate.path) ? candidate : nil
    }
}
