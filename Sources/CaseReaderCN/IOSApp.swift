#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - iOS & iPadOS 原生应用入口

enum IOSImportTypes {
    static var allowed: [UTType] {
        var types: [UTType] = [.pdf, .plainText, .text]
        if let docx = UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") {
            types.append(docx)
        }
        if let md = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md") {
            types.append(md)
        }
        return types
    }
}

@main
struct CaseReaderIOSApp: App {
    @StateObject private var app = AppState.shared

    var body: some Scene {
        WindowGroup {
            IOSRootView()
                .environmentObject(app)
                .preferredColorScheme(app.settings.preferredColorScheme)
                .onOpenURL { url in
                    app.importSecurityScopedURLs([url])
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入法律文书…") {
                    app.pickFiles()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandMenu("检索与阅读") {
                Button("检索全库案例") {
                    app.showSidebar = true
                    app.focusCaseSearchTrigger += 1
                    app.compactPopToLibraryTrigger += 1
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Button("北大法宝 MCP 全文检索…") {
                    app.openPKUSheet(initialQuery: app.caseQuery)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("在当前案例内查找") {
                    app.openFindBar()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("查找下一个") { app.findNext() }
                    .keyboardShortcut("g", modifiers: .command)

                Button("查找上一个") { app.findPrev() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])

                Divider()

                Button("放大字号") {
                    app.settings.size = min(30, app.settings.size + 1)
                    app.pushSettings()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("缩小字号") {
                    app.settings.size = max(12, app.settings.size - 1)
                    app.pushSettings()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("设置…") {
                    app.showSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
#endif
