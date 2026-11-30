import Foundation
import SwiftUI

// MARK: - 核心数据模型

/// 案件性质（一级分类）
enum CaseCategory: String, Codable, CaseIterable, Identifiable {
    case criminal = "刑事"
    case civil = "民事"
    case administrative = "行政"
    case execution = "执行"
    case executionImpl = "执行实施"
    case stateCompensation = "国家赔偿"
    case mediation = "调解"
    case other = "其他"

    var id: String { rawValue }

    /// 根据原始一级分类、案号、标题、关键词综合推断案件性质（绝不轻易落入“其他”）
    static func resolve(rawCategory: String, caseNo: String = "", title: String = "", subCategory: String = "", keywords: String = "") -> CaseCategory {
        let cat = rawCategory.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = CaseCategory(rawValue: cat), exact != .other {
            return exact
        }
        if cat.contains("刑事") { return .criminal }
        if cat.contains("民事") || cat.contains("商事") || cat.contains("知产") || cat.contains("知识产权") || cat.contains("海事") { return .civil }
        if cat.contains("行政") { return .administrative }
        if cat.contains("国家赔偿") || cat.contains("赔偿") { return .stateCompensation }
        if cat.contains("执行实施") { return .executionImpl }
        if cat.contains("执行") { return .execution }
        if cat.contains("调解") { return .mediation }

        // 从案号字号推断
        let no = caseNo.replacingOccurrences(of: " ", with: "")
        if !no.isEmpty {
            if no.range(of: #"刑(初|终|申|再|更|核|抗|复)"#, options: .regularExpression) != nil { return .criminal }
            if no.range(of: #"(民|商|知民|破|海|特)(初|终|申|再|撤|辖|督|算|特)"#, options: .regularExpression) != nil || no.contains("民初") || no.contains("民终") || no.contains("民申") || no.contains("民再") { return .civil }
            if no.range(of: #"(行|知行)(初|终|申|再|赔|审)"#, options: .regularExpression) != nil { return .administrative }
            if no.contains("赔") { return .stateCompensation }
            if no.contains("执") { return .execution }
            if no.contains("调") { return .mediation }
        }

        // 从二级案由/标题/关键词推断
        let combined = "\(subCategory) \(title) \(keywords)"
        if combined.contains("国家赔偿") || combined.contains("刑事赔偿") || combined.contains("行政赔偿") { return .stateCompensation }
        if combined.contains("执行异议") && !combined.contains("之诉") { return .execution }
        if combined.contains("刑事") || combined.range(of: #"罪(案|$|\s|，|,)"#, options: .regularExpression) != nil || subCategory.hasSuffix("罪") {
            return .criminal
        }
        if combined.contains("行政") { return .administrative }
        if combined.contains("调解") && !combined.contains("纠纷") { return .mediation }
        if combined.contains("纠纷") || combined.contains("民事") || combined.contains("重整案") || combined.contains("破产") || combined.contains("诉") {
            return .civil
        }
        if combined.contains("执行") { return .execution }
        return .other
    }

    var tintColor: Color {
        switch self {
        case .criminal: return Color(red: 0.78, green: 0.19, blue: 0.22)          // 绛红
        case .civil: return Color(red: 0.14, green: 0.42, blue: 0.76)             // 靛蓝
        case .administrative: return Color(red: 0.09, green: 0.52, blue: 0.49)    // 青黛
        case .execution, .executionImpl: return Color(red: 0.76, green: 0.45, blue: 0.10) // 琥珀
        case .stateCompensation: return Color(red: 0.49, green: 0.28, blue: 0.72) // 紫檀
        case .mediation: return Color(red: 0.16, green: 0.56, blue: 0.34)         // 翠竹
        case .other: return Color.secondary
        }
    }

    var cssClass: String {
        switch self {
        case .criminal: return "cat-criminal"
        case .civil: return "cat-civil"
        case .administrative: return "cat-admin"
        case .execution, .executionImpl: return "cat-exec"
        case .stateCompensation: return "cat-comp"
        case .mediation: return "cat-med"
        case .other: return "cat-other"
        }
    }
}

/// 侧栏分类筛选器
enum CaseCategoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case criminal = "刑事"
    case civil = "民事"
    case administrative = "行政"
    case execution = "执行"
    case stateCompensation = "国家赔偿"
    case mediation = "调解"
    case guiding = "指导性"

    var id: String { rawValue }

    func matches(_ doc: CaseDoc) -> Bool {
        switch self {
        case .all: return true
        case .guiding: return doc.isGuiding
        case .execution:
            let c = doc.resolvedCategory
            return c == .execution || c == .executionImpl
        case .criminal: return doc.resolvedCategory == .criminal
        case .civil: return doc.resolvedCategory == .civil
        case .administrative: return doc.resolvedCategory == .administrative
        case .stateCompensation: return doc.resolvedCategory == .stateCompensation
        case .mediation: return doc.resolvedCategory == .mediation
        }
    }
}

/// 案例检索字段范围
enum CaseSearchScope: String, CaseIterable, Identifiable {
    case all = "全部字段"
    case holding = "裁判要旨"
    case causeAndKeywords = "罪名·案由·关键词"
    case statute = "关联法条"
    case titleAndMeta = "标题·案号·法院"

    var id: String { rawValue }
}

/// 案例列表排序方式
enum CaseSortOrder: String, CaseIterable, Identifiable {
    case relevance = "默认排序"
    case entryDateDesc = "最新入库"
    case judgeDateDesc = "最新裁判"

    var id: String { rawValue }
}

/// 文书类型（兼容单篇外部文书导入）
enum DocKind: String, Codable, CaseIterable {
    case judgment = "判决书"
    case ruling = "裁定书"
    case mediation = "调解书"
    case decision = "决定书"
    case referenceCase = "参考案例"
    case guidingCase = "指导性案例"
    case other = "其他"

    static func detect(from raw: String, isCaseLibrary: Bool = false, isGuiding: Bool = false) -> DocKind {
        if isGuiding || raw.contains("指导性案例") { return .guidingCase }
        if isCaseLibrary { return .referenceCase }
        if raw.contains("民事判决书") || raw.contains("刑事判决书") || raw.contains("行政判决书")
            || raw.contains("判决书") || raw.contains("民事判决") || raw.contains("刑事判决") || raw.contains("行政判决") {
            return .judgment
        }
        if raw.contains("裁定书") || raw.contains("民事裁定") || raw.contains("刑事裁定") || raw.contains("执行裁定") {
            return .ruling
        }
        if raw.contains("调解书") { return .mediation }
        if raw.contains("决定书") || raw.contains("赔偿决定") { return .decision }
        return .other
    }
}

/// 段落类型，决定排版与目录归属
enum ParaKind: String, Codable {
    case h1          // 文书标题（民 事 判 决 书）
    case h2          // 一级小标题：裁判要旨 / 基本案情 / 裁判理由…
    case h3          // 二级小标题：（一）……
    case h4          // 三级小标题：1. ……
    case body        // 正文段落
    case meta        // 首部信息（案号、当事人等）
    case signature   // 落款（审判长、日期、书记员）

    var isHeading: Bool {
        switch self {
        case .h1, .h2, .h3, .h4: return true
        default: return false
        }
    }

    var level: Int {
        switch self {
        case .h1: return 1
        case .h2: return 2
        case .h3: return 3
        case .h4: return 4
        default: return 0
        }
    }
}

/// 单个段落
struct Para: Codable, Identifiable, Hashable {
    var id: String { "\(docID)#\(idx)" }
    let docID: String
    let idx: Int
    var kind: ParaKind
    var text: String
    /// 展示用的序号（正文段落从 1 开始连续编号，标题不占号）
    var number: Int

    var charCount: Int { text.count }
}

/// 一份入库案例或法律文书
struct CaseDoc: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var filePath: String
    var fileName: String
    var kind: DocKind
    var court: String
    var caseNo: String
    var cause: String        // 案由 / 罪名
    var judgeDate: String    // 裁判日期
    var importedAt: Date
    var charCount: Int
    var pageCount: Int
    /// 文档指纹，用于去重
    var fingerprint: String

    // MARK: 人民法院案例库核心字段
    /// 入库编号，如 2024-11-2-135-004
    var refNo: String = ""
    /// 一级分类：刑事/民事/行政/执行/执行实施/国家赔偿/调解
    var category: String = ""
    /// 二级分类（具体罪名或案由）
    var subCategory: String = ""
    /// 所属地区（省份）
    var region: String = ""
    /// 审理程序：一审/二审/再审/复核…
    var instance: String = ""
    /// 裁判要旨纯文本
    var holding: String = ""
    /// 关键词（逗号分隔）
    var keywords: String = ""
    /// 关联索引原文（含法条与历审案号）
    var relatedIndex: String = ""
    /// 配套官方样张 PDF 路径
    var pdfPath: String = ""
    /// 是否最高人民法院指导性案例
    var isGuiding: Bool = false
    /// 入库日期（如 2025-03-31）
    var entryDate: String = ""

    /// 解析后的准确案件性质
    var resolvedCategory: CaseCategory {
        CaseCategory.resolve(rawCategory: category, caseNo: caseNo, title: title, subCategory: subCategory.isEmpty ? cause : subCategory, keywords: keywords)
    }

    /// 展示用的主分类标签（如 刑事 / 民事 / 行政 / 执行 / 国家赔偿 / 调解）
    var categoryBadge: String {
        let rc = resolvedCategory
        if rc != .other { return rc.rawValue }
        if kind != .other && kind != .referenceCase { return kind.rawValue }
        return "文书"
    }

    /// 二级案由或罪名展示文本
    var displayCause: String {
        if !subCategory.isEmpty { return subCategory }
        if !cause.isEmpty { return cause }
        return ""
    }

    /// 关键词数组
    var keywordList: [String] {
        guard !keywords.isEmpty else { return [] }
        let raw = keywords.components(separatedBy: CharacterSet(charactersIn: ",，、；;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != category && $0 != subCategory }
        var seen = Set<String>()
        return raw.filter { seen.insert($0).inserted }
    }

    /// 关联法条列表
    var lawRefs: [String] {
        CaseLibraryParser.extractLawRefs(relatedIndex)
    }

    /// 历审关联文书行（如 一审：…… / 二审：……）
    var historyLines: [String] {
        CaseLibraryParser.extractHistoryLines(relatedIndex)
    }

    var subtitle: String {
        var parts: [String] = []
        if !refNo.isEmpty { parts.append(refNo) }
        if !caseNo.isEmpty { parts.append(caseNo) }
        if !court.isEmpty { parts.append(court) }
        if !judgeDate.isEmpty { parts.append(judgeDate) }
        return parts.joined(separator: " · ")
    }
}

/// 目录节点
struct TocNode: Codable, Identifiable, Hashable {
    var id: String { "toc-\(idx)" }
    let idx: Int          // 对应段落索引
    let level: Int        // 2,3,4
    let title: String
    let number: Int?      // 段落号
}

// MARK: - 批注

enum AnnotationKind: String, Codable {
    case highlight = "高亮"
    case note = "批注"
    case bookmark = "书签"
}

struct Annotation: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    let docID: String
    let paraIdx: Int
    /// 段落内字符区间（UTF-16 偏移，方便与 JS 对齐）
    var loc: Int
    var len: Int
    var text: String          // 被标注的原文
    var note: String          // 批注内容
    var kind: AnnotationKind
    var color: String         // 黄色 / 绿色 / 蓝色 / 粉色
    var createdAt: Date = Date()
}

// MARK: - 案例级检索结果（一案一卡，绝不把同一篇拆成几十条段落碎片）

struct CaseSearchResult: Identifiable, Hashable {
    var id: String { doc.id }
    let doc: CaseDoc
    /// 命中的核心维度：裁判要旨 / 罪名·案由 / 关键词 / 关联法条 / 标题·案号 / 裁判理由 / 基本案情
    let matchedField: String
    /// 带【关键词】标记的摘要预览
    let snippet: String
    /// 点击后在正文定位的目标段落 idx（nil 表示定位到头部/要旨）
    let targetParaIdx: Int?
    /// 综合得分
    let score: Double
}
