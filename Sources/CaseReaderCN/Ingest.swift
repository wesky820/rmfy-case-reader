import Foundation
import PDFKit
import CryptoKit
import zlib

// MARK: - 文书解析：把各种格式的文件变成「段落序列」

struct IngestResult {
    var doc: CaseDoc
    var paras: [Para]
    var toc: [TocNode]
}

enum IngestError: LocalizedError {
    case unsupported(String)
    case empty(String)
    case unreadable(String, String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let ext):
            if ext.count > 12 || ext.contains(" ") { return ext }
            return "暂不支持的格式：.\(ext)（支持 PDF / DOCX / TXT / MD）"
        case .empty(let name): return "《\(name)》没有抽取到正文，可能是扫描件（图片型 PDF），需要 OCR。"
        case .unreadable(let name, let msg): return "《\(name)》读取失败：\(msg)"
        }
    }
}

enum Ingest {

    static let supportedExtensions: Set<String> = ["pdf", "docx", "doc", "txt", "md", "markdown", "rtf", "text"]

    // MARK: 入口

    static func load(url: URL) throws -> IngestResult {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw IngestError.unsupported(ext)
        }
        let raw: String
        var pageCount = 0
        do {
            switch ext {
            case "pdf":
                let (text, pages) = try extractPDF(url)
                raw = text
                pageCount = pages
            case "docx":
                raw = try extractDOCX(url)
            case "doc":
                raw = try extractDOC(url)
            case "rtf":
                raw = try extractPlainViaTextutil(url)
            case "md", "markdown":
                let text = try String(contentsOf: url, encoding: .utf8)
                raw = MarkdownText.plain(text)
            default:
                raw = try String(contentsOf: url, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty { throw IngestError.empty(url.lastPathComponent) }
            }
        } catch let e as IngestError {
            throw e
        } catch {
            throw IngestError.unreadable(url.lastPathComponent, error.localizedDescription)
        }

        let cleaned = TextCleaner.normalize(raw)
        if let dump = ProcessInfo.processInfo.environment["CR_RAW_OUT"] {
            try? cleaned.write(toFile: dump, atomically: true, encoding: .utf8)
        }
        guard cleaned.count > 40 else {
            throw IngestError.empty(url.lastPathComponent)
        }

        // 若是人民法院案例库格式的 TXT，直接走案例库结构化解析，保留完整分类与要旨
        if CaseLibraryParser.looksLikeCaseLibrary(raw) {
            let parsed = CaseLibraryParser.parse(raw)
            if !parsed.title.isEmpty {
                let seed = parsed.refNo.isEmpty ? "title:\(parsed.title)" : "ref:\(parsed.refNo)"
                let docID = CaseLibraryImporter.stableID(for: seed)
                var paras: [Para] = []
                var num = 0
                for (i, item) in parsed.paragraphs.enumerated() {
                    if item.kind == .body { num += 1 }
                    paras.append(Para(docID: docID, idx: i, kind: item.kind, text: item.text,
                                      number: item.kind == .body ? num : 0))
                }
                let charCount = paras.reduce(0) { $0 + ($1.kind == .body ? $1.text.count : 0) }
                let dir = url.deletingLastPathComponent()
                let pdfCandidate = dir.deletingLastPathComponent()
                    .appendingPathComponent(dir.lastPathComponent + "_pdf")
                    .appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".pdf")
                let pdfPath = FileManager.default.fileExists(atPath: pdfCandidate.path) ? pdfCandidate.path : ""
                let doc = CaseDoc(
                    id: docID,
                    title: parsed.title,
                    filePath: url.path,
                    fileName: url.lastPathComponent,
                    kind: DocKind.detect(from: parsed.title, isCaseLibrary: true, isGuiding: parsed.isGuiding),
                    court: parsed.court,
                    caseNo: parsed.caseNo,
                    cause: parsed.subCategory,
                    judgeDate: parsed.judgeDate,
                    importedAt: Date(),
                    charCount: charCount,
                    pageCount: 0,
                    fingerprint: "\(seed)#\(charCount)",
                    refNo: parsed.refNo,
                    category: parsed.category,
                    subCategory: parsed.subCategory,
                    region: parsed.region,
                    instance: parsed.instance,
                    holding: parsed.holding,
                    keywords: parsed.keywords,
                    relatedIndex: parsed.relatedIndex,
                    pdfPath: pdfPath,
                    isGuiding: parsed.isGuiding,
                    entryDate: parsed.entryDate
                )
                let toc = ParagraphSplitter.buildTOC(paras: paras)
                return IngestResult(doc: doc, paras: paras, toc: toc)
            }
        }

        let docID = stableID(for: url, fingerprint: fingerprint(cleaned))
        var blocks = ParagraphSplitter.split(cleaned)
        guard !blocks.isEmpty else { throw IngestError.empty(url.lastPathComponent) }

        // 头部信息（法院 / 文书种类 / 案号）单独抽出来放页眉，不占正文段落
        let header = MetaExtractor.consumeHeader(&blocks, fileName: url.deletingPathExtension().lastPathComponent)

        var paras: [Para] = []
        var number = 0
        for (i, b) in blocks.enumerated() {
            if b.kind == .body {
                number += 1
            }
            paras.append(Para(docID: docID, idx: i, kind: b.kind, text: b.text,
                              number: b.kind == .body ? number : 0))
        }

