#if os(macOS)
import SwiftUI
import PDFKit
import AppKit

// MARK: - 案例库官方样张 PDF 预览（辅助对照用，主视图为结构化案例排版）

enum PDFRaster {
    static func render(url: URL, targetWidth: CGFloat, maxPages: Int = 60) -> [CGImage] {
        guard let doc = CGPDFDocument(url as CFURL) else { return [] }
        var out: [CGImage] = []
        let n = min(doc.numberOfPages, maxPages)
        guard n > 0 else { return [] }
        let backingScale: CGFloat = 2.0
        for i in 1...n {
            guard let page = doc.page(at: i) else { continue }
            let box = page.getBoxRect(.mediaBox)
            guard box.width > 1, box.height > 1 else { continue }
            let scale = (targetWidth * backingScale) / box.width
            let w = Int(box.width * scale)
            let h = Int(box.height * scale)
            guard w > 0, h > 0 else { continue }
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { continue }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            ctx.drawPDFPage(page)
            if let img = ctx.makeImage() { out.append(img) }
        }
        return out
    }
}

final class PDFCanvasView: NSView {
    private(set) var pages: [CGImage] = []
    private var pageRects: [CGRect] = []
    private let gap: CGFloat = 20
    private let inset: CGFloat = 28
    private var renderedWidth: CGFloat = 0
    var sourceURL: URL?

    override var isFlipped: Bool { true }

    func load(url: URL) {
        sourceURL = url
        pages = []
        relayoutPages()
        DispatchQueue.main.async {
            self.enclosingScrollView?.contentView.scroll(to: .zero)
            if let clip = self.enclosingScrollView?.contentView {
                self.enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
    }

    private func relayoutPages() {
        guard let url = sourceURL, bounds.width > 1 else { return }
        let maxSheetWidth: CGFloat = 820
        let usable = min(maxSheetWidth, max(bounds.width - inset * 2, 120))
        let leftX = max(inset, (bounds.width - usable) / 2)
        if abs(usable - renderedWidth) > 24 || pages.isEmpty {
            renderedWidth = usable
            pages = PDFRaster.render(url: url, targetWidth: usable)
        }
        var y = inset
        var rects: [CGRect] = []
        for img in pages {
            let h = usable * CGFloat(img.height) / CGFloat(max(img.width, 1))
            rects.append(CGRect(x: leftX, y: y, width: usable, height: h))
            y += h + gap
        }
        pageRects = rects
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let h = (pageRects.last?.maxY ?? 0) + inset
        return NSSize(width: NSView.noIntrinsicMetric, height: max(h, 200))
    }

    override func layout() {
        super.layout()
        relayoutPages()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for (i, r) in pageRects.enumerated() where r.intersects(dirtyRect) {
            guard i < pages.count else { continue }
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 12,
                          color: NSColor.black.withAlphaComponent(0.10).cgColor)
            NSColor.white.setFill()
            r.fill()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.translateBy(x: r.minX, y: r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(pages[i], in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
            ctx.restoreGState()

            NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
            let path = NSBezierPath(rect: r)
            path.lineWidth = 1
            path.stroke()
        }
    }
}

struct CasePDFView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.windowBackgroundColor

        let canvas = PDFCanvasView()
        canvas.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = canvas
        context.coordinator.canvas = canvas

        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])
        DispatchQueue.main.async { canvas.load(url: url) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let canvas = context.coordinator.canvas else { return }
        if canvas.sourceURL != url {
            DispatchQueue.main.async { canvas.load(url: url) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        weak var canvas: PDFCanvasView?
    }
}

struct ReaderSurface: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if app.showPDF, let p = app.currentPDFURL {
                CasePDFView(url: p)
                    .id("pdf-\(p.path)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ReaderWebView(app: app)
                if app.currentDocID == nil {
                    EmptyStateView()
                }
            }

            if app.showFindBar && !app.showPDF {
                InDocFindBar()
                    .padding(.top, 10)
                    .padding(.trailing, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 精排正文 / 官方样张切换器
struct SourceToggle: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        HStack(spacing: 1) {
            seg("精排", on: !app.showPDF) { app.showPDF = false }
            seg("样张", on: app.showPDF) { app.togglePDF() }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .opacity(app.currentPDFURL == nil && !app.showPDF ? 0.45 : 1)
        .help(app.currentPDFURL == nil ? "本篇没有配套样张 PDF" : "切换结构化精排案例 / 官方样张 PDF")
    }

    private func seg(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: on ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(on ? Color(nsColor: .controlBackgroundColor) : .clear,
                            in: RoundedRectangle(cornerRadius: 4.5))
                .foregroundStyle(on ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}
#endif
