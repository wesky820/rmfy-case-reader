import Foundation

// MARK: - 中文法律引注引擎（完整支持多条文并列继承、修正年份/文号括号、条之X、中阿数字互转）

enum CiteKind: String {
    case statute     // 《民法典》第7条、第465条（每个并列条文独立可点并继承母法名称）
    case lawRef      // 《中华人民共和国劳动合同法》
    case caseRef     // （2025）沪01民终5959号 / （2019）辽0504刑初127号之二
    case docNo       // 法释〔2020〕17号 / 法发〔2021〕2号
    case guiding     // 指导性案例第 24 号

    var label: String {
        switch self {
        case .statute: return "法条"
        case .lawRef: return "法律"
        case .caseRef: return "案例"
        case .docNo: return "司法解释"
        case .guiding: return "指导性案例"
        }
    }
}

struct Citation {
    let range: NSRange          // 在段落中的 UTF-16 区间
    let kind: CiteKind
    let display: String         // 原文片段（如 "《民法典》第7条" 或并列后续项 "第465条"）
    let lawFullName: String?    // 规范全称（并列后续项同样继承母法全称！）
    let article: Int?           // 主条号阿拉伯数字
    let articleRaw: String?     // 主条号（含“之二”时如 "291条之二" 或 "465"）
    let subClause: String?      // 款项后缀（如 "第1款"）
    let caseNo: String?
    let extra: String?

    var attributes: [(String, String)] {
        var a: [(String, String)] = [
            ("data-cite", kind.rawValue),
            ("data-display", display),
        ]
        if let lawFullName { a.append(("data-law", lawFullName)) }
        if let article { a.append(("data-article", String(article))) }
        if let articleRaw { a.append(("data-article-raw", articleRaw)) }
        if let subClause, !subClause.isEmpty { a.append(("data-extra", subClause)) }
        else if let extra { a.append(("data-extra", extra)) }
        if let caseNo { a.append(("data-case", caseNo)) }
        return a
    }

    /// 规范完整条文引注（如 "《中华人民共和国民法典》第465条"）
    var canonical: String {
        switch kind {
        case .statute:
            let law = lawFullName ?? display
            let artPart = formattedArticlePart
            return "《\(law)》\(artPart)" + (subClause ?? "")
        case .lawRef:
            return "《\(lawFullName ?? display)》"
        case .caseRef:
            return caseNo ?? display
        case .docNo:
            return extra ?? display
        case .guiding:
            return extra ?? display
        }
    }

    /// 不含款项的条级规范引用（供案例库关联法条列表聚合与检索）
    var canonicalArticleOnly: String {
        let law = lawFullName ?? display
        return "《\(law)》\(formattedArticlePart)"
    }

    var formattedArticlePart: String {
        guard let raw = articleRaw, !raw.isEmpty else {
            if let article { return "第\(article)条" }
            return ""
        }
        if raw.hasPrefix("第") { return raw }
        if raw.contains("条") { return "第\(raw)" }
        return "第\(raw)条"
    }
}

enum CitationEngine {

    // MARK: 简称 ↔ 全称双向映射
    static let lawAliases: [String: String] = [
        "民法典": "中华人民共和国民法典",
        "民法通则": "中华人民共和国民法通则",
        "刑法": "中华人民共和国刑法",
        "刑事诉讼法": "中华人民共和国刑事诉讼法",
        "刑诉法": "中华人民共和国刑事诉讼法",
        "民事诉讼法": "中华人民共和国民事诉讼法",
        "民诉法": "中华人民共和国民事诉讼法",
        "行政诉讼法": "中华人民共和国行政诉讼法",
        "行诉法": "中华人民共和国行政诉讼法",
        "行政处罚法": "中华人民共和国行政处罚法",
        "行政许可法": "中华人民共和国行政许可法",
        "行政强制法": "中华人民共和国行政强制法",
        "行政复议法": "中华人民共和国行政复议法",
        "劳动法": "中华人民共和国劳动法",
        "劳动合同法": "中华人民共和国劳动合同法",
        "劳动争议调解仲裁法": "中华人民共和国劳动争议调解仲裁法",
        "公司法": "中华人民共和国公司法",
        "合伙企业法": "中华人民共和国合伙企业法",
        "企业破产法": "中华人民共和国企业破产法",
        "破产法": "中华人民共和国企业破产法",
        "合同法": "中华人民共和国合同法",
        "物权法": "中华人民共和国物权法",
        "担保法": "中华人民共和国担保法",
        "担保制度解释": "最高人民法院关于适用《中华人民共和国民法典》有关担保制度的解释",
        "侵权责任法": "中华人民共和国侵权责任法",
        "婚姻法": "中华人民共和国婚姻法",
        "继承法": "中华人民共和国继承法",
        "保险法": "中华人民共和国保险法",
        "票据法": "中华人民共和国票据法",
        "海商法": "中华人民共和国海商法",
        "证券法": "中华人民共和国证券法",
        "信托法": "中华人民共和国信托法",
        "消费者权益保护法": "中华人民共和国消费者权益保护法",
        "产品质量法": "中华人民共和国产品质量法",
        "食品安全法": "中华人民共和国食品安全法",
        "著作权法": "中华人民共和国著作权法",
        "商标法": "中华人民共和国商标法",
        "专利法": "中华人民共和国专利法",
        "反不正当竞争法": "中华人民共和国反不正当竞争法",
        "反垄断法": "中华人民共和国反垄断法",
        "土地管理法": "中华人民共和国土地管理法",
        "城市房地产管理法": "中华人民共和国城市房地产管理法",
        "农村土地承包法": "中华人民共和国农村土地承包法",
        "建筑法": "中华人民共和国建筑法",
        "招标投标法": "中华人民共和国招标投标法",
        "个人信息保护法": "中华人民共和国个人信息保护法",
        "数据安全法": "中华人民共和国数据安全法",
        "网络安全法": "中华人民共和国网络安全法",
        "国家赔偿法": "中华人民共和国国家赔偿法",
        "人民调解法": "中华人民共和国人民调解法",
        "仲裁法": "中华人民共和国仲裁法",
        "道路交通安全法": "中华人民共和国道路交通安全法",
    ]