        let title = header.title.isEmpty
            ? MetaExtractor.title(blocks: blocks, fileName: url.deletingPathExtension().lastPathComponent)
            : header.title
        let court = header.court.isEmpty ? MetaExtractor.court(blocks: blocks) : header.court
        let caseNo = header.caseNo.isEmpty ? MetaExtractor.caseNo(blocks: blocks) : header.caseNo
        let cause = header.cause.isEmpty ? MetaExtractor.cause(blocks: blocks) : header.cause
        let date = header.date.isEmpty ? MetaExtractor.judgeDate(blocks: blocks) : header.date
        let kind = DocKind.detect(from: title + " " + header.docType + " " + cleaned.prefix(400))
        let inferredCat = CaseCategory.resolve(rawCategory: "", caseNo: caseNo, title: title + " " + header.docType, subCategory: cause)

        let doc = CaseDoc(
            id: docID,
            title: title,
            filePath: url.path,
            fileName: url.lastPathComponent,
            kind: kind,
            court: court,
            caseNo: caseNo,
            cause: cause,
            judgeDate: date,
            importedAt: Date(),
            charCount: cleaned.count,
            pageCount: pageCount,
            fingerprint: fingerprint(cleaned),
            category: inferredCat == .other ? "" : inferredCat.rawValue,
            subCategory: cause
        )

        let toc = ParagraphSplitter.buildTOC(paras: paras)
        return IngestResult(doc: doc, paras: paras, toc: toc)
    }

    // MARK: 各格式抽取

    /// 用行首的水平位置还原段落缩进：中文裁判文书每段首行缩进 2 字，
    /// 而纯文本抽取会丢掉这个信号——它却是判断段落的唯一可靠依据。
    private static func extractPDF(_ url: URL) throws -> (String, Int) {
        guard let pdf = PDFDocument(url: url) else {
            throw IngestError.unreadable(url.lastPathComponent, "无法打开 PDF")
        }
        var out = ""
        struct Line { let range: NSRange; let text: String; let x: CGFloat; let h: CGFloat }
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i), let text = page.string else { continue }
            let ns = text as NSString
            if ns.length == 0 { continue }

            var lines: [Line] = []
            var start = 0
            while start <= ns.length {
                var end = ns.length
                let sub = NSRange(location: start, length: ns.length - start)
                let nl = ns.range(of: "\n", options: [], range: sub).location
                if nl != NSNotFound { end = nl }
                let raw = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty,
                   let sel = page.selection(for: NSRange(location: start, length: max(0, end - start))) {
                    let b = sel.bounds(for: page)
                    if b.height > 0, b.width > 0 {
                        lines.append(Line(range: NSRange(location: start, length: max(0, end - start)),
                                          text: trimmed, x: b.minX, h: b.height))
                    }
                } else if trimmed.isEmpty {
                    out += "\n"
                }
                if end >= ns.length { break }
                start = end + 1
            }
            if lines.isEmpty { out += "\u{000C}"; continue }
            let leftEdge = lines.map(\.x).min() ?? 0
            let heights = lines.map(\.h).sorted()
            let bodyHeight = heights[heights.count / 2]
            let threshold = max(1.5, bodyHeight * 0.62)
            for l in lines {
                let indented = (l.x - leftEdge) > threshold && l.text.count > 1
                out += (indented ? "\u{3000}\u{3000}" : "") + l.text + "\n"
            }
            out += "\u{000C}"
        }
        return (out, pdf.pageCount)
    }

    private static func extractDOCX(_ url: URL) throws -> String {
        // 直接从 DOCX (ZIP) 归档提取 word/document.xml 并走自定义段落解析，跨平台支持 macOS 与 iOS
        if let xmlData = DocxArchive.extractEntry(from: url, entryPath: "word/document.xml"), !xmlData.isEmpty {
            let parsed = DocxXML.text(from: xmlData)
            if !parsed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return parsed
            }
        }
        #if os(macOS)
        return try extractPlainViaTextutil(url)
        #else
        throw IngestError.unreadable(url.lastPathComponent, "无法解析 DOCX 文档内容")
        #endif
    }

    private static func extractDOC(_ url: URL) throws -> String {
        #if os(macOS)
        return try extractPlainViaTextutil(url)
        #else
        throw IngestError.unsupported("iOS 暂不支持旧版 .doc/.rtf，请使用 PDF / DOCX / TXT / MD")
        #endif
    }

    private static func extractPlainViaTextutil(_ url: URL) throws -> String {
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        p.arguments = ["-convert", "txt", "-stdout", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let s = String(data: data, encoding: .utf8), !s.isEmpty else {
            throw IngestError.unreadable(url.lastPathComponent, "textutil 转换失败")
        }
        return s
        #else
        throw IngestError.unsupported("iOS 暂不支持旧版 .doc/.rtf，请使用 PDF / DOCX / TXT / MD")
        #endif
    }

    private static func fingerprint(_ s: String) -> String {
        let d = SHA256.hash(data: Data(s.prefix(200_000).utf8))
        return d.compactMap { String(format: "%02x", $0) }.joined()
    }

    private static func stableID(for url: URL, fingerprint: String) -> String {
        let d = SHA256.hash(data: Data((url.path + fingerprint).utf8))
        return d.compactMap { String(format: "%02x", $0) }.prefix(16).reduce("") { $0 + String($1) }
    }
}

// MARK: - docx 的 ZIP 解包与 XML 文本抽取（纯 Swift + zlib，无外部进程依赖）

