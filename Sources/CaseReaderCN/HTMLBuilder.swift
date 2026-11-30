import Foundation

// MARK: - 案例纸面排版构建器（借鉴 Case Viewer 判例汇编版式）

enum HTMLBuilder {

    static func render(doc: CaseDoc, paras: [Para]) -> (html: String, toc: [TocNode], citeCount: Int) {
        var html = ""
        var toc: [TocNode] = []
        var citeCount = 0

        // 先收集一级小标题用于页首快捷跳转栏（对应 Case Viewer 的 Skip to Opinions）
        let majorHeadings = paras.filter { $0.kind == .h2 }

        // MARK: 1. 判例汇编式庄重居中页眉
        html += "<header class=\"reporter-head\">"

        // 顶部文号 / 入库编号行
        html += "<div class=\"reporter-eyebrow\">"
        if doc.isGuiding {
            html += "<span class=\"badge-guiding\">最高人民法院指导性案例</span>"
        } else if !doc.refNo.isEmpty {
            html += "<span class=\"badge-source\">人民法院案例库 · 参考案例</span>"
        } else {
            html += "<span class=\"badge-source\">司法裁判文书</span>"
        }
        if !doc.refNo.isEmpty {
            html += "<span class=\"eyebrow-dot\">·</span><span class=\"ref-code\">入库编号 \(CiteRenderer.escape(doc.refNo))</span>"
        }
        html += "</div>"

        // 法院汇编横幅
        if !doc.refNo.isEmpty {
            html += "<div class=\"reporter-banner\">人 民 法 院 案 例 库</div>"
        } else if !doc.court.isEmpty {
            html += "<div class=\"reporter-banner\">\(CiteRenderer.escape(doc.court))</div>"
        }

        // 分类 + 案由/罪名 居中标识线
        html += "<div class=\"reporter-taxonomy\">"
        html += "<span class=\"cat-badge \(doc.resolvedCategory.cssClass)\">\(CiteRenderer.escape(doc.categoryBadge))</span>"
        if !doc.displayCause.isEmpty {
            html += "<span class=\"cause-label\">\(CiteRenderer.escape(doc.displayCause))</span>"
        }
        if !doc.instance.isEmpty {
            html += "<span class=\"tax-sep\">·</span><span class=\"tax-meta\">\(CiteRenderer.escape(doc.instance))</span>"
        }
        if !doc.region.isEmpty {
            html += "<span class=\"tax-sep\">·</span><span class=\"tax-meta\">\(CiteRenderer.escape(doc.region))</span>"
        }
        html += "</div>"

        // 案例标题（支持主副标题分行平衡排版）
        let (mainTitle, subTitle) = splitTitle(doc.title)
        html += "<h1 class=\"doc-title\">\(CiteRenderer.escape(mainTitle))</h1>"
        if let subTitle, !subTitle.isEmpty {
            html += "<p class=\"doc-subtitle\">——\(CiteRenderer.escape(subTitle))</p>"
        }

        // 审理法院 · 案号 · 裁判日期 居中信息表（对齐 Case Viewer 的 Docket & Date 行）
        var docketItems: [String] = []
        if !doc.court.isEmpty {
            docketItems.append("<span>\(CiteRenderer.escape(doc.court))</span>")
        }
        if !doc.caseNo.isEmpty {
            let (caseNoHTML, c) = CiteRenderer.render(doc.caseNo)
            citeCount += c
            docketItems.append("<span class=\"docket-no\">\(caseNoHTML)</span>")
        }
        if !doc.judgeDate.isEmpty {
            docketItems.append("<span>裁判日期 \(CiteRenderer.escape(doc.judgeDate))</span>")
        } else if !doc.entryDate.isEmpty {
            docketItems.append("<span>入库日期 \(CiteRenderer.escape(doc.entryDate))</span>")
        }
        if !docketItems.isEmpty {
            html += "<div class=\"docket-line\">" + docketItems.joined(separator: "<span class=\"docket-sep\">·</span>") + "</div>"
        }

        // 快捷章节跳转按钮栏（Case Viewer 的 Jump Link 风格）
        if majorHeadings.count >= 2 {
            html += "<nav class=\"jump-bar\" aria-label=\"章节跳转\">"
            for h in majorHeadings {
                html += "<button class=\"jump-btn\" data-goto=\"\(h.idx)\">\(CiteRenderer.escape(h.text))</button>"
            }
            html += "</nav>"
        }

        html += "</header>"

        // MARK: 2. 正文各节渲染（裁判要旨独立成卡片、关联索引结构化尾注）
        var currentSection = ""
        var inBox: String? = nil // "syllabus" or "related"

        func closeOpenBoxIfNeeded() {
            guard let box = inBox else { return }
            if box == "syllabus" {
                let kws = doc.keywordList
                if !kws.isEmpty {
                    html += "<div class=\"syllabus-keywords\"><span class=\"kw-label\">关键词</span>"
                    for k in kws {
                        html += "<button class=\"kw-chip\" data-kw=\"\(CiteRenderer.escape(k))\">\(CiteRenderer.escape(k))</button>"
                    }
                    html += "</div>"
                }
                html += "</section>"
            } else if box == "related" {
                html += "</section>"
            }
            inBox = nil
        }

        for p in paras {
            switch p.kind {
            case .h1:
                closeOpenBoxIfNeeded()
                html += "<h1 class=\"doc-kind\" data-idx=\"\(p.idx)\">\(CiteRenderer.escape(p.text))</h1>"
                toc.append(TocNode(idx: p.idx, level: 2, title: p.text, number: nil))

            case .h2:
                closeOpenBoxIfNeeded()
                currentSection = p.text
                toc.append(TocNode(idx: p.idx, level: 2, title: p.text, number: nil))
                if p.text == "裁判要旨" || p.text == "裁决要旨" {
                    inBox = "syllabus"
                    html += "<section class=\"syllabus-box\">"
                    html += "<h2 class=\"sec syllabus-head\" data-idx=\"\(p.idx)\"><span class=\"syllabus-mark\">裁判要旨</span></h2>"
                } else if p.text == "关联索引" {
                    inBox = "related"
                    html += "<section class=\"related-box\">"
                    html += "<h2 class=\"sec related-head\" data-idx=\"\(p.idx)\"><span>关联索引</span></h2>"
                } else {
                    let (body, n) = CiteRenderer.render(p.text)
                    citeCount += n
                    html += "<h2 class=\"sec sec-1\" data-idx=\"\(p.idx)\"><span>\(body)</span></h2>"
                }

            case .h3, .h4:
                let (body, n) = CiteRenderer.render(p.text)
                citeCount += n
                let tag = p.kind == .h3 ? "h3" : "h4"
                let cls = p.kind == .h3 ? "sec sec-2" : "sec sec-3"
                html += "<\(tag) class=\"\(cls)\" data-idx=\"\(p.idx)\">\(body)</\(tag)>"
                toc.append(TocNode(idx: p.idx, level: p.kind.level, title: p.text, number: nil))

            case .meta:
                let (body, n) = CiteRenderer.render(p.text)
                citeCount += n
                html += "<p class=\"meta-line\" data-idx=\"\(p.idx)\">\(body)</p>"

            case .signature:
                let (body, n) = CiteRenderer.render(p.text)
                citeCount += n
                html += "<p class=\"sig-line\" data-idx=\"\(p.idx)\">\(body)</p>"

            case .body:
                let (body, n) = CiteRenderer.render(p.text)
                citeCount += n
                let isSyllabus = (inBox == "syllabus")
                let isRelated = (inBox == "related")
                let noIndent = isSyllabus || isRelated || isCenteredOrListLine(p.text)
                var classes = ["para"]
                if noIndent { classes.append("no-indent") }
                if isSyllabus { classes.append("syllabus-para") }
                if isRelated { classes.append("related-para") }
                html += "<p class=\"\(classes.joined(separator: " "))\" data-idx=\"\(p.idx)\" data-number=\"\(p.number)\">"
                html += "<span class=\"pnum\">\(p.number)</span>"
                if isRelated {
                    html += formatRelatedLine(body, raw: p.text)
                } else {
                    html += body
                }
                html += "</p>"
                _ = currentSection
            }
        }
        closeOpenBoxIfNeeded()

        var finalToc = toc
        if finalToc.count <= 1 {
            finalToc = ParagraphSplitter.buildTOC(paras: paras)
        }
        return (html, finalToc, citeCount)
    }

