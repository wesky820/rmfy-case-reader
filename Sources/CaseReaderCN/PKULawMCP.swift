import Foundation
import Combine

// MARK: - 北大法宝 MCP 原生客户端（支持全文拉取、结构化判决正文解析、案号核验与法条即看）
//
// 可选增强模块：用户在应用「设置」中填入自己的北大法宝 MCP Authorization Token（加密保存在本机钥匙串）即可启用；
// 未填写凭证时不会发起任何外部请求，亦不影响本地案例库阅读与检索。
//
// 支持四大网关协同与三级全文获取机制：
//   1. 聚合与全文网关（mcp-law-agg/1.0.0/mcp）：支持 get_document_content(gid) 读取原始文献全文及 list_entitlements 权限自检
//   2. 案例关键词与结构段网关（mcp-case -> search_cases_by_keyword）：提取审理经过、诉辩主张、本院查明、争议焦点、本院认为、裁判依据、裁判结果全段正文
//   3. 案例语义全文网关（mcp-case-search-service -> search_cases）：补充权威案例（指导性/公报/典型案例）全文 content 及普通案例查明/认为/结果全文
//   4. 法条原文网关（mcp-fatiao -> get_law_article）：即点即看法条原文与现行效力

struct PKULawCaseSection: Identifiable, Hashable {
    var id: String { title }
    let title: String
    let content: String

    var dict: [String: String] {
        ["title": title, "content": content]
    }
}

struct PKULawCaseItem: Identifiable, Hashable {
    var id: String { gid.isEmpty ? "\(caseNumber)-\(title)" : gid }
    let gid: String
    let title: String
    let caseNumber: String
    let court: String
    let date: String
    let docType: String
    let grades: [String]
    let resultType: String
    let judges: [String]
    let parties: String
    let agents: [String]
    let category: String
    let cause: String
    let instance: String
    let gist: String
    let refereeBasis: String
    let sourceNote: String
    let url: String
    /// 结构化或完整正文分节（审理经过 / 诉辩主张 / 本院查明 / 争议焦点 / 本院认为 / 裁判依据 / 裁判结果 / 全文）
    var sections: [PKULawCaseSection]
    /// 若已通过 get_document_content 或权威案例 content 拿到整篇连续正文
    var rawFullText: String

    /// 组装后的可读全文（优先使用完整连续正文，否则按法宝裁判文书标准结构拼合各段落）
    var assembledFullText: String {
        let trimmedRaw = Self.cleanText(rawFullText)
        if trimmedRaw.count >= 120 && sections.count <= 1 {
            return trimmedRaw
        }
        var blocks: [String] = []
        if !gist.isEmpty && !gist.contains("库里没有") {
            blocks.append("【裁判要旨】\n\(Self.cleanText(gist))")
        }
        if !parties.isEmpty {
            blocks.append("【当事人】\n\(Self.cleanText(parties))" + (agents.isEmpty ? "" : "\n诉讼代理人：\(agents.joined(separator: "；"))"))
        }
        for sec in sections where !sec.content.isEmpty {
            blocks.append("【\(sec.title)】\n\(Self.cleanText(sec.content))")
        }
        if blocks.isEmpty && !trimmedRaw.isEmpty {
            return trimmedRaw
        }
        if !judges.isEmpty || !date.isEmpty {
            var sig: [String] = []
            if !judges.isEmpty { sig.append("审理法官：\(judges.joined(separator: "、"))") }
            if !date.isEmpty { sig.append("裁判日期：\(date)") }
            blocks.append(sig.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n")
    }

    /// 是否有实质正文可供应用内直接精读
    var hasFullText: Bool {
        assembledFullText.count >= 60
    }

    /// 供引注浮层展示的核心裁判摘要预览
    var previewExcerpt: String {
        if !gist.isEmpty && !gist.contains("库里没有") {
            return Self.truncate(Self.cleanText(gist), maxLen: 160)
        }
        if let opinion = sections.first(where: { $0.title == "本院认为" || $0.title == "争议焦点" }), !opinion.content.isEmpty {
            return Self.truncate(Self.cleanText(opinion.content), maxLen: 160)
        }
        if let res = sections.first(where: { $0.title == "裁判结果" }), !res.content.isEmpty {
            return Self.truncate(Self.cleanText(res.content), maxLen: 140)
        }
        if !rawFullText.isEmpty {
            return Self.truncate(Self.cleanText(rawFullText), maxLen: 160)
        }
        return ""
    }

    var dict: [String: Any] {
        [
            "gid": gid,
            "title": title,
            "caseNumber": caseNumber,
            "court": court,
            "date": date,
            "docType": docType,
            "grades": grades,
            "resultType": resultType,
            "judges": judges,
            "parties": parties,
            "cause": cause,
            "gist": gist,
            "previewExcerpt": previewExcerpt,
            "hasFullText": hasFullText,
            "charCount": assembledFullText.count,
            "sourceNote": sourceNote,
            "url": url,
        ]
    }

    static func cleanText(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}")) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func truncate(_ s: String, maxLen: Int) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ")
        return flat.count > maxLen ? String(flat.prefix(maxLen)) + "…" : flat
    }
}

