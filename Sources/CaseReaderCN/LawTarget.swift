import Foundation

// MARK: - 外部检索链接
//
// 案例库正文里出现的案号和法条，点击后直接跳到各自的官方库：
//   · 案号 → 中国裁判文书网（wenshu.court.gov.cn）全文检索
//   · 法条 → 国家法律法规数据库（flk.npc.gov.cn）按法规名检索
//
// 两个站的检索页都接受查询参数，因此无需抓取接口，直接把用户带过去最稳。

enum LawTarget {

    /// 案号检索：中国裁判文书网
    /// 该站检索入口对 searchValue 做全字段匹配，案号原样传入即可
    static func wenshu(caseNo: String) -> URL? {
        var comps = URLComponents(string: "https://wenshu.court.gov.cn/website/wenshu/181217BMTKHNT2W0/index.html")
        comps?.queryItems = [
            URLQueryItem(name: "pageId", value: "1"),
            URLQueryItem(name: "s", value: "1"),
            URLQueryItem(name: "c", value: "1"),
            URLQueryItem(name: "sorttype", value: "1"),
            URLQueryItem(name: "searchValue", value: caseNo),
        ]
        return comps?.url
    }

    /// 法规主页：国家法律法规数据库
    /// name 为「中华人民共和国民法典」这类全称
    static func flk(lawName: String) -> URL? {
        var comps = URLComponents(string: "https://flk.npc.gov.cn/index")
        comps?.queryItems = [URLQueryItem(name: "keyword", value: lawName)]
        return comps?.url
    }

    /// 法规检索页（带关键词，进入后即列出该法）
    static func flkSearch(lawName: String) -> URL? {
        var comps = URLComponents(string: "https://flk.npc.gov.cn/index")
        comps?.queryItems = [
            URLQueryItem(name: "type", value: ""),
            URLQueryItem(name: "searchType", value: "title;vague"),
            URLQueryItem(name: "keyword", value: lawName),
        ]
        return comps?.url
    }

    /// 把「《中华人民共和国民法典》第1208条」拆成 (法典名, 条文号)
    static func splitLawRef(_ ref: String) -> (law: String, article: String)? {
        guard let r = ref.range(of: "》") else { return nil }
        let law = String(ref[ref.startIndex...r.lowerBound])       // 含 》
        let rest = String(ref[r.upperBound...])
        guard rest.hasPrefix("第") else { return nil }
        return (law, rest)
    }

    /// 法条跳转：优先精确到法规，再在库内定位条文
    static func openLawRef(_ ref: String) -> URL? {
        guard let (law, _) = splitLawRef(ref) else { return nil }
        let name = law.replacingOccurrences(of: "《", with: "").replacingOccurrences(of: "》", with: "")
        return flkSearch(lawName: name)
    }
}