    private static func splitTitle(_ raw: String) -> (String, String?) {
        for sep in ["——", "──", "—"] {
            if let r = raw.range(of: sep), sep.count >= 2 {
                let main = String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                let sub = String(raw[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !main.isEmpty && !sub.isEmpty { return (main, sub) }
            }
        }
        return (raw, nil)
    }

    private static func formatRelatedLine(_ renderedHTML: String, raw: String) -> String {
        for label in ["一审：", "二审：", "再审：", "重审：", "复核：", "执行：", "原审：", "提审："] {
            if raw.hasPrefix(label), renderedHTML.hasPrefix(label) {
                let tag = String(label.dropLast())
                let rest = String(renderedHTML.dropFirst(label.count))
                return "<span class=\"inst-tag\">\(tag)</span>\(rest)"
            }
        }
        if raw.hasPrefix("《") {
            return "<span class=\"inst-tag statute-tag\">法条</span>" + renderedHTML
        }
        return renderedHTML
    }

    static func isCenteredOrListLine(_ t: String) -> Bool {
        if t.hasPrefix("判决如下") || t.hasPrefix("裁定如下") { return true }
        if t.range(of: #"^[（(]?[0-9一二三四五六七八九十]{1,3}[）)、.．]"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    static func keywordCount(_ paras: [Para], keyword: String) -> Int {
        guard !keyword.isEmpty else { return 0 }
        return paras.reduce(0) { $0 + $1.text.components(separatedBy: keyword).count - 1 }
    }
}