struct PKULawCaseResponse {
    let totalCount: Int
    let items: [PKULawCaseItem]
    let errorMessage: String?
}

struct PKULawFullTextResponse {
    let item: PKULawCaseItem
    /// 正文来源说明（如「北大法宝全文接口 get_document_content」或「北大法宝结构化全文」）
    let sourceLabel: String
    /// 补充提示（例如未开通 get_document_content 时提示已使用结构化正文）
    let note: String?
    let errorMessage: String?
}

struct PKULawArticleResponse {
    let lawTitle: String
    let articleLabel: String
    let content: String
    let timeliness: String
    let documentNo: String
    let url: String
    let errorMessage: String?

    var dict: [String: Any] {
        [
            "lawTitle": lawTitle,
            "articleLabel": articleLabel,
            "content": content,
            "timeliness": timeliness,
            "documentNo": documentNo,
            "url": url,
            "error": errorMessage ?? "",
        ]
    }
}

@MainActor
final class PKULawClient: ObservableObject {

    static let shared = PKULawClient()

    private let defaultAggURL = "https://apim-gateway.pkulaw.com/mcp-law-agg/1.0.0/mcp"
    private let defaultCaseURL = "https://apim-gateway.pkulaw.com/mcp-case"
    private let defaultSemanticCaseURL = "https://apim-gateway.pkulaw.com/mcp-case-search-service"
    private let defaultLawURL = "https://apim-gateway.pkulaw.com/mcp-fatiao"

    // 内存缓存
    private var caseCache: [String: PKULawCaseResponse] = [:]
    private var fullTextCache: [String: PKULawFullTextResponse] = [:]
    private var lawCache: [String: PKULawArticleResponse] = [:]
    private var sessionIDs: [String: String] = [:]

    private init() {}