    static func fullName(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "〈", with: "《")
            .replacingOccurrences(of: "〉", with: "》")
        if let full = lawAliases[t] { return full }
        return t
    }

    static func shortAlias(for fullLawName: String) -> String? {
        if fullLawName.hasPrefix("中华人民共和国") {
            let stripped = String(fullLawName.dropFirst("中华人民共和国".count))
            if stripped.count >= 2 { return stripped }
        }
        return nil
    }

    // MARK: 多条文并列正则定义
    // 匹配示例：
    //   《中华人民共和国民法典》第7条、第465条
    //   《中华人民共和国刑法》第72条、第291条之二第1款
    //   《中华人民共和国刑法》第232条、 263条
    //   《最高人民法院关于……的解释》（法释〔2015〕1号，2020年修正）第20条、第23条
    private static let singleArtCore = #"([0-9〇零一二三四五六七八九十百千]{1,12})\s*条(?:\s*之([一二三四五六七八九十0-9]{1,4}))?((?:\s*第\s*[0-9〇零一二三四五六七八九十]{1,6}\s*[款项])*)"#

    private static let statuteChainRegex: NSRegularExpression? = {
        let firstClause = #"第\s*"# + singleArtCore
        let nextClause = #"(?:[、，,]|和|及|与|以及)\s*第?\s*"# + singleArtCore
        let pattern = #"《([^》\n]{2,90})》(?:\s*[（(][^）)\n]{1,48}[）)])?\s*("# + firstClause + #"(?:\s*"# + nextClause + #")*)"#
        return try? NSRegularExpression(pattern: pattern)
    }()

    private static let itemClauseRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"第?\s*"# + singleArtCore)
    }()

    private static let guidingRegex = try? NSRegularExpression(pattern: #"指导性案例\s*第?\s*([0-9]{1,4})\s*号"#)
    private static let docNoRegex = try? NSRegularExpression(pattern: #"(?:法(?:释|发|办|委)|高检发)〔\s*([0-9]{4})\s*〕\s*([0-9]{1,4})\s*号"#)
    private static let caseRefRegex = try? NSRegularExpression(pattern: #"[（(]\s*[0-9〇零一二三四五六七八九十]{4}\s*[）)]\s*[\u4e00-\u9fa5A-Za-z0-9（()）\-]{1,26}?号(?:之[一二三四五六七八九十0-9]{1,3})?"#)
    private static let lawOnlyRegex = try? NSRegularExpression(pattern: #"《([^》\n]{2,80})》"#)

    /// 扫描一段文本，返回按位置排序、互不重叠的引注（并列多条文会逐条生成独立 Citation！）
    static func scan(_ text: String) -> [Citation] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var found: [Citation] = []
        var covered = IndexSet()

        // 1. 优先识别《法律》（含修正/文号括号）+ 单条或多条并列条文链
        if let statuteChainRegex, let itemClauseRegex {
            statuteChainRegex.enumerateMatches(in: text, options: [], range: full) { m, _, _ in
                guard let m else { return }
                let groupRange = m.range
                if covered.intersects(integersIn: groupRange.location..<(groupRange.location + groupRange.length)) { return }

                let lawRaw = ns.substring(with: m.range(at: 1))
                let canonicalLaw = fullName(lawRaw)
                let chainRange = m.range(at: 2)
                let clauseMatches = itemClauseRegex.matches(in: text, options: [], range: chainRange)
                guard !clauseMatches.isEmpty else { return }

                for (idx, cm) in clauseMatches.enumerated() {
                    let numStr = ns.substring(with: cm.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    let numInt = chineseToInt(numStr)
                    var zhiPart = ""
                    if cm.range(at: 2).location != NSNotFound {
                        zhiPart = "之" + ns.substring(with: cm.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    }
                    var kuanPart = ""
                    if cm.range(at: 3).location != NSNotFound {
                        kuanPart = ns.substring(with: cm.range(at: 3)).replacingOccurrences(of: " ", with: "")
                    }

                    // 构造标准条号（阿拉伯数字优先，方便精确匹配与法宝 API 查询）
                    let normBaseNum = numInt.map { String($0) } ?? numStr
                    let artRaw = zhiPart.isEmpty ? normBaseNum : "\(normBaseNum)条\(zhiPart)"

                    // 第一条包含书名号前缀（《……》第X条），后续并列条文仅包裹自身（第Y条），保留中间顿号为普通文本
                    let spanRange: NSRange
                    if idx == 0 {
                        let endPos = cm.range.location + cm.range.length
                        spanRange = NSRange(location: groupRange.location, length: endPos - groupRange.location)
                    } else {
                        spanRange = cm.range
                    }

                    guard !covered.intersects(integersIn: spanRange.location..<(spanRange.location + spanRange.length)) else { continue }
                    covered.insert(integersIn: spanRange.location..<(spanRange.location + spanRange.length))

                    found.append(Citation(
                        range: spanRange,
                        kind: .statute,
                        display: ns.substring(with: spanRange),
                        lawFullName: canonicalLaw,
                        article: numInt,
                        articleRaw: artRaw,
                        subClause: kuanPart.isEmpty ? nil : kuanPart,
                        caseNo: nil,
                        extra: nil
                    ))
                }
            }
        }

        // 2. 指导性案例
        guidingRegex?.enumerateMatches(in: text, options: [], range: full) { m, _, _ in
            guard let m else { return }
            let r = m.range
            if covered.intersects(integersIn: r.location..<(r.location + r.length)) { return }
            covered.insert(integersIn: r.location..<(r.location + r.length))
            let n = ns.substring(with: m.range(at: 1))
            found.append(Citation(range: r, kind: .guiding, display: ns.substring(with: r),
                                  lawFullName: nil, article: nil, articleRaw: nil, subClause: nil,
                                  caseNo: nil, extra: "指导性案例第\(n)号"))
        }

        // 3. 司法解释文号
        docNoRegex?.enumerateMatches(in: text, options: [], range: full) { m, _, _ in
            guard let m else { return }
            let r = m.range
            if covered.intersects(integersIn: r.location..<(r.location + r.length)) { return }
            covered.insert(integersIn: r.location..<(r.location + r.length))
            let disp = ns.substring(with: r).replacingOccurrences(of: " ", with: "")
            found.append(Citation(range: r, kind: .docNo, display: ns.substring(with: r),
                                  lawFullName: nil, article: nil, articleRaw: nil, subClause: nil,
                                  caseNo: nil, extra: disp))
        }

        // 4. 裁判文书案号
        caseRefRegex?.enumerateMatches(in: text, options: [], range: full) { m, _, _ in
            guard let m else { return }
            let r = m.range
            if covered.intersects(integersIn: r.location..<(r.location + r.length)) { return }
            let raw = ns.substring(with: r)
            // 排除诸如 "（2020）年" 等误匹配
            guard raw.contains("刑") || raw.contains("民") || raw.contains("行") || raw.contains("执")
                    || raw.contains("赔") || raw.contains("破") || raw.contains("知") || raw.contains("海")
                    || raw.contains("字第") || raw.contains("最高法") || raw.contains("特") || raw.contains("调") else { return }
            covered.insert(integersIn: r.location..<(r.location + r.length))
            let cleanCase = raw
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "(", with: "（")
                .replacingOccurrences(of: ")", with: "）")
            found.append(Citation(range: r, kind: .caseRef, display: raw,
                                  lawFullName: nil, article: nil, articleRaw: nil, subClause: nil,
                                  caseNo: cleanCase, extra: nil))
        }

        // 5. 单独出现的《法律名称》
        lawOnlyRegex?.enumerateMatches(in: text, options: [], range: full) { m, _, _ in
            guard let m else { return }
            let r = m.range
            if covered.intersects(integersIn: r.location..<(r.location + r.length)) { return }
            let name = ns.substring(with: m.range(at: 1))
            guard looksLikeLawName(name) else { return }
            covered.insert(integersIn: r.location..<(r.location + r.length))
            found.append(Citation(range: r, kind: .lawRef, display: ns.substring(with: r),
                                  lawFullName: fullName(name), article: nil, articleRaw: nil, subClause: nil,
                                  caseNo: nil, extra: nil))
        }

        return found.sorted { $0.range.location < $1.range.location }
    }

    /// 为全文检索引擎生成某段关联法条文本的展开索引串（确保第2/3/N个并列条文及简称、中文数字均可被直接搜出！）
    static func expandedStatuteSearchIndex(for text: String) -> String {
        let statutes = scan(text).filter { $0.kind == .statute }
        guard !statutes.isEmpty else { return "" }
        var tokens: [String] = []
        for s in statutes {
            guard let law = s.lawFullName else { continue }
            let artPart = s.formattedArticlePart
            tokens.append("《\(law)》\(artPart)")
            tokens.append("\(law)\(artPart)")
            if let short = shortAlias(for: law) {
                tokens.append("\(short)\(artPart)")
                tokens.append("《\(short)》\(artPart)")
            }
            if let n = s.article, let cn = intToChinese(n) {
                tokens.append("第\(cn)条")
                if let short = shortAlias(for: law) {
                    tokens.append("\(short)第\(cn)条")
                }
            }
        }
        return tokens.joined(separator: " ")
    }

    static func looksLikeLawName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        if lawAliases[n] != nil { return true }
        if n.hasPrefix("中华人民共和国") { return true }
        if n.contains("最高人民法院") || n.contains("最高人民检察院") { return true }
        if n.hasSuffix("法") || n.hasSuffix("法典") { return true }
        if n.contains("条例") || n.contains("实施细则") || n.contains("解释") || n.contains("规定") || n.contains("办法") { return true }
        return false
    }

    // MARK: - 中文数字 ↔ 阿拉伯数字双向转换

    static let digits: [Character: Int] = [
        "〇": 0, "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
        "六": 6, "七": 7, "八": 8, "九": 9
    ]
    static let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000]

    static func chineseToInt(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let n = Int(t) { return n }
        var section = 0
        var current = 0
        var sawAny = false
        for ch in t {
            if let d = digits[ch] {
                current = d
                sawAny = true
            } else if let u = units[ch] {
                sawAny = true
                if current == 0 { current = 1 }
                section += current * u
                current = 0
            } else {
                return nil
            }
        }
        return sawAny ? (section + current) : nil
    }

    static func intToChinese(_ n: Int) -> String? {
        guard n > 0 && n < 10000 else { return nil }
        let cnDigits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        var out = ""
        let q = n / 1000
        let b = (n % 1000) / 100
        let s = (n % 100) / 10
        let g = n % 10

        if q > 0 { out += cnDigits[q] + "千" }
        if b > 0 {
            out += cnDigits[b] + "百"
        } else if q > 0 && (s > 0 || g > 0) {
            out += "零"
        }
        if s > 0 {
            if s == 1 && q == 0 && b == 0 {
                out += "十"
            } else {
                out += cnDigits[s] + "十"
            }
        } else if b > 0 && g > 0 {
            out += "零"
        }
        if g > 0 { out += cnDigits[g] }
        return out
    }
}

// MARK: - 渲染：把段落文本转成带引注标记的 HTML

enum CiteRenderer {

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count + 16)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(ch)
            }
        }
        return out
    }

    static func render(_ text: String) -> (html: String, count: Int) {
        let cits = CitationEngine.scan(text)
        guard !cits.isEmpty else { return (escape(text), 0) }
        let ns = text as NSString
        var html = ""
        var cursor = 0
        for c in cits {
            if c.range.location > cursor {
                html += escape(ns.substring(with: NSRange(location: cursor, length: c.range.location - cursor)))
            }
            let attrs = c.attributes.map { "\($0.0)=\"\(escape($0.1))\"" }.joined(separator: " ")
            html += "<span class=\"cite cite-\(c.kind.rawValue)\" \(attrs) tabindex=\"0\">"
            html += escape(ns.substring(with: c.range))
            html += "</span>"
            cursor = c.range.location + c.range.length
        }
        if cursor < ns.length {
            html += escape(ns.substring(with: NSRange(location: cursor, length: ns.length - cursor)))
        }
        return (html, cits.count)
    }
}

// MARK: - 复制带引注

enum Quoting {

    static func withCitation(quote: String, doc: CaseDoc?, paraNumber: Int) -> String {
        let clean = quote.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: "")
        guard let doc else {
            return "“\(clean)”"
        }
        if !doc.refNo.isEmpty {
            return "“\(clean)”（见人民法院案例库：《\(doc.title)》，入库编号：\(doc.refNo)，第\(paraNumber)段）"
        }
        var ref = doc.caseNo.isEmpty ? doc.title : doc.caseNo
        if doc.kind == .judgment { ref += "民事判决书" }
        let where_ = doc.court.isEmpty ? "第\(paraNumber)段" : "\(doc.court)\(ref)，第\(paraNumber)段"
        return "“\(clean)”（见\(where_)）"
    }
}