enum DocxArchive {
    static func extractEntry(from url: URL, entryPath: String) -> Data? {
        guard let archive = try? Data(contentsOf: url), archive.count >= 22 else { return nil }
        return archive.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Data? in
            func u16(_ off: Int) -> UInt16 {
                UInt16(buf[off]) | (UInt16(buf[off + 1]) << 8)
            }
            func u32(_ off: Int) -> UInt32 {
                UInt32(buf[off])
                    | (UInt32(buf[off + 1]) << 8)
                    | (UInt32(buf[off + 2]) << 16)
                    | (UInt32(buf[off + 3]) << 24)
            }

            let minSearch = max(0, buf.count - 65_558)
            var eocdOffset: Int?
            var cursor = buf.count - 22
            while cursor >= minSearch {
                if buf[cursor] == 0x50 && buf[cursor + 1] == 0x4b && buf[cursor + 2] == 0x05 && buf[cursor + 3] == 0x06 {
                    eocdOffset = cursor
                    break
                }
                cursor -= 1
            }
            guard let eocd = eocdOffset else { return nil }

            let totalEntries = Int(u16(eocd + 10))
            let cdOffset = Int(u32(eocd + 16))
            guard cdOffset >= 0 && cdOffset < buf.count else { return nil }

            var pos = cdOffset
            for _ in 0..<totalEntries {
                guard pos + 46 <= buf.count else { break }
                guard buf[pos] == 0x50 && buf[pos + 1] == 0x4b && buf[pos + 2] == 0x01 && buf[pos + 3] == 0x02 else {
                    break
                }
                let method = u16(pos + 10)
                let compSize = Int(u32(pos + 20))
                let uncompSize = Int(u32(pos + 24))
                let nameLen = Int(u16(pos + 28))
                let extraLen = Int(u16(pos + 30))
                let commentLen = Int(u16(pos + 32))
                let localHeaderOffset = Int(u32(pos + 42))

                let nameStart = pos + 46
                let nextPos = nameStart + nameLen + extraLen + commentLen
                guard nameStart + nameLen <= buf.count else { break }

                let nameData = archive.subdata(in: nameStart..<(nameStart + nameLen))
                if let name = String(data: nameData, encoding: .utf8), name == entryPath {
                    guard localHeaderOffset >= 0, localHeaderOffset + 30 <= buf.count,
                          buf[localHeaderOffset] == 0x50,
                          buf[localHeaderOffset + 1] == 0x4b,
                          buf[localHeaderOffset + 2] == 0x03,
                          buf[localHeaderOffset + 3] == 0x04 else { return nil }
                    let lNameLen = Int(u16(localHeaderOffset + 26))
                    let lExtraLen = Int(u16(localHeaderOffset + 28))
                    let dataStart = localHeaderOffset + 30 + lNameLen + lExtraLen
                    guard compSize >= 0, dataStart >= 0, dataStart + compSize <= archive.count else { return nil }
                    let compressedSlice = archive.subdata(in: dataStart..<(dataStart + compSize))
                    if method == 0 {
                        return compressedSlice
                    } else if method == 8 {
                        return inflateRawDeflate(compressedSlice, uncompressedHint: uncompSize)
                    } else {
                        return nil
                    }
                }
                pos = nextPos
            }
            return nil
        }
    }

    private static func inflateRawDeflate(_ compressed: Data, uncompressedHint: Int) -> Data? {
        guard !compressed.isEmpty else { return Data() }
        return compressed.withUnsafeBytes { (rawIn: UnsafeRawBufferPointer) -> Data? in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return nil }
            var stream = z_stream()
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
            stream.avail_in = uInt(compressed.count)

            let initCode = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard initCode == Z_OK else { return nil }
            defer { _ = inflateEnd(&stream) }

            var out = Data()
            if uncompressedHint > 0 && uncompressedHint < 64 * 1024 * 1024 {
                out.reserveCapacity(uncompressedHint)
            }

            let chunkSize = 65_536
            var chunk = [UInt8](repeating: 0, count: chunkSize)
            var status: Int32 = Z_OK

            repeat {
                let produced: Int = chunk.withUnsafeMutableBytes { rawOut in
                    guard let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress else {
                        status = Z_MEM_ERROR
                        return 0
                    }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    out.append(chunk, count: produced)
                }
            } while status == Z_OK

            guard status == Z_STREAM_END else { return nil }
            return out
        }
    }
}

