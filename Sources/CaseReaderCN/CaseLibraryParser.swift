import Foundation

// MARK: - 人民法院案例库结构化解析（兼容 law2.db HTML 字段与导出 TXT）

enum CaseLibraryParser {

    private static let fieldNames = [
        "标题", "入库编号", "一级分类", "二级分类", "庭审", "所属地区",
        "法院名称", "案件证号", "基本案情", "裁决要旨", "裁判结果",
        "裁判理由", "关键词", "关联索引", "裁判要旨", "案例类型", "入库日期", "省份", "终审日期"
    ]

    struct ParsedCase {
        var title = ""
        var refNo = ""
        var category = ""
        var subCategory = ""
        var instance = ""
        var region = ""
        var court = ""
        var caseNo = ""
        var judgeDate = ""
        var entryDate = ""
        var isGuiding = false
        var basicFacts = ""
        var holding = ""
        var result = ""
        var reasoning = ""
        var keywords = ""
        var relatedIndex = ""
        /// 按阅读顺序排好的段落（含小标题）：裁判要旨 → 基本案情 → 裁判结果 → 裁判理由 → 关联索引
        var paragraphs: [(kind: ParaKind, text: String)] = []
        /// 全文纯文本（供案例级 FTS 索引）
        var fullBodyText: String = ""
        /// 关联索引里抽出的法条与案号
        var lawRefs: [String] = []
        var caseRefs: [String] = []
    }

    /// 是否像一份案例库导出文件
    static func looksLikeCaseLibrary(_ text: String) -> Bool {
        let head = String(text.prefix(600))
        return head.hasPrefix("标题：") || head.hasPrefix("标题:")
            || (head.contains("入库编号：") && (text.contains("关联索引：") || text.contains("裁决要旨：") || text.contains("裁判要旨：")))
    }

