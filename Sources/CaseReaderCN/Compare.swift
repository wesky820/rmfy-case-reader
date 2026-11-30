import SwiftUI
import Combine
import WebKit

// MARK: - 对照阅读

@MainActor
final class CompareState: ObservableObject {
    @Published var rightDocID: String?
    @Published var linked: Bool = true

    weak var rightWebView: WKWebView?
}

#if os(macOS)
struct CompareReaderView: NSViewRepresentable {
    @ObservedObject var app: AppState
    @ObservedObject var compare: CompareState

    func makeCoordinator() -> CompareCoordinator {
        CompareCoordinator(app: app, compare: compare)
    }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "bridge")
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = context.coordinator
        wv.allowsMagnification = true
        compare.rightWebView = wv
        context.coordinator.webView = wv

        let index = ReaderWebAssets.webDir.appendingPathComponent("reader.html")
        wv.loadFileURL(index, allowingReadAccessTo: ReaderWebAssets.webDir)
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#elseif os(iOS)
struct CompareReaderView: UIViewRepresentable {
    @ObservedObject var app: AppState
    @ObservedObject var compare: CompareState

    func makeCoordinator() -> CompareCoordinator {
        CompareCoordinator(app: app, compare: compare)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "bridge")
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.navigationDelegate = context.coordinator
        compare.rightWebView = wv
        context.coordinator.webView = wv

        let index = ReaderWebAssets.webDir.appendingPathComponent("reader.html")
        wv.loadFileURL(index, allowingReadAccessTo: ReaderWebAssets.webDir)
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif

final class CompareCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    unowned var app: AppState
    unowned var compare: CompareState
    weak var webView: WKWebView?
    private var ready = false
    private var lastPushedDoc: String?

    init(app: AppState, compare: CompareState) {
        self.app = app
        self.compare = compare
        super.init()
        NotificationCenter.default.addObserver(forName: .caseReaderPushCompare,
                                               object: nil, queue: .main) { [weak self] note in
            guard let self, let id = note.object as? String else { return }
            Task { @MainActor in self.push(docID: id) }
        }
    }

    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "ready", "loaded":
            ready = true
            if let id = compare.rightDocID { push(docID: id) }
        case "activePara":
            guard compare.linked else { return }
            if let idx = body["idx"] as? Int {
                app.js("CR.gotoParaIdx(\(idx), false);")
            }
        default:
            break
        }
    }

    @MainActor
    func push(docID: String) {
        guard ready, let wv = webView else { return }
        guard let doc = app.library.doc(id: docID) else { return }
        if lastPushedDoc == docID { return }
        lastPushedDoc = docID

        let paras = app.library.paras(for: docID)
        let built = HTMLBuilder.render(doc: doc, paras: paras)
        var payload: [String: Any] = [
            "meta": [
                "id": doc.id, "title": doc.title, "caseNo": doc.caseNo,
                "court": doc.court, "cause": doc.displayCause, "kind": doc.kind.rawValue,
                "refNo": doc.refNo, "category": doc.categoryBadge, "subCategory": doc.subCategory,
                "region": doc.region, "instance": doc.instance, "keywords": doc.keywords,
                "holding": doc.holding, "relatedIndex": doc.relatedIndex, "pdfPath": doc.pdfPath,
                "judgeDate": doc.judgeDate, "charCount": doc.charCount, "pageCount": doc.pageCount,
            ],
            "html": built.html,
            "toc": built.toc.map { ["idx": $0.idx, "level": $0.level, "title": $0.title] },
            "settings": app.settings.dict(systemDark: app.systemIsDark),
            "annotations": app.library.annotations(for: docID).map {
                ["id": $0.id, "paraIdx": $0.paraIdx, "loc": $0.loc, "len": $0.len,
                 "text": $0.text, "note": $0.note, "color": $0.color, "kind": $0.kind.rawValue]
            },
        ]
        payload["docID"] = doc.id
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              var json = String(data: data, encoding: .utf8) else { return }
        json = json.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        wv.evaluateJavaScript("CR.setDoc(\(json));", completionHandler: nil)
    }
}