enum DocxXML {
    static func text(from data: Data) -> String {
        guard var xml = String(data: data, encoding: .utf8) else { return "" }
        // 统一段落标签，兼容 <w:p> 无属性写法
        xml = xml.replacingOccurrences(of: "<w:p>", with: "<w:p ")
        // 制表与换行
        xml = xml.replacingOccurrences(of: "<w:tab/>", with: " ")
        xml = xml.replacingOccurrences(of: "<w:br/>", with: "\n")
        xml = xml.replacingOccurrences(of: "<w:cr/>", with: "\n")

        var out: [String] = []
        let paraSplit = xml.components(separatedBy: "<w:p ")
        for (i, chunk) in paraSplit.enumerated() {
            if i == 0 { continue }
            var body = chunk
            if let r = body.range(of: "</w:p>") { body = String(body[..<r.lowerBound]) }
            // 取所有 <w:t ...>内容</w:t>
            var text = ""
            if let re = try? NSRegularExpression(pattern: "<w:t[^>]*>([^<]*)</w:t>", options: []) {
                let ns = body as NSString
                re.enumerateMatches(in: body, options: [], range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                    guard let m else { return }
                    text += decodeEntities(ns.substring(with: m.range(at: 1)))
                }
            }
            out.append(text)
        }
        return out.joined(separator: "\n")
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

// MARK: - Markdown 清洗

enum MarkdownText {
    /// 去 Markdown 语法噪音，保留可读文本：图片链接丢弃、链接保留文字、标题/引用/强调符号剥掉
    static func plain(_ md: String) -> String {
        var s = md
        s = s.replacingOccurrences(of: "\r\n", with: "\n")
        // 代码块围栏
        s = TextCleaner.replace(s, #"(?m)^```[a-zA-Z]*\s*$"#, with: "")
        // 图片
        s = TextCleaner.replace(s, #"!\[[^\]]*\]\([^)]*\)"#, with: "")
        // 链接保留文字
        s = TextCleaner.replace(s, #"\[([^\]]*)\]\([^)]*\)"#, with: "$1")
        // 标题符号
        s = TextCleaner.replace(s, #"(?m)^#{1,6}\s*"#, with: "")
        // 引用、列表符号、分隔线
        s = TextCleaner.replace(s, #"(?m)^>\s?"#, with: "")
        s = TextCleaner.replace(s, #"(?m)^[-*+]\s+"#, with: "")
        s = TextCleaner.replace(s, #"(?m)^([-*_]\s*){3,}$"#, with: "")
        // HTML 标签
        s = TextCleaner.replace(s, #"<[^>]{1,80}>"#, with: "")
        // 强调
        s = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        s = TextCleaner.replace(s, #"(?m)^\s*\|"#, with: "")
        s = s.replacingOccurrences(of: "|---", with: "|")
        return s
    }
}

// MARK: - 文本规范化

enum TextCleaner {

    /// 清理：去 pkulaw 之类的 HYPERLINK 域代码、零宽字符、压缩空白；保留段落缩进的信号
    static func normalize(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Word/RTF 转换器常用 U+2028 作为段分隔
        s = s.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
        s = s.replacingOccurrences(of: #"\\t\s*"_blank""#, with: "", options: .regularExpression)
        // Word 域代码残留： HYPERLINK "url" \t "_blank"   以及 \l "tiao_1"
        if s.contains("HYPERLINK") {
            s = replace(s, #"HYPERLINK\s+"[^"]*"\s*(\\t\s+"[^"]*")?"#, with: "")
            s = replace(s, #"\\l\s+"[^"]*""#, with: "")
            s = replace(s, #"\s*HYPERLINK\s+"[^"]*"(\s*\\t\s*"[^"]*")?"#, with: "")
        }
        // 页标记 \u{000C}
        s = s.replacingOccurrences(of: "\u{000C}", with: "\n")
        // 零宽与不可见字符
        s = replace(s, #"[\u{200B}-\u{200D}\u{FEFF}]"#, with: "")
        s = s.replacingOccurrences(of: "\t", with: " ")
        // 数据库导出壳（北大法宝/威科等）
        s = stripVendorBoilerplate(s)
        // 页脚 / 页码 / 每页重复的页眉
        s = stripRunningFurniture(s)
        // 连续空行
        s = replace(s, #"\n{3,}"#, with: "\n\n")
        // PDF 页码常粘在行首：`- 1 -金山区…`
        s = replace(s, #"(?m)^[ \t]*[-—–－][ \t]*[0-9]{1,3}[ \t]*[-—–－][ \t]*"#, with: "")
        // 中文之间被 PDF 抽出的多余空格
        s = deSpaceCJK(s)
        // 法官员名前混入的排版序号（69程惠炳 / 6 9阮方）
        s = replace(s, #"(审\s*判\s*长|审\s*判\s*员|书\s*记\s*员|法官助理|人民陪审员)\s*[0-9]{1,2}\s*"#, with: "$1")
        // 行尾空白
        s = s.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: #"[ \u{3000}]+$"#, with: "", options: .regularExpression) }
            .joined(separator: "\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 去掉法律数据库导出文件里的元信息表头与网站水印
    static func stripVendorBoilerplate(_ s: String) -> String {
        let junkMarkers = ["北大法宝", "pkulaw.com", "扫描二维码阅读原文", "【法宝引证码】",
                           "下载日期：", "PAGE / NUMPAGES", "PAGE/NUMPAGES", "法宝快讯",
                           "欢迎查看所有产品和服务", "专业提供法律信息", "正式引用法规条文",
                           "原文链接：", "©北大法宝", "北大法律信息网"]
        let metaLabels = ["案由：", "案 号：", "案号：", "审理法官", "文书类型", "公开类型",
                          "审理法院", "审结日期", "案件类型", "审理程序", "权责关键词",
                          "引用法规", "相关法规", "案例评析"]
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines = lines.filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            if junkMarkers.contains(where: { t.contains($0) }) { return false }
            if t == "//" || t == "/" { return false }
            return true
        }
        // 开头若出现两张以上「标签：值」的元信息，视为表头整体丢弃
        var dropUntil = 0
        var metaCount = 0
        for (i, line) in lines.prefix(20).enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if metaLabels.contains(where: { t.contains($0) }) { metaCount += 1; dropUntil = i + 1 }
        }
        if metaCount >= 3 {
            lines.removeFirst(min(dropUntil, lines.count))
        }
        return lines.joined(separator: "\n")
    }

    /// 去掉页码行（- 10 - / 第 10 页 / 10/38）与在多数页面重复出现的短页眉
    static func stripRunningFurniture(_ s: String) -> String {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let pageNoPatterns = [
            #"^\s*[-—–－]?\s*[0-9]{1,4}\s*[-—–－]?\s*$"#,
            #"^\s*第\s*[0-9]{1,4}\s*页(\s*[,，/]?\s*共\s*[0-9]{1,4}\s*页)?\s*$"#,
            #"^\s*[0-9]{1,4}\s*/\s*[0-9]{1,4}\s*$"#,
            #"^\s*[Pp]age\s*[0-9]{1,4}(\s*of\s*[0-9]{1,4})?\s*$"#,
        ]
        var counts: [String: Int] = [:]
        for l in lines {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.count <= 24, !t.isEmpty { counts[t, default: 0] += 1 }
        }
        let threshold = 3
        var out: [String] = []
        for l in lines {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { out.append(l); continue }
            var drop = false
            for p in pageNoPatterns where t.range(of: p, options: .regularExpression) != nil {
                drop = true
                break
            }
            if !drop, t.count <= 24, (counts[t] ?? 0) >= threshold,
               !t.hasPrefix("（") && !t.hasPrefix("(") {
                // 重复出现的短行 = 页眉/水印
                drop = true
            }
            if !drop { out.append(l) }
        }
        return out.joined(separator: "\n")
    }

    /// 删除汉字/数字/汉字之间由 PDF 引入的空格，保留英文单词间空格
    static func deSpaceCJK(_ s: String) -> String {
        let chars = Array(s)
        var out = ""
        out.reserveCapacity(chars.count)
        func isCJK(_ c: Character) -> Bool {
            guard let u = c.unicodeScalars.first else { return false }
            switch u.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3000...0x303F, 0xFF00...0xFFEF: return true
            default: return false
            }
        }
        func isDigit(_ c: Character) -> Bool {
            guard let u = c.unicodeScalars.first else { return false }
            return (0x30...0x39).contains(u.value)
        }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == " " || c == "\u{3000}" {
                // 看前后
                var j = i
                while j < chars.count, chars[j] == " " || chars[j] == "\u{3000}" { j += 1 }
                let prev: Character? = out.last
                let next: Character? = j < chars.count ? chars[j] : nil
                // 行首/行尾的空白是段落缩进信号，原样保留
                if prev == nil || prev == "\n" || next == nil || next == "\n" {
                    out.append(contentsOf: String(chars[i..<j]))
                    i = j
                    continue
                }
                if let prev, let next {
                    if (isCJK(prev) && (isCJK(next) || isDigit(next))) ||
                        (isDigit(prev) && isCJK(next)) {
                        i = j
                        continue
                    }
                }
                out.append(" ")
                i = j
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    static func replace(_ s: String, _ pattern: String, with template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return s }
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return re.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: template)
    }
}

// MARK: - 段落切分与标题识别

struct Block {
    var kind: ParaKind
    var text: String
}

enum ParagraphSplitter {

    private static let h2Patterns = [
        #"^[一二三四五六七八九十百零〇]{1,4}、"#,
        #"^第[一二三四五六七八九十百零〇]{1,4}[编章]"#
    ]
    private static let h3Patterns = [
        #"^[（(][一二三四五六七八九十百零〇]{1,4}[）)]"#
    ]
    private static let h4Patterns = [
        #"^[0-9]{1,2}[.、．](?!\d)"#,
        #"^[（(][0-9]{1,2}[）)](?!\d)"#
    ]
    private static let signaturePatterns = [
        #"^(审\s*判\s*长|审\s*判\s*员|人民陪审员|书\s*记\s*员|法官助理|助理审判员)"#,
        #"^[二〇零一二三四五六七八九十]{2,6}年[〇零一二三四五六七八九十]{1,3}月[〇零一二三四五六七八九十]{1,3}日$"#,
        #"^(本件与原本核对无异|本判决为终审判决|本裁定为终审裁定)"#
    ]
    private static let h1Patterns = [
        #"^[民刑行商知]事(判决书|裁定书|调解书)$"#,
        #"^[民刑行]事(附带民事)?(判决书|裁定书)$"#,
        #"^(民事|刑事|行政|执行)(判决书|裁定书|调解书)$"#
    ]
    private static let metaPatterns = [
        #"^案\s*号[：:]"#, #"^案\s*由[：:]"#,
        #"^[\u4e00-\u9fa5]{2,16}人民法院$"#,
        #"^[（(][0-9〇零一二三四五六七八九十]{4}[）)][^\s，。；]{1,26}号$"#,
        #"^审理(法院|法官|程序|日期)[：:]"#,
        #"^(上诉人|被上诉人|原审原告|原审被告|原审第三人|第三人|原告|被告|申请人|被申请人|再审申请人|被申请人|罪犯|被告人|公诉机关|抗诉机关|自诉人|被害人|案外人|异议人|被执行人|法定代表人|负责人|诉讼代表人|委托(诉讼)?代理人|辩护人)[^，。]{0,8}[：:]"#
    ]

    /// 中文裁判文书里「另起一段」的常见开头
    private static let starterPatterns: [String] = [
        #"^(上诉人|被上诉人|原审原告|原审被告|原审第三人|再申申请人|再审申请人|再审被申请人)[^。]{0,40}(一案|因与|不服|请求|主张)"#,
        #"^上列"#,
        #"^(本院|原审法院|一审法院|二审法院|原审|一审)[^。]{0,12}(认为|查明|经审理)"#,
        #"^经审理查明"#,
        #"^(上诉人|被上诉人|原审原告|原审被告)[^。]{0,20}(上诉请求|答辩|辩称|称)[：:]"#,
        #"^上诉请求"#, #"^答辩"#, #"^再审请求"#,
        #"^综上所述"#, #"^综上"#, #"^据此"#, #"^依照"#, #"^依据"#,
        #"^(判决|裁定)如下"#, #"^如不服本(判决|裁定)"#,
        #"^附[：:]"#, #"^关键词"#, #"^裁判要旨"#, #"^【裁判要旨】"#,
        #"^(一审|二审|原审)?案件受理费"#,
        #"^本(判决|裁定)为终审"#,
        #"^(裁判|审理)(日期|法官)"#,
    ]

    static func isStarter(_ line: String) -> Bool {
        for p in starterPatterns where line.range(of: p, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    static func classify(_ line: String) -> ParaKind {
        let t = line.trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}"))
        if t.isEmpty { return .body }
        let bare = t.replacingOccurrences(of: " ", with: "")
        for p in h1Patterns where bare.range(of: p, options: .regularExpression) != nil { return .h1 }
        for p in metaPatterns where t.range(of: p, options: .regularExpression) != nil { return .meta }
        for p in h2Patterns where t.range(of: p, options: .regularExpression) != nil { return .h2 }
        for p in h3Patterns where t.range(of: p, options: .regularExpression) != nil { return .h3 }
        for p in h4Patterns where t.range(of: p, options: .regularExpression) != nil { return .h4 }
        for p in signaturePatterns where bare.range(of: p, options: .regularExpression) != nil { return .signature }
        return .body
    }

    /// 把规范化后的文本切成块。中文文书段落一般以两个全角空格开头，
    /// 或以上面的标题习惯开头；英文文本以空行分段。
    static func split(_ text: String, mergeContinues: Bool = true) -> [Block] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [Block] = []
        var current = ""
        var currentIsHeading = false

        func flush() {
            let t = current.trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}\n"))
            if !t.isEmpty {
                blocks.append(Block(kind: classify(t), text: t))
            }
            current = ""
        }

        let cjk = isMostlyCJK(text)

        for raw in lines {
            let line = raw
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                flush()
                continue
            }
            let indented = line.hasPrefix("\u{3000}") || line.hasPrefix("  ") || line.hasPrefix("\u{3000}\u{3000}")
            let kind = classify(trimmed)

            if kind != .body || indented || isStarter(trimmed) || currentIsHeading {
                flush()
                current = trimmed
                currentIsHeading = kind.isHeading
            } else {
                // 续行：中文直接拼接；英文补空格，处理断词连字符
                if current.isEmpty {
                    current = trimmed
                } else if cjk {
                    if current.hasSuffix("-") { current.removeLast(); current += trimmed }
                    else { current += trimmed }
                } else {
                    if current.hasSuffix("-") { current.removeLast(); current += trimmed }
                    else { current += " " + trimmed }
                }
            }
        }
        flush()

        if mergeContinues { blocks = mergeUnfinished(blocks) }
        blocks = demoteFalseHeadings(blocks)

        // 兜底：如果整篇只有一块（比如一段到底的文本），按句子长度切
        if blocks.count <= 2 {
            let joined = blocks.map(\.text).joined(separator: "\n")
            if joined.count > 600 {
                blocks = splitLongText(joined)
            }
        }
        return blocks
    }

    /// 合并「上一块还没说完」的片段：OCR/PDF 文本层常在句中硬换段
    static func mergeUnfinished(_ blocks: [Block]) -> [Block] {
        var out: [Block] = []
        let finalPunct = CharacterSet(charactersIn: "。！？；!?;")
        for b in blocks {
            guard var prev = out.last else { out.append(b); continue }
            // 标题、落款、元信息行，以及带结构锚点的段落，不参与合并
            if prev.kind.isHeading || b.kind.isHeading || prev.kind == .signature || b.kind == .signature
                || b.kind == .meta || isStarter(b.text) {
                out.append(b)
                continue
            }
            let p = prev.text.trimmingCharacters(in: .whitespaces)
            let last = p.unicodeScalars.last
            var looksFinal = last.map { finalPunct.contains($0) } ?? false
            // 英文句点视为完结，但「1.」「(2)」这种编号不算
            if last == "." && !(p.range(of: #"[0-9]\.$"#, options: .regularExpression) != nil) {
                looksFinal = true
            }
            if !looksFinal {
                let joiner = (prev.text.hasSuffix("：") || prev.text.hasSuffix(":")) ? "" : ""
                prev.text = prev.text + joiner + b.text
                out[out.count - 1] = prev
            } else {
                out.append(b)
            }
        }
        return out
    }

    /// 正文里的「（一）……」式列举常被误判为标题：过长或以句读结尾的一律降级
    static func demoteFalseHeadings(_ blocks: [Block]) -> [Block] {
        blocks.map { b in
            guard b.kind == .h2 || b.kind == .h3 || b.kind == .h4 else { return b }
            let t = b.text
            var kind = b.kind
            if t.count > 42 { kind = .body }
            let tail = t.suffix(1)
            if kind != .body {
                if tail == "。" || tail == "；" || tail == "，" || tail == "、" || tail == "," || tail == ";" {
                    kind = .body
                }
            }
            // 形如「一、……」但其实是引用条文：含「第…条」且很长
            if kind == .h2 && t.contains("第") && t.contains("条") && t.count > 24 {
                kind = .body
            }
            return kind == b.kind ? b : Block(kind: kind, text: t)
        }
    }

    private static func splitLongText(_ s: String) -> [Block] {
        var out: [Block] = []
        var buf = ""
        for ch in s {
            buf.append(ch)
            if (ch == "。" || ch == "；" || ch == "\n"), buf.count > 260 {
                let t = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(Block(kind: classify(t), text: t)) }
                buf = ""
            }
        }
        let rest = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { out.append(Block(kind: classify(rest), text: rest)) }
        return out
    }

    static func isMostlyCJK(_ s: String) -> Bool {
        var cjk = 0, total = 0
        for u in s.unicodeScalars {
            if u.properties.isWhitespace { continue }
            total += 1
            if (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) { cjk += 1 }
            if total > 200 { break }
        }
        return total > 0 && cjk * 2 > total
    }

    static func buildTOC(paras: [Para]) -> [TocNode] {
        var nodes: [TocNode] = []
        for p in paras where p.kind.isHeading {
            // 标题过长时截断显示
            let title = p.text.count > 60 ? String(p.text.prefix(58)) + "…" : p.text
            nodes.append(TocNode(idx: p.idx, level: p.kind.level, title: title,
                                 number: p.kind == .body ? p.number : nil))
        }
        if nodes.count <= 1 {
            nodes = structureOutline(paras)
        }
        return nodes
    }

    /// 裁判文书没有小标题时，用固定的结构锚点生成目录
    static func structureOutline(_ paras: [Para]) -> [TocNode] {
        struct Anchor { let label: String; let patterns: [String] }
        let anchors: [Anchor] = [
            Anchor(label: "裁判要旨", patterns: ["^裁判要旨", "^关键词", "^【裁判要旨】"]),
            Anchor(label: "当事人", patterns: ["^(上诉人|原审原告|原告|申请人)[（(]?", "^当事人"]),
            Anchor(label: "上诉请求与理由", patterns: ["^(上诉人|申请人)[^。]{0,20}(上诉请求|请求)[：:]", "^上诉请求", "^再审请求"]),
            Anchor(label: "答辩意见", patterns: ["^(被上诉人|被申请人|原审被告|被告)[^。]{0,20}(答辩|辩称)[：:]", "^答辩"]),
            Anchor(label: "一审认定事实", patterns: ["^一审(法院)?(经审理)?(查明|认定)"]),
            Anchor(label: "一审裁判理由", patterns: ["^一审法院认为", "^一审(法院)?裁判理由", "^原审法院认为"]),
            Anchor(label: "本院认为", patterns: ["^本院(经审理)?认为", "^二审法院认为", "^本院经审理认为"]),
            Anchor(label: "裁判主文", patterns: ["^(判决|裁定)如下[：:]?", "^裁判结果"]),
            Anchor(label: "诉讼费用", patterns: ["^(一审|二审)?案件受理费"]),
            Anchor(label: "审判人员", patterns: ["^(审\\s*判\\s*长|审\\s*判\\s*员)"]),
            Anchor(label: "附录：相关法条", patterns: ["^附[：:]?(相关)?(法律|法条|条文)"])
        ]
        var nodes: [TocNode] = []
        for (i, p) in paras.enumerated() {
            guard p.kind == .body || p.kind == .signature || p.kind == .h1 || p.kind == .meta else { continue }
            for a in anchors {
                for pat in a.patterns {
                    if p.text.range(of: pat, options: .regularExpression) != nil {
                        if nodes.contains(where: { $0.title == a.label }) { break }
                        nodes.append(TocNode(idx: i, level: 2, title: a.label,
                                             number: p.number > 0 ? p.number : nil))
                        break
                    }
                }
            }
            if nodes.count >= 12 { break }
        }
        return nodes
    }
}

// MARK: - 元信息抽取

struct HeaderInfo {
    var court = ""
    var docType = ""
    var caseNo = ""
    var cause = ""
    var date = ""
    var title = ""
}

enum MetaExtractor {

    /// 从开头若干块里认出「法院 / 文书种类 / 案号 / 案由 / 日期」，并从正文里移除
    static func consumeHeader(_ blocks: inout [Block], fileName: String) -> HeaderInfo {
        var info = HeaderInfo()
        let typeRegex = #"^([\u4e00-\u9fa5]{0,16}?(人民法院)?)?(民事|刑事|行政|执行|赔偿)(判决书|裁定书|调解书)$"#
        let typeAnywhere = #"(民事|刑事|行政|执行|赔偿)(判决书|裁定书|调解书)"#
        let caseNoRegex = #"[（(]\s*[0-9〇零一二三四五六七八九十]{4}\s*[）)][^\s，。；]{1,26}?号"#
        let courtRegex = #"^[\u4e00-\u9fa5]{2,14}(人民法院|法院)$"#

        var removeIdx = Set<Int>()
        let scanLimit = min(blocks.count, 10)

        for i in 0..<scanLimit {
            let t = blocks[i].text.trimmingCharacters(in: .whitespaces)
            let bare = t.replacingOccurrences(of: " ", with: "")

            if info.caseNo.isEmpty, let r = bare.range(of: caseNoRegex, options: .regularExpression) {
                info.caseNo = String(bare[r])
                // 若这一块除了案号还有别的文字，说明是「民事判决书（2025）…号」这种，记录类型
                if info.docType.isEmpty, let tr = bare.range(of: typeAnywhere, options: .regularExpression) {
                    info.docType = String(bare[tr])
                }
                if bare.count <= info.caseNo.count + info.docType.count + 4 {
                    removeIdx.insert(i)
                    continue
                }
            }
            if info.docType.isEmpty, bare.range(of: typeRegex, options: .regularExpression) != nil {
                info.docType = bare
                removeIdx.insert(i)
                continue
            }
            if info.court.isEmpty, t.count <= 22, bare.range(of: courtRegex, options: .regularExpression) != nil {
                info.court = bare
                removeIdx.insert(i)
                continue
            }
            if info.docType.isEmpty, bare.range(of: typeAnywhere, options: .regularExpression) != nil, bare.count <= 14 {
                if let tr = bare.range(of: typeAnywhere, options: .regularExpression) {
                    info.docType = String(bare[tr])
                    removeIdx.insert(i)
                    continue
                }
            }
            // 案由行（pkulaw 文档常见）
            if info.cause.isEmpty, t.hasPrefix("案由") {
                info.cause = String(t.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
                removeIdx.insert(i)
                continue
            }
            // 连续的元信息行（审理法院/审结日期/审理程序…）交给正文保留为 meta
        }

        if !removeIdx.isEmpty {
            blocks = blocks.enumerated().filter { !removeIdx.contains($0.offset) }.map(\.element)
        }

        // 块首残留的案号 / 文书种类前缀，剥掉（例如「（2025）沪01民终5959号上诉人…」）
        if !info.caseNo.isEmpty || !info.docType.isEmpty {
            for i in 0..<min(blocks.count, 3) {
                var t = blocks[i].text.trimmingCharacters(in: .whitespaces)
                var changed = false
                if !info.caseNo.isEmpty, t.hasPrefix(info.caseNo) {
                    t = String(t.dropFirst(info.caseNo.count)); changed = true
                }
                if !info.docType.isEmpty, t.hasPrefix(info.docType) {
                    t = String(t.dropFirst(info.docType.count)); changed = true
                }
                if changed, t.count > 4 {
                    blocks[i].text = t.trimmingCharacters(in: .whitespaces)
                }
            }
            blocks = blocks.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        }

        // 标题：法院 + 文书种类（可选附加当事人）
        var title = ""
        if !info.court.isEmpty && !info.docType.isEmpty {
            title = info.court + info.docType
        } else if !info.docType.isEmpty {
            title = info.caseNo.isEmpty ? info.docType : info.docType + info.caseNo
        } else if !info.court.isEmpty {
            title = info.court
        }
        // 首段若是与页眉重复的文书标题（「××与××纠纷二审民事判决书」），去掉
        if let first = blocks.first {
            let t = first.text.trimmingCharacters(in: .whitespaces)
            if t.count <= 46,
               t.range(of: #"^(?!.*。).{4,44}(判决书|裁定书|调解书|决定书)$"#, options: .regularExpression) != nil {
                blocks.removeFirst()
            }
        }

        if title.isEmpty { title = fileName }
        info.title = title
        if info.date.isEmpty { info.date = judgeDate(blocks: blocks) }
        return info
    }

    static func title(blocks: [Block], fileName: String) -> String {
        // 优先找 h1
        if let h = blocks.first(where: { $0.kind == .h1 }) {
            let t = h.text.replacingOccurrences(of: " ", with: "")
            if t.count >= 3 { return t }
        }
        // 否则取前几段里最长、且不含「案号」的一行
        for b in blocks.prefix(6) where b.kind != .meta {
            let t = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 4, t.count <= 60, !t.contains("：") {
                return t
            }
        }
        return fileName
    }

    static func court(blocks: [Block]) -> String {
        for b in blocks.prefix(30) {
            let t = b.text
            if t.range(of: #"(最高人民法院|[\u4e00-\u9fa5]{2,12}(人民法院|法院))"#, options: .regularExpression) != nil {
                if let m = t.range(of: #"[\u4e00-\u9fa5]{0,12}(高级|中级|基层)?人民法院"#, options: .regularExpression) {
                    return String(t[m])
                }
                if let m = t.range(of: #"[\u4e00-\u9fa5]{2,12}人民法院"#, options: .regularExpression) {
                    return String(t[m])
                }
            }
        }
        return ""
    }

    static func caseNo(blocks: [Block]) -> String {
        let pattern = #"[（(]\s*[0-9〇零一二三四五六七八九十]{4}\s*[）)][^\s，。；]{1,24}?号"#
        for b in blocks.prefix(40) {
            if let r = b.text.range(of: pattern, options: .regularExpression) {
                return String(b.text[r])
            }
        }
        return ""
    }

    static func cause(blocks: [Block]) -> String {
        for b in blocks.prefix(20) where b.text.hasPrefix("案由") {
            let t = b.text.replacingOccurrences(of: "案由：", with: "")
                .replacingOccurrences(of: "案由:", with: "")
            return t.trimmingCharacters(in: .whitespaces)
        }
        // 从标题里猜：××纠纷
        if let b = blocks.first(where: { $0.kind == .h1 }) {
            if let r = b.text.range(of: #"[\u4e00-\u9fa5]{2,14}纠纷"#, options: .regularExpression) {
                return String(b.text[r])
            }
        }
        return ""
    }

    static func judgeDate(blocks: [Block]) -> String {
        let pattern = #"[二〇零一二三四五六七八九十〇]{2,6}年[〇零一二三四五六七八九十]{1,3}月[〇零一二三四五六七八九十]{1,3}日"#
        var last = ""
        for b in blocks.suffix(20) {
            if let r = b.text.range(of: pattern, options: .regularExpression) {
                last = String(b.text[r])
            }
        }
        if !last.isEmpty { return last }
        let p2 = #"[0-9]{4}[-年.][0-9]{1,2}[-月.][0-9]{1,2}日?"#
        for b in blocks.suffix(20) {
            if let r = b.text.range(of: p2, options: .regularExpression) {
                return String(b.text[r])
            }
        }
        return ""
    }
}