    /// 用户在「设置」中填写的北大法宝 MCP Token（保存在本机 macOS 钥匙串）
    var customToken: String {
        get {
            if let k = Keychain.get("pkulaw_token"), !k.isEmpty { return k }
            return ProcessInfo.processInfo.environment["PKULAW_MCP_TOKEN"] ?? ""
        }
        set {
            Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), for: "pkulaw_token")
            clearCaches()
            objectWillChange.send()
        }
    }

    /// 聚合与全文网关（支持 get_document_content / 22 项聚合工具）
    var aggEndpoint: String {
        get {
            let custom = UserDefaults.standard.string(forKey: "pkulaw.aggURL") ?? ""
            return custom.isEmpty ? defaultAggURL : custom
        }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "pkulaw.aggURL")
            clearCaches()
        }
    }

    var caseEndpoint: String {
        get {
            let custom = UserDefaults.standard.string(forKey: "pkulaw.caseURL") ?? ""
            return custom.isEmpty ? defaultCaseURL : custom
        }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "pkulaw.caseURL")
            clearCaches()
        }
    }

    var semanticCaseEndpoint: String {
        get {
            let custom = UserDefaults.standard.string(forKey: "pkulaw.semanticCaseURL") ?? ""
            return custom.isEmpty ? defaultSemanticCaseURL : custom
        }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "pkulaw.semanticCaseURL")
            clearCaches()
        }
    }

    var lawEndpoint: String {
        get {
            let custom = UserDefaults.standard.string(forKey: "pkulaw.lawURL") ?? ""
            return custom.isEmpty ? defaultLawURL : custom
        }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "pkulaw.lawURL")
            clearCaches()
        }
    }

    func clearCaches() {
        caseCache.removeAll()
        fullTextCache.removeAll()
        lawCache.removeAll()
        sessionIDs.removeAll()
    }

    var effectiveAuthorizationHeader: String {
        let trimmed = customToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.lowercased().hasPrefix("bearer ") { return trimmed }
        return "Bearer \(trimmed)"
    }

    var isConfigured: Bool {
        !effectiveAuthorizationHeader.isEmpty
    }

    // MARK: - 1. 按案号或关键词检索北大法宝案例（直接提取全量结构化判决正文）

    func lookupCase(caseNo: String) async -> PKULawCaseResponse {
        let cleanNo = caseNo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNo.isEmpty else {
            return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: "案号为空")
        }
        let cacheKey = "no:\(cleanNo)"
        if let cached = caseCache[cacheKey] { return cached }
        guard isConfigured else {
            return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: "未配置北大法宝 MCP 凭证，请在「设置」中填入")
        }

        let args: [String: Any] = [
            "case_number": cleanNo,
            "page_size": 5,
        ]
        let resp = await performKeywordCaseSearch(args: args, fallbackCaseNo: cleanNo)
        if resp.errorMessage == nil {
            caseCache[cacheKey] = resp
        }
        return resp
    }

    /// 通用法宝案例检索：自动识别案号或自然语言案情，合并关键词结构段与语义全文检索结果
    func searchCasesUniversal(query: String) async -> PKULawCaseResponse {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: "请输入案号、标题或争议焦点关键词")
        }
        let cacheKey = "uni:\(q)"
        if let cached = caseCache[cacheKey] { return cached }
        guard isConfigured else {
            return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: "未配置北大法宝 MCP 凭证，请在「设置」中填入")
        }

        // 若输入包含案号特征（如“民终”、“刑初”、“号”且带年份），优先按案号精准查
        let looksLikeCaseNo = q.range(of: #"[（\(]?[12][09][0-9]{2}[）\)]?.*号"#, options: .regularExpression) != nil
        if looksLikeCaseNo {
            let byNo = await lookupCase(caseNo: q)
            if !byNo.items.isEmpty { return byNo }
        }

        // 并行调用语义类案全文检索（mcp-case-search-service）与关键词结构段检索（mcp-case）
        async let semTask = performSemanticCaseSearch(text: q, size: 6)
        async let kwTask = performKeywordCaseSearch(args: ["fulltext": String(q.prefix(38)), "page_size": 5], fallbackCaseNo: "")
        let (semResp, kwResp) = await (semTask, kwTask)

        var merged: [PKULawCaseItem] = []
        var byGid: [String: Int] = [:]

        for item in kwResp.items + semResp.items {
            let key = item.gid.isEmpty ? "\(item.caseNumber)#\(item.title)" : item.gid
            if let existingIdx = byGid[key] {
                // 合并更丰富的正文段落
                if item.assembledFullText.count > merged[existingIdx].assembledFullText.count {
                    merged[existingIdx] = Self.mergeCaseItems(primary: item, secondary: merged[existingIdx])
                } else {
                    merged[existingIdx] = Self.mergeCaseItems(primary: merged[existingIdx], secondary: item)
                }
            } else {
                byGid[key] = merged.count
                merged.append(item)
            }
        }

        let err = merged.isEmpty ? (kwResp.errorMessage ?? semResp.errorMessage) : nil
        let out = PKULawCaseResponse(totalCount: max(kwResp.totalCount, merged.count), items: merged, errorMessage: err)
        if err == nil { caseCache[cacheKey] = out }
        return out
    }

    // MARK: - 2. 三级全文拉取（get_document_content -> 结构化判决分段 -> 语义库全文补全）

    func fetchFullText(for item: PKULawCaseItem) async -> PKULawFullTextResponse {
        let cacheKey = item.gid.isEmpty ? item.id : item.gid
        if let cached = fullTextCache[cacheKey] { return cached }
        guard isConfigured else {
            return PKULawFullTextResponse(item: item, sourceLabel: "", note: nil,
                                          errorMessage: "未配置北大法宝 MCP 凭证")
        }

        var enriched = item
        var docContentNote: String? = nil

        // 第一级：调用聚合网关 get_document_content(gid) 获取原始文献全文
        if !item.gid.isEmpty {
            do {
                let res = try await callMCPTool(
                    endpoint: aggEndpoint,
                    toolName: "get_document_content",
                    arguments: ["gid": item.gid]
                )
                if (res["isError"] as? Bool) != true,
                   let docBody = Self.extractFullDocumentBody(from: res),
                   docBody.count >= 60 {
                    enriched.rawFullText = docBody
                    if enriched.sections.isEmpty {
                        enriched.sections = Self.splitRawJudgmentIntoSections(docBody)
                    }
                    let out = PKULawFullTextResponse(
                        item: enriched,
                        sourceLabel: "北大法宝全文接口（get_document_content）",
                        note: nil,
                        errorMessage: nil
                    )
                    fullTextCache[cacheKey] = out
                    return out
                }
            } catch {
                let desc = error.localizedDescription
                if desc.contains("403") || desc.contains("900906") || desc.contains("900908") {
                    docContentNote = "当前法宝密钥未单独开通 get_document_content 原始版式接口，已自动通过法宝案例 MCP 组装完整裁判结构正文。"
                }
            }
        }

        // 第二级：若当前条目尚未包含关键词库完整结构段且有案号，回查 mcp-case 补齐 8 大裁判段落
        if enriched.sections.count <= 2, !enriched.caseNumber.isEmpty {
            let kw = await performKeywordCaseSearch(
                args: ["case_number": enriched.caseNumber, "page_size": 3],
                fallbackCaseNo: enriched.caseNumber
            )
            if let hit = kw.items.first(where: { (!enriched.gid.isEmpty && $0.gid == enriched.gid) || $0.caseNumber == enriched.caseNumber }) ?? kw.items.first {
                enriched = Self.mergeCaseItems(primary: enriched, secondary: hit)
            }
        }

        // 第三级：若关键词库对指导性/公报/典型案例未拆出段落，回查语义案例库（mcp-case-search-service）补齐 content / 查明 / 认为 / 结果全文
        if !enriched.hasFullText {
            let queryText = [enriched.caseNumber, enriched.title].filter { !$0.isEmpty }.joined(separator: " ")
            if queryText.count >= 2 {
                let sem = await performSemanticCaseSearch(text: queryText, size: 5)
                if let hit = sem.items.first(where: {
                    (!enriched.gid.isEmpty && $0.gid == enriched.gid)
                        || (!enriched.caseNumber.isEmpty && Self.normalizeCaseNo($0.caseNumber) == Self.normalizeCaseNo(enriched.caseNumber))
                        || $0.title == enriched.title
                }) {
                    enriched = Self.mergeCaseItems(primary: hit, secondary: enriched)
                }
            }
        }

        if enriched.hasFullText {
            let src = enriched.rawFullText.count >= 120 && enriched.sections.count <= 1
                ? "北大法宝权威案例全文"
                : "北大法宝裁判结构化全文（共 \(enriched.sections.count) 节 · \(enriched.assembledFullText.count) 字）"
            let out = PKULawFullTextResponse(
                item: enriched,
                sourceLabel: src,
                note: docContentNote,
                errorMessage: nil
            )
            fullTextCache[cacheKey] = out
            return out
        } else {
            return PKULawFullTextResponse(
                item: enriched,
                sourceLabel: "北大法宝题录",
                note: docContentNote,
                errorMessage: "该篇文书在法宝公开接口中仅含题录摘要，可点击「法宝网页」核阅原始页面。"
            )
        }
    }

    // MARK: - 3. 连通性与开通服务自检（供「设置」一键检测）

    func checkAccountStatus() async -> String {
        guard isConfigured else { return "未检测到 Authorization Token" }
        do {
            let res = try await callMCPTool(endpoint: aggEndpoint, toolName: "list_entitlements", arguments: [:])
            if let sc = res["structuredContent"] as? [String: Any] {
                let total = sc["total_count"] as? Int ?? 0
                let on = sc["turned_on_count"] as? Int ?? 0
                let items = sc["items"] as? [[String: Any]] ?? []
                let hasDocContent = items.contains {
                    let sid = ($0["server_id"] as? String ?? "").lowercased()
                    let title = ($0["title"] as? String ?? "")
                    return (sid.contains("doc") && !sid.contains("link")) || title.contains("正文")
                }
                let docNote = hasDocContent ? "含法宝正文接口" : "已开启案例结构化全文与语义全文检索"
                return "连接正常 · 已开启 \(on)/\(total) 项法宝 MCP 服务（\(docNote)）"
            }
            if let txt = extractContentText(res)?.components(separatedBy: "\n").first {
                return "连接正常 · \(txt)"
            }
            return "北大法宝网关连接成功"
        } catch {
            // 回退测试案例网关
            let test = await performKeywordCaseSearch(args: ["case_number": "（2021）最高法知民终824号", "page_size": 1], fallbackCaseNo: "")
            if test.errorMessage == nil {
                return "案例与法条网关连接正常（聚合网关提示：\(error.localizedDescription)）"
            }
            return "连接失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 4. 按法名 + 条号查询北大法宝条文原文

    func lookupLawArticle(lawName: String, articleRaw: String) async -> PKULawArticleResponse {
        let cleanLaw = lawName
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanArt = articleRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanArt.hasPrefix("第") && cleanArt.contains("之") {
            cleanArt = "第" + cleanArt
            if !cleanArt.contains("条") {
                cleanArt = cleanArt.replacingOccurrences(of: "之", with: "条之")
            }
        }
        let cacheKey = "\(cleanLaw)#\(cleanArt)"
        if let cached = lawCache[cacheKey] { return cached }
        guard isConfigured else {
            return PKULawArticleResponse(lawTitle: cleanLaw, articleLabel: cleanArt, content: "",
                                         timeliness: "", documentNo: "", url: "",
                                         errorMessage: "未配置北大法宝 MCP")
        }

        let args: [String: Any] = [
            "law_title": cleanLaw,
            "article_number": cleanArt,
        ]
        do {
            let result = try await callMCPTool(endpoint: lawEndpoint, toolName: "get_law_article", arguments: args)
            if let sc = result["structuredContent"] as? [String: Any],
               let content = sc["article_content"] as? String, !content.isEmpty {
                var url = ""
                if let cit = sc["citation"] as? [String: Any], let u = cit["url"] as? String {
                    url = Self.cleanLawAnchorURL(u)
                } else if let gid = sc["gid"] as? String, !gid.isEmpty {
                    url = "https://www.pkulaw.com/chl/\(gid).html?way=mcp"
                }
                let resp = PKULawArticleResponse(
                    lawTitle: sc["law_title"] as? String ?? cleanLaw,
                    articleLabel: sc["article_label"] as? String ?? cleanArt,
                    content: content,
                    timeliness: sc["timeliness"] as? String ?? "",
                    documentNo: sc["document_no"] as? String ?? "",
                    url: url,
                    errorMessage: nil
                )
                lawCache[cacheKey] = resp
                return resp
            } else {
                let msg = extractContentText(result)?.components(separatedBy: "\n").first ?? "未查到对应现行条文"
                return PKULawArticleResponse(lawTitle: cleanLaw, articleLabel: cleanArt, content: "",
                                             timeliness: "", documentNo: "", url: "", errorMessage: msg)
            }
        } catch {
            return PKULawArticleResponse(lawTitle: cleanLaw, articleLabel: cleanArt, content: "",
                                         timeliness: "", documentNo: "", url: "", errorMessage: error.localizedDescription)
        }
    }

    // MARK: - 内部检索实现与解析器

    private func performKeywordCaseSearch(args: [String: Any], fallbackCaseNo: String) async -> PKULawCaseResponse {
        do {
            let result = try await callMCPTool(endpoint: caseEndpoint, toolName: "search_cases_by_keyword", arguments: args)
            if let isErr = result["isError"] as? Bool, isErr {
                let msg = extractContentText(result) ?? "法宝接口返回错误"
                return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: msg)
            }
            guard let sc = result["structuredContent"] as? [String: Any] else {
                let text = extractContentText(result) ?? ""
                return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: text.isEmpty ? "无结构化响应" : nil)
            }
            let total = sc["total_count"] as? Int ?? 0
            let rawItems = sc["items"] as? [[String: Any]] ?? []
            let contentLinks = extractMarkdownLinks(from: extractContentText(result) ?? "")

            let parsedItems: [PKULawCaseItem] = rawItems.map { item in
                Self.parseKeywordCaseItem(item, fallbackCaseNo: fallbackCaseNo, contentLinks: contentLinks)
            }
            return PKULawCaseResponse(totalCount: max(total, parsedItems.count), items: parsedItems, errorMessage: nil)
        } catch {
            return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: error.localizedDescription)
        }
    }

    private func performSemanticCaseSearch(text: String, size: Int) async -> PKULawCaseResponse {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard clean.count >= 2 else {
            return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: nil)
        }
        do {
            let result = try await callMCPTool(
                endpoint: semanticCaseEndpoint,
                toolName: "search_cases",
                arguments: ["text": clean, "size": size]
            )
            guard let sc = result["structuredContent"] as? [String: Any] else {
                return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: nil)
            }
            let authCases = sc["authoritative_cases"] as? [[String: Any]] ?? []
            let ordCases = sc["ordinary_cases"] as? [[String: Any]] ?? []
            let parsed = (authCases + ordCases).map { Self.parseSemanticCaseItem($0) }
            return PKULawCaseResponse(totalCount: parsed.count, items: parsed, errorMessage: nil)
        } catch {
            return PKULawCaseResponse(totalCount: 0, items: [], errorMessage: error.localizedDescription)
        }
    }

    private static func parseKeywordCaseItem(_ item: [String: Any], fallbackCaseNo: String, contentLinks: [String]) -> PKULawCaseItem {
        let gid = item["gid"] as? String ?? ""
        var url = ""
        if let cit = item["citation"] as? [String: Any], let u = cit["url"] as? String, !u.isEmpty {
            url = u
        } else if let matched = contentLinks.first(where: { !gid.isEmpty && $0.contains(gid) }) {
            url = matched
        } else if !gid.isEmpty {
            url = "https://www.pkulaw.com/pfnl/\(gid).html?way=mcp"
        }

        let docTypes = Self.stringArray(item["document_attr"])
        let grades = Self.stringArray(item["case_grade"])
        let judges = Self.stringArray(item["judge"])
        let agents = Self.stringArray(item["agent"]).map { $0.replacingOccurrences(of: "#", with: "·") }
        let resType = Self.firstNonEmptyString(item["result_type"]) ?? Self.firstNonEmptyString(item["final_result"]) ?? ""
        let catArr = Self.stringArray(item["category"])
        let rawCat = catArr.first ?? (item["case_class_name"] as? String ?? "")
        let accusations = Self.stringArray(item["accusation"])
        let cause = accusations.first ?? (catArr.count >= 2 ? catArr.last! : "")
        let procs = Self.stringArray(item["procedure"])

        let gist = Self.nonNullString(item["gist"]) ?? Self.nonNullString(item["core"]) ?? ""
        let refBasis = Self.nonNullString(item["referee_basis"]) ?? ""

        // 按中国裁判文书标准顺序组装全部正文结构段！
        let sectionPairs: [(String, String?)] = [
            ("审理经过", Self.nonNullString(item["trial_after"])),
            ("诉辩主张", Self.nonNullString(item["plaintiff_claims"])),
            ("答辩意见", Self.nonNullString(item["defense_viewpoint"])),
            ("本院查明", Self.nonNullString(item["ascertain"])),
            ("争议焦点", Self.nonNullString(item["controversial_focus"])),
            ("本院认为", Self.nonNullString(item["identified"])),
            ("裁判依据", refBasis.isEmpty ? nil : refBasis),
            ("裁判结果", Self.nonNullString(item["judgment_result"])),
        ]
        var sections: [PKULawCaseSection] = []
        for (secTitle, rawVal) in sectionPairs {
            if let v = rawVal, !v.isEmpty, !v.contains("库里没有") {
                // 避免「争议焦点」只是「本院认为」第一句话的完全重复
                if secTitle == "争议焦点",
                   let idVal = Self.nonNullString(item["identified"]),
                   idVal.hasPrefix(v) {
                    continue
                }
                sections.append(PKULawCaseSection(title: secTitle, content: PKULawCaseItem.cleanText(v)))
            }
        }
        if sections.isEmpty, let snip = Self.nonNullString(item["fulltext_snippet"]), !snip.isEmpty {
            sections.append(PKULawCaseSection(title: "正文节选", content: PKULawCaseItem.cleanText(snip)))
        }

        return PKULawCaseItem(
            gid: gid,
            title: Self.nonNullString(item["title"]) ?? fallbackCaseNo,
            caseNumber: Self.nonNullString(item["case_number"]) ?? fallbackCaseNo,
            court: Self.nonNullString(item["court"]) ?? "",
            date: Self.nonNullString(item["last_instance_date"]) ?? Self.nonNullString(item["issue_date"]) ?? "",
            docType: docTypes.first ?? "",
            grades: grades,
            resultType: resType,
            judges: judges,
            parties: Self.nonNullString(item["party"]) ?? "",
            agents: agents,
            category: rawCat,
            cause: cause,
            instance: procs.first ?? "",
            gist: gist,
            refereeBasis: refBasis,
            sourceNote: Self.nonNullString(item["source_note"]) ?? "",
            url: url,
            sections: sections,
            rawFullText: ""
        )
    }

    private static func parseSemanticCaseItem(_ item: [String: Any]) -> PKULawCaseItem {
        let gid = Self.nonNullString(item["gid"]) ?? ""
        let url = Self.nonNullString(item["url"]) ?? (gid.isEmpty ? "" : "https://www.pkulaw.com/pfnl/\(gid).html?way=mcp")
        let grade = Self.nonNullString(item["case_grade"]) ?? ""
        let fullContent = Self.nonNullString(item["content"]) ?? ""

        var sections: [PKULawCaseSection] = []
        if let asc = Self.nonNullString(item["ascertain"]), !asc.isEmpty {
            sections.append(PKULawCaseSection(title: "本院查明", content: PKULawCaseItem.cleanText(asc)))
        }
        if let idf = Self.nonNullString(item["identified"]), !idf.isEmpty {
            sections.append(PKULawCaseSection(title: "本院认为", content: PKULawCaseItem.cleanText(idf)))
        }
        if let res = Self.nonNullString(item["referee_result"]), !res.isEmpty {
            sections.append(PKULawCaseSection(title: "裁判结果", content: PKULawCaseItem.cleanText(res)))
        }
        if sections.isEmpty && !fullContent.isEmpty {
            sections = splitRawJudgmentIntoSections(fullContent)
        }

        return PKULawCaseItem(
            gid: gid,
            title: Self.nonNullString(item["title"]) ?? "",
            caseNumber: Self.nonNullString(item["case_number"]) ?? "",
            court: Self.nonNullString(item["courthouse_name"]) ?? Self.nonNullString(item["court"]) ?? "",
            date: Self.nonNullString(item["decision_date"]) ?? "",
            docType: Self.nonNullString(item["doc_type"]) ?? "",
            grades: grade.isEmpty ? [] : [grade],
            resultType: "",
            judges: [],
            parties: "",
            agents: [],
            category: Self.nonNullString(item["case_type"]) ?? "",
            cause: Self.nonNullString(item["cause_of_action"]) ?? "",
            instance: "",
            gist: "",
            refereeBasis: "",
            sourceNote: "",
            url: url,
            sections: sections,
            rawFullText: fullContent
        )
    }

    private static func mergeCaseItems(primary: PKULawCaseItem, secondary: PKULawCaseItem) -> PKULawCaseItem {
        var mergedSections = primary.sections
        for sec in secondary.sections {
            if let idx = mergedSections.firstIndex(where: { $0.title == sec.title }) {
                if sec.content.count > mergedSections[idx].content.count {
                    mergedSections[idx] = sec
                }
            } else {
                mergedSections.append(sec)
            }
        }
        // 保持标准文书阅读顺序
        let order = ["审理经过", "基本案情", "案情摘要", "诉辩主张", "答辩意见", "本院查明", "争议焦点", "本院认为", "裁判理由", "裁判依据", "裁判结果", "典型意义", "案例正文", "正文节选"]
        mergedSections.sort { a, b in
            let ia = order.firstIndex(of: a.title) ?? 99
            let ib = order.firstIndex(of: b.title) ?? 99
            return ia < ib
        }

        return PKULawCaseItem(
            gid: primary.gid.isEmpty ? secondary.gid : primary.gid,
            title: primary.title.isEmpty ? secondary.title : primary.title,
            caseNumber: primary.caseNumber.isEmpty ? secondary.caseNumber : primary.caseNumber,
            court: primary.court.isEmpty ? secondary.court : primary.court,
            date: primary.date.isEmpty ? secondary.date : primary.date,
            docType: primary.docType.isEmpty ? secondary.docType : primary.docType,
            grades: primary.grades.isEmpty ? secondary.grades : primary.grades,
            resultType: primary.resultType.isEmpty ? secondary.resultType : primary.resultType,
            judges: primary.judges.isEmpty ? secondary.judges : primary.judges,
            parties: primary.parties.isEmpty ? secondary.parties : primary.parties,
            agents: primary.agents.isEmpty ? secondary.agents : primary.agents,
            category: primary.category.isEmpty ? secondary.category : primary.category,
            cause: primary.cause.isEmpty ? secondary.cause : primary.cause,
            instance: primary.instance.isEmpty ? secondary.instance : primary.instance,
            gist: primary.gist.isEmpty ? secondary.gist : primary.gist,
            refereeBasis: primary.refereeBasis.isEmpty ? secondary.refereeBasis : primary.refereeBasis,
            sourceNote: primary.sourceNote.isEmpty ? secondary.sourceNote : primary.sourceNote,
            url: primary.url.isEmpty ? secondary.url : primary.url,
            sections: mergedSections,
            rawFullText: primary.rawFullText.count >= secondary.rawFullText.count ? primary.rawFullText : secondary.rawFullText
        )
    }

    /// 从 get_document_content 返回体中语义化提取正文字符串
    private static func extractFullDocumentBody(from result: [String: Any]) -> String? {
        if let sc = result["structuredContent"] as? [String: Any] {
            for key in ["content", "document_content", "fulltext", "full_text", "markdown", "body", "text", "original_text"] {
                if let s = sc[key] as? String, s.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40 {
                    return PKULawCaseItem.cleanText(s)
                }
            }
            if let secs = sc["sections"] as? [[String: Any]], !secs.isEmpty {
                let joined = secs.compactMap { dict -> String? in
                    let t = (dict["title"] as? String) ?? (dict["heading"] as? String) ?? ""
                    let b = (dict["content"] as? String) ?? (dict["text"] as? String) ?? ""
                    guard !b.isEmpty else { return nil }
                    return t.isEmpty ? b : "【\(t)】\n\(b)"
                }.joined(separator: "\n\n")
                if joined.count >= 40 { return PKULawCaseItem.cleanText(joined) }
            }
        }
        if let arr = result["content"] as? [[String: Any]] {
            let texts = arr.compactMap { $0["text"] as? String }
            let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if joined.count >= 120 {
                return PKULawCaseItem.cleanText(joined)
            }
        }
        return nil
    }

    /// 将整段典型/指导性案例正文智能拆分为章节，便于阅读器生成目录与段落卡片
    nonisolated static func splitRawJudgmentIntoSections(_ raw: String) -> [PKULawCaseSection] {
        let cleaned = PKULawCaseItem.cleanText(raw)
        guard !cleaned.isEmpty else { return [] }
        let markers = ["基本案情", "案情摘要", "裁判要旨", "裁判要点", "审理经过", "本院查明", "本院认为", "裁判理由", "裁判结果", "典型意义"]
        var sections: [PKULawCaseSection] = []
        var currentTitle = "案例正文"
        var buffer: [String] = []

        for line in cleaned.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let matched = markers.first(where: {
                trimmed == $0 || trimmed == "【\($0)】" || trimmed.hasPrefix("\($0)：") || trimmed.hasPrefix("\($0):")
            }) {
                if !buffer.isEmpty {
                    sections.append(PKULawCaseSection(title: currentTitle, content: buffer.joined(separator: "\n")))
                    buffer.removeAll()
                }
                currentTitle = matched
                let rest = trimmed
                    .replacingOccurrences(of: "【\(matched)】", with: "")
                    .replacingOccurrences(of: "\(matched)：", with: "")
                    .replacingOccurrences(of: "\(matched):", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty && rest != matched {
                    buffer.append(rest)
                }
            } else {
                buffer.append(trimmed)
            }
        }
        if !buffer.isEmpty {
            sections.append(PKULawCaseSection(title: currentTitle, content: buffer.joined(separator: "\n")))
        }
        return sections
    }

    private static func normalizeCaseNo(_ s: String) -> String {
        s.replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func cleanLawAnchorURL(_ u: String) -> String {
        u.replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression)
    }

    private static func nonNullString(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.isEmpty || t == "null") ? nil : t
    }

    private static func stringArray(_ v: Any?) -> [String] {
        if let arr = v as? [String] {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let s = nonNullString(v) { return [s] }
        return []
    }

    private static func firstNonEmptyString(_ v: Any?) -> String? {
        stringArray(v).first
    }

    // MARK: - 底层 Streamable HTTP JSON-RPC 传输（兼容直接 JSON、多行 SSE data: 与 Mcp-Session-Id 会话握手）

    private func callMCPTool(endpoint: String, toolName: String, arguments: [String: Any]) async throws -> [String: Any] {
        do {
            return try await sendJSONRPC(endpoint: endpoint, method: "tools/call", params: [
                "name": toolName,
                "arguments": arguments,
            ])
        } catch let err as NSError where err.code == 400 || err.code == 404 || err.localizedDescription.lowercased().contains("session") {
            // 若远端要求先握手建立 Mcp-Session-Id，自动执行一次 initialize 后重试
            _ = try? await sendJSONRPC(endpoint: endpoint, method: "initialize", params: [
                "protocolVersion": "2025-03-26",
                "capabilities": [String: Any](),
                "clientInfo": ["name": "CaseReaderCN", "version": "0.3.0"],
            ])
            return try await sendJSONRPC(endpoint: endpoint, method: "tools/call", params: [
                "name": toolName,
                "arguments": arguments,
            ])
        }
    }

    private func sendJSONRPC(endpoint: String, method: String, params: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: endpoint) else {
            throw NSError(domain: "PKULawMCP", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 MCP 地址"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 22
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let auth = effectiveAuthorizationHeader
        if !auth.isEmpty {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        if let sid = sessionIDs[endpoint], !sid.isEmpty {
            req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id")
        }

        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": Int.random(in: 1...999_999),
            "method": method,
            "params": params,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse {
            if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") ?? http.value(forHTTPHeaderField: "mcp-session-id"),
               !sid.isEmpty {
                sessionIDs[endpoint] = sid
            }
            if http.statusCode >= 400 {
                let bodyHint = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
                throw NSError(domain: "PKULawMCP", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "北大法宝网关响应 HTTP \(http.statusCode) \(bodyHint)"])
            }
        }

        if let jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = jsonObj["error"] as? [String: Any], let msg = err["message"] as? String {
                throw NSError(domain: "PKULawMCP", code: -2, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            if let res = jsonObj["result"] as? [String: Any] { return res }
        }

        let rawText = String(data: data, encoding: .utf8) ?? ""
        var sseDataBuffer: [String] = []
        var lastResult: [String: Any]? = nil

        func flushBuffer() throws {
            guard !sseDataBuffer.isEmpty else { return }
            let joined = sseDataBuffer.joined(separator: "\n")
            sseDataBuffer.removeAll()
            guard let d = joined.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                throw NSError(domain: "PKULawMCP", code: -2, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            if let res = obj["result"] as? [String: Any] {
                lastResult = res
            }
        }

        for rawLine in rawText.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                try flushBuffer()
                if let r = lastResult { return r }
            } else if trimmed.hasPrefix("data:") {
                let part = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                sseDataBuffer.append(part)
            }
        }
        try flushBuffer()
        if let r = lastResult { return r }

        throw NSError(domain: "PKULawMCP", code: -3, userInfo: [NSLocalizedDescriptionKey: "无法解析法宝 MCP 响应"])
    }

    private func extractContentText(_ result: [String: Any]) -> String? {
        guard let arr = result["content"] as? [[String: Any]] else { return nil }
        let texts = arr.compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    private func extractMarkdownLinks(from text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"https://www\.pkulaw\.com/[^\s\)]+"#) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range)
        }
    }
}