    /// 从 law2.db 的原始行构造结构化案例（保留完整 HTML 分段信息）
    static func parseFromDB(
        refNo: String,
        category: String,
        subCategory: String,
        title: String,
        court: String,
        judgeDateRaw: String,
        caseNo: String,
        instance: String,
        entryDateRaw: String,
        region: String,
        guidingRaw: String,
        keywordsRaw: String,
        holdingHTML: String,
        factsHTML: String,
        resultHTML: String,
        reasoningHTML: String,
        relatedHTML: String
    ) -> ParsedCase {
        var p = ParsedCase()
        p.refNo = cleanInline(refNo)
        p.title = cleanInline(title)
        p.court = cleanInline(court)
        p.caseNo = normalizeCaseNo(cleanInline(caseNo))
        p.instance = cleanInline(instance)
        p.region = cleanInline(region)
        p.judgeDate = cleanDate(judgeDateRaw)
        p.entryDate = cleanDate(entryDateRaw)
        let g = guidingRaw.replacingOccurrences(of: "'", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        p.isGuiding = (g == "1") || p.title.contains("指导性案例")
        p.keywords = cleanInline(keywordsRaw)
        p.subCategory = cleanInline(subCategory)

        let resolvedCat = CaseCategory.resolve(
            rawCategory: category,
            caseNo: p.caseNo,
            title: p.title,
            subCategory: p.subCategory,
            keywords: p.keywords
        )
        p.category = resolvedCat == .other ? cleanInline(category) : resolvedCat.rawValue

        let holdingLines = htmlToParagraphs(holdingHTML)
        let factsLines = htmlToParagraphs(factsHTML)
        let resultLines = htmlToParagraphs(resultHTML)
        let reasoningLines = htmlToParagraphs(reasoningHTML)
        let relatedLines = htmlToRelatedLines(relatedHTML)

        p.holding = holdingLines.joined(separator: "\n")
        p.basicFacts = factsLines.joined(separator: "\n")
        p.result = resultLines.joined(separator: "\n")
        p.reasoning = reasoningLines.joined(separator: "\n")
        p.relatedIndex = relatedLines.joined(separator: "\n")

        assembleSections(&p,
                         holdingLines: holdingLines,
                         factsLines: factsLines,
                         resultLines: resultLines,
                         reasoningLines: reasoningLines,
                         relatedLines: relatedLines)
        return p
    }

    /// 从导出 TXT 解析结构化案例（智能恢复丢失的分段）
    static func parse(_ text: String) -> ParsedCase {
        var p = ParsedCase()
        var currentField: String?
        var buffers: [String: [String]] = [:]

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let (name, value) = splitField(line) {
                currentField = name
                buffers[name, default: []].append(value)
            } else if !line.isEmpty, let f = currentField {
                buffers[f, default: []].append(line)
            }
        }

        func joined(_ name: String) -> String {
            (buffers[name] ?? []).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        p.title = cleanInline(joined("标题"))
        p.refNo = cleanInline(joined("入库编号"))
        p.subCategory = cleanInline(joined("二级分类"))
        p.instance = cleanInline(joined("庭审"))
        p.region = cleanInline(joined("所属地区").isEmpty ? joined("省份") : joined("所属地区"))
        p.court = cleanInline(joined("法院名称"))
        p.caseNo = normalizeCaseNo(cleanInline(joined("案件证号")))
        p.judgeDate = cleanDate(joined("终审日期"))
        p.entryDate = cleanDate(joined("入库日期"))
        p.keywords = cleanInline(joined("关键词"))
        p.isGuiding = p.title.contains("指导性案例") || joined("案例类型").contains("指导")

        let rawCat = joined("一级分类")
        let resolvedCat = CaseCategory.resolve(
            rawCategory: rawCat,
            caseNo: p.caseNo,
            title: p.title,
            subCategory: p.subCategory,
            keywords: p.keywords
        )
        p.category = resolvedCat == .other ? cleanInline(rawCat) : resolvedCat.rawValue

        let rawHolding = joined("裁决要旨").isEmpty ? joined("裁判要旨") : joined("裁决要旨")
        let holdingLines = splitTxtSection(rawHolding, isHolding: true)
        let factsLines = splitTxtSection(joined("基本案情"), isHolding: false)
        let resultLines = splitTxtSection(joined("裁判结果"), isHolding: false)
        let reasoningLines = splitTxtSection(joined("裁判理由"), isHolding: false)
        let relatedLines = htmlToRelatedLines(joined("关联索引"))

        p.holding = holdingLines.joined(separator: "\n")
        p.basicFacts = factsLines.joined(separator: "\n")
        p.result = resultLines.joined(separator: "\n")
        p.reasoning = reasoningLines.joined(separator: "\n")
        p.relatedIndex = relatedLines.joined(separator: "\n")

        // 若 TXT 没有独立终审日期字段，尝试从关联索引最后一条审级括号内提取日期
        if p.judgeDate.isEmpty {
            p.judgeDate = extractLatestDate(from: p.relatedIndex)
        }

        assembleSections(&p,
                         holdingLines: holdingLines,
                         factsLines: factsLines,
                         resultLines: resultLines,
                         reasoningLines: reasoningLines,
                         relatedLines: relatedLines)
        return p
    }

    // MARK: - 组装阅读顺序（符合最高法案例库官方标准：裁判要旨置顶）

    private static func assembleSections(
        _ p: inout ParsedCase,
        holdingLines: [String],
        factsLines: [String],
        resultLines: [String],
        reasoningLines: [String],
        relatedLines: [String]
    ) {
        func appendSection(_ heading: String, _ lines: [String]) {
            let valid = lines.filter { isValidContent($0) }
            guard !valid.isEmpty else { return }
            p.paragraphs.append((.h2, heading))
            for line in valid {
                p.paragraphs.append((.body, line))
            }
        }

        appendSection("裁判要旨", holdingLines)
        appendSection("基本案情", factsLines)
        appendSection("裁判结果", resultLines)
        appendSection("裁判理由", reasoningLines)
        appendSection("关联索引", relatedLines)

        p.fullBodyText = [p.basicFacts, p.result, p.reasoning].filter { !$0.isEmpty }.joined(separator: "\n")
        p.lawRefs = extractLawRefs(p.relatedIndex + "\n" + p.reasoning)
        p.caseRefs = extractCaseRefs(p.relatedIndex)
    }

    private static func isValidContent(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t != "--" && t != "—" && t != "-" && t != "无" && t != "略"
    }

    // MARK: - HTML 与 TXT 清洗分段

    static func htmlToParagraphs(_ html: String) -> [String] {
        guard !html.isEmpty else { return [] }
        var s = html
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        s = replaceRegex(s, #"(?i)<br\s*/?>"#, with: "\n")
        s = replaceRegex(s, #"(?i)</p\s*>"#, with: "\n")
        s = replaceRegex(s, #"(?i)<p[^>]*>"#, with: "\n")
        s = replaceRegex(s, #"<[^>]{1,120}>"#, with: "")
        s = decodeHTMLEntities(s)
        s = s.replacingOccurrences(of: "######", with: "\n")
        // 某些段落内用两个全角空格另起自然段
        s = replaceRegex(s, #"([。！？；”])\s*\u{3000}{2,}"#, with: "$1\n")

        var out: [String] = []
        for raw in s.components(separatedBy: "\n") {
            let cleaned = raw
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}\u{00A0}"))
            if isValidContent(cleaned) {
                out.append(cleaned)
            }
        }
        return out
    }

    static func htmlToRelatedLines(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        var s = raw
        // 在 ###### 处明确切开法条与审级案号
        s = s.replacingOccurrences(of: "######", with: "\n")
        s = replaceRegex(s, #"(?i)<br\s*/?>"#, with: "\n")
        s = replaceRegex(s, #"(?i)</p\s*>"#, with: "\n")
        s = replaceRegex(s, #"(?i)<p[^>]*>"#, with: "\n")
        s = replaceRegex(s, #"<[^>]{1,120}>"#, with: "")
        s = decodeHTMLEntities(s)
        // TXT 导出里常见 “一审：……  二审：……” 挤在同一行
        s = replaceRegex(s, #"\s+(一审|二审|再审|重审|复核|执行|原审)[：:]"#, with: "\n$1：")

        var out: [String] = []
        for line in s.components(separatedBy: "\n") {
            let t = line
                .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}\u{00A0}"))
            if isValidContent(t) {
                out.append(t)
            }
        }
        return out
    }

    /// 针对导出 TXT（<br/> 被压成空格）恢复自然分段
    static func splitTxtSection(_ raw: String, isHolding: Bool) -> [String] {
        guard isValidContent(raw) else { return [] }
        var s = decodeHTMLEntities(raw)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "######", with: "\n")

        if isHolding {
            // 要旨里的 “1.…… 2.……” 拆行
            s = replaceRegex(s, #"([。；])\s*([0-9]{1,2}[.、．])"#, with: "$1\n$2")
        } else {
            // 恢复 TXT 中被空格吞掉的诉讼参与人及法院查明/认为换段
            s = replaceRegex(s, #"([。！？；”])\s+(?=(原告|被告|上诉人|被上诉人|申请人|被申请人|第三人|公诉机关|辩护人|法院经审理查明|一审法院|二审法院|再审法院|法院生效裁判认为|本院认为|经审理查明|裁判结果|综上[，,]|综上所述|首先[，,]|其次[，,]|再次[，,]|最后[，,]))"#, with: "$1\n")
            // 处理句号后紧跟空格与新句段首
            s = replaceRegex(s, #"([。！？])\s{1,4}(?=[^\s0-9a-zA-Z）)”》])"#, with: "$1\n")
        }

        var out: [String] = []
        for line in s.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}\u{00A0}"))
            if isValidContent(t) {
                out.append(t)
            }
        }
        return out
    }

    static func decodeHTMLEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "&ldquo;", with: "“")
            .replacingOccurrences(of: "&rdquo;", with: "”")
            .replacingOccurrences(of: "&lsquo;", with: "‘")
            .replacingOccurrences(of: "&rsquo;", with: "’")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func cleanInline(_ s: String) -> String {
        decodeHTMLEntities(s)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\u{3000}\u{00A0}"))
    }

    private static func normalizeCaseNo(_ s: String) -> String {
        guard !s.isEmpty, s != "--", s != "-" else { return "" }
        return s.replacingOccurrences(of: "(", with: "（").replacingOccurrences(of: ")", with: "）")
    }

    private static func cleanDate(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != "None", t != "NULL", t != "--" else { return "" }
        if t.count >= 10, t.prefix(10).range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
            let d = String(t.prefix(10))
            return d == "1900-01-01" ? "" : d
        }
        return t
    }

    private static func extractLatestDate(from related: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日"#) else { return "" }
        let ns = related as NSString
        let matches = re.matches(in: related, range: NSRange(location: 0, length: ns.length))
        guard let last = matches.last else { return "" }
        let y = ns.substring(with: last.range(at: 1))
        let m = Int(ns.substring(with: last.range(at: 2))) ?? 1
        let d = Int(ns.substring(with: last.range(at: 3))) ?? 1
        return String(format: "%@-%02d-%02d", y, m, d)
    }

    private static func splitField(_ line: String) -> (String, String)? {
        for sep in ["：", ":"] {
            if let r = line.range(of: sep) {
                let name = String(line[line.startIndex..<r.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                guard fieldNames.contains(name) else { return nil }
                return (name, String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    private static func replaceRegex(_ s: String, _ pattern: String, with template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    // MARK: - 引用与历审抽取

    static func extractLawRefs(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var out: [String] = []
        var seen = Set<String>()
        for c in CitationEngine.scan(text) where c.kind == .statute {
            let full = c.canonicalArticleOnly
            if !seen.contains(full) {
                seen.insert(full)
                out.append(full)
            }
        }
        return out
    }

    static func extractCaseRefs(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var out: [String] = []
        var seen = Set<String>()
        let re = try? NSRegularExpression(pattern: "[（(]\\d{4}[）)][^号，,。；;）)\\s]{2,30}号")
        let ns = text as NSString
        re?.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            let s = ns.substring(with: m.range)
            let norm = s.replacingOccurrences(of: "(", with: "（").replacingOccurrences(of: ")", with: "）")
            if !seen.contains(norm) { seen.insert(norm); out.append(norm) }
        }
        return out
    }

    static func extractHistoryLines(_ relatedIndex: String) -> [String] {
        guard !relatedIndex.isEmpty else { return [] }
        return htmlToRelatedLines(relatedIndex).filter { line in
            line.range(of: #"^(一审|二审|再审|重审|复核|执行|原审|提审)[：:]"#, options: .regularExpression) != nil
                || ( !line.hasPrefix("《") && line.contains("人民法院") && line.contains("号") )
        }
    }
}
