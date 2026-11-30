import Foundation
import Combine
import Security

// MARK: - 钥匙串

enum Keychain {
    private static let service = "app.casereader.cn"

    static func set(_ value: String, for account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 多服务商通用 AI 协议与预设

enum AIWireProtocol: String, Codable {
    case openAIChat         // OpenAI /v1/chat/completions 及所有兼容网关
    case anthropicMessages  // Anthropic /v1/messages 原生协议
    case geminiNative       // Google Gemini streamGenerateContent 原生协议
}

enum AIProviderPreset: String, CaseIterable, Identifiable, Codable {
    case openaiCompatible = "openai"
    case anthropic = "anthropic"
    case gemini = "gemini"
    case deepseek = "deepseek"
    case moonshot = "moonshot"
    case qwen = "qwen"
    case zhipu = "zhipu"
    case siliconflow = "siliconflow"
    case doubao = "doubao"
    case ollama = "ollama"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openaiCompatible: return "OpenAI / 通用兼容接口（自定义）"
        case .anthropic: return "Anthropic Claude"
        case .gemini: return "Google Gemini"
        case .deepseek: return "DeepSeek（深度求索）"
        case .moonshot: return "Kimi（月之暗面 Moonshot）"
        case .qwen: return "通义千问（阿里云百炼）"
        case .zhipu: return "智谱 GLM"
        case .siliconflow: return "硅基流动 SiliconFlow"
        case .doubao: return "火山方舟 · 豆包"
        case .ollama: return "本地 Ollama / LM Studio（免 Key）"
        }
    }

    var shortName: String {
        switch self {
        case .openaiCompatible: return "OpenAI/兼容"
        case .anthropic: return "Claude"
        case .gemini: return "Gemini"
        case .deepseek: return "DeepSeek"
        case .moonshot: return "Kimi"
        case .qwen: return "通义千问"
        case .zhipu: return "智谱GLM"
        case .siliconflow: return "SiliconFlow"
        case .doubao: return "豆包方舟"
        case .ollama: return "本地模型"
        }
    }

    var wireProtocol: AIWireProtocol {
        switch self {
        case .anthropic: return .anthropicMessages
        default: return .openAIChat
        }
    }

    var requiresAPIKey: Bool {
        self != .ollama
    }

    var defaultBaseURL: String {
        switch self {
        case .openaiCompatible: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .moonshot: return "https://api.moonshot.cn/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .siliconflow: return "https://api.siliconflow.cn/v1"
        case .doubao: return "https://ark.cn-beijing.volces.com/api/v3"
        case .ollama: return "http://127.0.0.1:11434/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .openaiCompatible: return "gpt-4.1"
        case .anthropic: return "claude-sonnet-4-5-20250929"
        case .gemini: return "gemini-2.5-pro"
        case .deepseek: return "deepseek-chat"
        case .moonshot: return "kimi-k2-0711-preview"
        case .qwen: return "qwen-max"
        case .zhipu: return "glm-4.5"
        case .siliconflow: return "deepseek-ai/DeepSeek-V3"
        case .doubao: return "doubao-seed-1-6-250615"
        case .ollama: return "qwen2.5:14b"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .openaiCompatible:
            return ["gpt-4.1", "gpt-4o", "gpt-4.1-mini", "o3-mini", "claude-sonnet-4-5"]
        case .anthropic:
            return ["claude-sonnet-4-5-20250929", "claude-3-7-sonnet-latest", "claude-3-5-haiku-latest"]
        case .gemini:
            return ["gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.5-flash-lite"]
        case .deepseek:
            return ["deepseek-chat", "deepseek-reasoner"]
        case .moonshot:
            return ["kimi-k2-0711-preview", "moonshot-v1-128k", "moonshot-v1-32k"]
        case .qwen:
            return ["qwen-max", "qwen-plus", "qwen-long", "qwq-plus"]
        case .zhipu:
            return ["glm-4.5", "glm-4-plus", "glm-4-long", "glm-4-flash"]
        case .siliconflow:
            return ["deepseek-ai/DeepSeek-V3", "deepseek-ai/DeepSeek-R1", "Qwen/Qwen2.5-72B-Instruct"]
        case .doubao:
            return ["doubao-seed-1-6-250615", "doubao-1-5-pro-32k-250115"]
        case .ollama:
            return ["qwen2.5:14b", "qwen2.5:7b", "deepseek-r1:14b", "llama3.1:8b"]
        }
    }

    var envVarFallbackName: String? {
        switch self {
        case .openaiCompatible: return "OPENAI_API_KEY"
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .gemini: return "GEMINI_API_KEY"
        case .deepseek: return "DEEPSEEK_API_KEY"
        case .moonshot: return "MOONSHOT_API_KEY"
        case .qwen: return "DASHSCOPE_API_KEY"
        case .zhipu: return "ZHIPUAI_API_KEY"
        case .siliconflow: return "SILICONFLOW_API_KEY"
        case .doubao: return "ARK_API_KEY"
        case .ollama: return nil
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .anthropic: return "sk-ant-…"
        case .gemini: return "AIza…"
        case .ollama: return "本地模型无需填写 Key（如有鉴权可填）"
        default: return "sk-…"
        }
    }
}

// MARK: - 聊天消息与多服务商流式客户端

struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case system, user, assistant }
    var id = UUID()
    var role: Role
    var content: String
    var reasoning: String = ""
    var providerLabel: String = ""
    var pending: Bool = false
}

@MainActor
final class AIClient: ObservableObject {

    @Published var messages: [ChatMessage] = []
    @Published var isStreaming = false
    @Published var errorText: String?
    @Published var fetchedModels: [String] = []

    @Published var provider: AIProviderPreset {
        didSet {
            UserDefaults.standard.set(provider.rawValue, forKey: "ai.provider")
            fetchedModels = []
        }
    }

    private var streamTask: Task<Void, Never>?

    init() {
        if let raw = UserDefaults.standard.string(forKey: "ai.provider"),
           let p = AIProviderPreset(rawValue: raw) {
            self.provider = p
        } else if Keychain.get("deepseek") != nil {
            self.provider = .deepseek
        } else {
            self.provider = .openaiCompatible
        }
    }

    // MARK: 按服务商独立读写配置（切换服务商不丢各自 Key 与模型）

    func apiKey(for preset: AIProviderPreset) -> String {
        if let saved = Keychain.get("ai.key.\(preset.rawValue)"), !saved.isEmpty {
            return saved
        }
        // 无缝兼容旧版保存的 DeepSeek Key
        if preset == .deepseek, let legacy = Keychain.get("deepseek"), !legacy.isEmpty {
            return legacy
        }
        if let envName = preset.envVarFallbackName,
           let envVal = ProcessInfo.processInfo.environment[envName], !envVal.isEmpty {
            return envVal
        }
        return ""
    }

    func setAPIKey(_ value: String, for preset: AIProviderPreset) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(trimmed, for: "ai.key.\(preset.rawValue)")
        if preset == .deepseek {
            Keychain.set(trimmed, for: "deepseek")
        }
        objectWillChange.send()
    }

    func baseURL(for preset: AIProviderPreset) -> String {
        let custom = UserDefaults.standard.string(forKey: "ai.baseURL.\(preset.rawValue)")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? preset.defaultBaseURL : custom
    }

    func setBaseURL(_ value: String, for preset: AIProviderPreset) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: "ai.baseURL.\(preset.rawValue)")
        objectWillChange.send()
    }

    func model(for preset: AIProviderPreset) -> String {
        if let custom = UserDefaults.standard.string(forKey: "ai.model.\(preset.rawValue)")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if preset == .deepseek,
           let legacy = UserDefaults.standard.string(forKey: "deepseek.model"), !legacy.isEmpty {
            return legacy
        }
        return preset.defaultModel
    }

    func setModel(_ value: String, for preset: AIProviderPreset) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: "ai.model.\(preset.rawValue)")
        if preset == .deepseek && !trimmed.isEmpty {
            UserDefaults.standard.set(trimmed, forKey: "deepseek.model")
        }
        objectWillChange.send()
    }

    var apiKey: String {
        get { apiKey(for: provider) }
        set { setAPIKey(newValue, for: provider) }
    }

    var baseURL: String {
        get { baseURL(for: provider) }
        set { setBaseURL(newValue, for: provider) }
    }

    var model: String {
        get { model(for: provider) }
        set { setModel(newValue, for: provider) }
    }

    var isReady: Bool {
        if !provider.requiresAPIKey { return true }
        return !apiKey.isEmpty
    }

    /// 已配置好凭证的服务商列表（加上免 Key 的本地 Ollama），方便在研读面板顶部一键切换
    var configuredPresets: [AIProviderPreset] {
        AIProviderPreset.allCases.filter { !$0.requiresAPIKey || !apiKey(for: $0).isEmpty || $0 == provider }
    }

    func reset() {
        streamTask?.cancel()
        streamTask = nil
        messages = []
        isStreaming = false
        errorText = nil
    }

    func stopStreaming() {
        streamTask?.cancel()
        streamTask = nil
        if let lastIdx = messages.indices.last {
            messages[lastIdx].pending = false
        }
        isStreaming = false
    }

    // MARK: - 拉取远端 / 本地模型列表

    func fetchAvailableModels(
        preset: AIProviderPreset,
        overrideBaseURL: String,
        overrideKey: String
    ) async throws -> [String] {
        let base = (overrideBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? preset.defaultBaseURL
                    : overrideBaseURL.trimmingCharacters(in: .whitespacesAndNewlines))
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        let key = overrideKey.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Ollama 优先读取 /api/tags
        if preset == .ollama || base.contains(":11434") {
            let root = base.replacingOccurrences(of: #"/v1$"#, with: "", options: .regularExpression)
            if let tagsURL = URL(string: "\(root)/api/tags") {
                var req = URLRequest(url: tagsURL)
                req.timeoutInterval = 6
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let models = obj["models"] as? [[String: Any]] {
                    let names = models.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
                    if !names.isEmpty { return names }
                }
            }
        }

        // 2. 标准 /models 接口（OpenAI 兼容 / Anthropic / Gemini OpenAI 端点）
        let cleanBase = base
            .replacingOccurrences(of: #"/chat/completions$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"/messages$"#, with: "", options: .regularExpression)
        let modelsURLString: String
        if URL(string: cleanBase)?.path.isEmpty == true || URL(string: cleanBase)?.path == "/" {
            modelsURLString = "\(cleanBase)/v1/models"
        } else {
            modelsURLString = "\(cleanBase)/models"
        }
        guard let url = URL(string: modelsURLString) else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 Base URL"])
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        if preset.wireProtocol == .anthropicMessages {
            if !key.isEmpty { req.setValue(key, forHTTPHeaderField: "x-api-key") }
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if !key.isEmpty {
            let bearer = key.lowercased().hasPrefix("bearer ") ? key : "Bearer \(key)"
            req.setValue(bearer, forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = Self.extractAPIErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "AIClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return preset.suggestedModels
        }
        if let arr = obj["data"] as? [[String: Any]] {
            let ids = arr.compactMap { $0["id"] as? String }
                .map { $0.replacingOccurrences(of: "models/", with: "") }
                .filter { !$0.isEmpty }
            if !ids.isEmpty { return ids }
        }
        if let arr = obj["models"] as? [[String: Any]] {
            let ids = arr.compactMap { ($0["name"] as? String) ?? ($0["id"] as? String) }
                .map { $0.replacingOccurrences(of: "models/", with: "") }
                .filter { !$0.isEmpty }
            if !ids.isEmpty { return ids }
        }
        return preset.suggestedModels
    }

    // MARK: - 连通性快速测试

    func testConnection(
        preset: AIProviderPreset,
        overrideBaseURL: String,
        overrideKey: String,
        overrideModel: String
    ) async -> Result<String, Error> {
        let effBase = overrideBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? preset.defaultBaseURL
            : overrideBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effKey = overrideKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let effModel = overrideModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? preset.defaultModel
            : overrideModel.trimmingCharacters(in: .whitespacesAndNewlines)

        if preset.requiresAPIKey && effKey.isEmpty {
            return .failure(NSError(domain: "AIClient", code: -10, userInfo: [NSLocalizedDescriptionKey: "请先填写 API Key"]))
        }

        do {
            let (req, _) = try Self.buildChatRequest(
                preset: preset,
                baseURL: effBase,
                apiKey: effKey,
                model: effModel,
                systemPrompt: "你是测试助手。",
                turns: [(role: "user", content: "请仅回复OK两个字母")],
                stream: false,
                maxTokens: 24
            )
            var pingReq = req
            pingReq.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: pingReq)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                let errMsg = Self.extractAPIErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
                return .failure(NSError(domain: "AIClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: errMsg]))
            }
            let reply = Self.extractNonStreamReply(from: data) ?? "已收到响应"
            let preview = String(reply.replacingOccurrences(of: "\n", with: " ").prefix(36))
            return .success("连接成功（\(effModel)）：\(preview)")
        } catch {
            return .failure(error)
        }
    }

    // MARK: - 核心实时流式提问（支持 OpenAI 兼容 / Anthropic Claude / Gemini / 本地 Ollama）

    func ask(_ question: String, doc: CaseDoc?, paras: [Para], focusedPara: Int?, selection: String?) {
        let activePreset = provider
        let activeBase = baseURL
        let activeKey = apiKey
        let activeModel = model

        guard !activePreset.requiresAPIKey || !activeKey.isEmpty else {
            errorText = "请先在「设置」中为 \(activePreset.shortName) 填写 API Key（或切换至本地 Ollama）。"
            return
        }

        streamTask?.cancel()

        // 保留此前最多 6 轮对话，支持连续追问
        let priorTurns: [(role: String, content: String)] = messages
            .suffix(6)
            .filter { !$0.pending && !$0.content.isEmpty && ($0.role == .user || $0.role == .assistant) }
            .map { (role: $0.role.rawValue, content: $0.content) }

        messages.append(ChatMessage(role: .user, content: question))
        let badge = "\(activePreset.shortName) · \(activeModel)"
        messages.append(ChatMessage(role: .assistant, content: "", providerLabel: badge, pending: true))
        isStreaming = true
        errorText = nil

        let context = ContextPack.build(doc: doc, paras: paras, question: question,
                                        focusedPara: focusedPara, selection: selection)
        var turns: [(role: String, content: String)] = []
        if priorTurns.isEmpty {
            turns.append((role: "user", content: context + "\n\n【我的问题】\n" + question))
        } else {
            turns.append((role: "user", content: context + "\n\n【首轮问题】\n" + priorTurns[0].content))
            for t in priorTurns.dropFirst() {
                turns.append(t)
            }
            let selBlock = (selection?.isEmpty == false) ? "\n【当前选中文本】「\(selection!)」\n" : ""
            turns.append((role: "user", content: selBlock + "【继续提问】\n" + question))
        }

        let targetID = messages.last!.id

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (req, proto) = try Self.buildChatRequest(
                    preset: activePreset,
                    baseURL: activeBase,
                    apiKey: activeKey,
                    model: activeModel,
                    systemPrompt: ContextPack.systemPrompt,
                    turns: turns,
                    stream: true,
                    maxTokens: 3200
                )

                let (bytes, response) = try await URLSession.shared.bytes(for: req)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    var errData = Data()
                    for try await byte in bytes {
                        errData.append(byte)
                        if errData.count > 8192 { break }
                    }
                    let msg = Self.extractAPIErrorMessage(from: errData) ?? "接口响应 HTTP \(http.statusCode)"
                    self.finishWithError(id: targetID, msg)
                    return
                }

                var contentAcc = ""
                var reasoningAcc = ""
                var rawFallbackLines: [String] = []
                var lastFlush = Date.distantPast

                for try await rawLine in bytes.lines {
                    if Task.isCancelled { return }
                    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    if line.isEmpty { continue }

                    if line.hasPrefix("data:") {
                        let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let d = payload.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }

                        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                            self.finishWithError(id: targetID, msg)
                            return
                        }

                        let (deltaText, deltaReason) = Self.parseSSEDelta(obj: obj, proto: proto)
                        if !deltaReason.isEmpty { reasoningAcc += deltaReason }
                        if !deltaText.isEmpty { contentAcc += deltaText }

                        let now = Date()
                        if now.timeIntervalSince(lastFlush) >= 0.035 {
                            lastFlush = now
                            self.updateMessage(id: targetID, content: contentAcc, reasoning: reasoningAcc, pending: true)
                        }
                    } else if !line.hasPrefix("event:") && !line.hasPrefix(":") {
                        rawFallbackLines.append(line)
                    }
                }

                // 若某自定义网关直接返回了非流式 JSON，自动兜底提取
                if contentAcc.isEmpty && !rawFallbackLines.isEmpty {
                    let rawJoined = rawFallbackLines.joined(separator: "\n")
                    if let d = rawJoined.data(using: .utf8) {
                        if let errMsg = Self.extractAPIErrorMessage(from: d) {
                            self.finishWithError(id: targetID, errMsg)
                            return
                        }
                        if let reply = Self.extractNonStreamReply(from: d) {
                            contentAcc = reply
                        }
                    }
                }

                self.updateMessage(id: targetID, content: contentAcc, reasoning: reasoningAcc, pending: false)
                self.isStreaming = false
            } catch is CancellationError {
                self.isStreaming = false
            } catch {
                if !Task.isCancelled {
                    self.finishWithError(id: targetID, error.localizedDescription)
                }
            }
        }
    }

    private func updateMessage(id: UUID, content: String, reasoning: String, pending: Bool) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[idx].content = content
        messages[idx].reasoning = reasoning
        messages[idx].pending = pending
    }

    private func finishWithError(id: UUID, _ msg: String) {
        if let idx = messages.firstIndex(where: { $0.id == id }) {
            messages[idx].pending = false
            if messages[idx].content.isEmpty {
                messages[idx].content = "（请求失败：\(msg)）"
            }
        }
        errorText = msg
        isStreaming = false
    }

    // MARK: - 协议请求构造与多格式解析

    private static func buildChatRequest(
        preset: AIProviderPreset,
        baseURL: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        turns: [(role: String, content: String)],
        stream: Bool,
        maxTokens: Int
    ) throws -> (URLRequest, AIWireProtocol) {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)

        // 若 Gemini 用户填了非 /openai 的原生 v1beta 地址，自动走原生 Gemini 协议
        let effectiveProto: AIWireProtocol
        if preset == .gemini && !trimmedBase.contains("/openai") && trimmedBase.contains("generativelanguage.googleapis.com") {
            effectiveProto = .geminiNative
        } else {
            effectiveProto = preset.wireProtocol
        }

        switch effectiveProto {
        case .anthropicMessages:
            let endpoint: String
            if trimmedBase.hasSuffix("/messages") {
                endpoint = trimmedBase
            } else if URL(string: trimmedBase)?.path.isEmpty == true || URL(string: trimmedBase)?.path == "/" {
                endpoint = "\(trimmedBase)/v1/messages"
            } else {
                endpoint = "\(trimmedBase)/messages"
            }
            guard let url = URL(string: endpoint) else {
                throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 Claude 接口地址"])
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if !apiKey.isEmpty {
                let rawKey = apiKey.replacingOccurrences(of: #"^[Bb]earer\s+"#, with: "", options: .regularExpression)
                req.setValue(rawKey, forHTTPHeaderField: "x-api-key")
                if url.host != "api.anthropic.com" {
                    req.setValue("Bearer \(rawKey)", forHTTPHeaderField: "Authorization")
                }
            }
            let msgs = turns.map { ["role": $0.role == "assistant" ? "assistant" : "user", "content": $0.content] }
            let body: [String: Any] = [
                "model": model,
                "system": systemPrompt,
                "messages": msgs,
                "max_tokens": maxTokens,
                "temperature": 0.2,
                "stream": stream,
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return (req, .anthropicMessages)

        case .geminiNative:
            let action = stream ? "streamGenerateContent?alt=sse" : "generateContent"
            let sep = action.contains("?") ? "&" : "?"
            let endpoint = "\(trimmedBase)/models/\(model):\(action)\(sep)key=\(apiKey)"
            guard let url = URL(string: endpoint) else {
                throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 Gemini 接口地址"])
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let contents: [[String: Any]] = turns.map { t in
                [
                    "role": t.role == "assistant" ? "model" : "user",
                    "parts": [["text": t.content]],
                ]
            }
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": systemPrompt]]],
                "contents": contents,
                "generationConfig": ["temperature": 0.2, "maxOutputTokens": maxTokens],
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return (req, .geminiNative)

        case .openAIChat:
            let endpoint: String
            if trimmedBase.hasSuffix("/chat/completions") {
                endpoint = trimmedBase
            } else if URL(string: trimmedBase)?.path.isEmpty == true || URL(string: trimmedBase)?.path == "/" {
                endpoint = "\(trimmedBase)/v1/chat/completions"
            } else {
                endpoint = "\(trimmedBase)/chat/completions"
            }
            guard let url = URL(string: endpoint) else {
                throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 API Base URL"])
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty {
                let bearer = apiKey.lowercased().hasPrefix("bearer ") ? apiKey : "Bearer \(apiKey)"
                req.setValue(bearer, forHTTPHeaderField: "Authorization")
            }
            var apiMessages: [[String: String]] = [["role": "system", "content": systemPrompt]]
            for t in turns {
                apiMessages.append(["role": t.role, "content": t.content])
            }
            let body: [String: Any] = [
                "model": model,
                "messages": apiMessages,
                "stream": stream,
                "temperature": 0.2,
                "max_tokens": maxTokens,
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return (req, .openAIChat)
        }
    }

    private static func parseSSEDelta(obj: [String: Any], proto: AIWireProtocol) -> (text: String, reasoning: String) {
        switch proto {
        case .anthropicMessages:
            if let delta = obj["delta"] as? [String: Any] {
                let txt = delta["text"] as? String ?? ""
                let thk = delta["thinking"] as? String ?? ""
                return (txt, thk)
            }
            return ("", "")

        case .geminiNative:
            if let cands = obj["candidates"] as? [[String: Any]],
               let content = cands.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                let txt = parts.compactMap { $0["text"] as? String }.joined()
                return (txt, "")
            }
            return ("", "")

        case .openAIChat:
            if let choices = obj["choices"] as? [[String: Any]],
               let delta = choices.first?["delta"] as? [String: Any] {
                let txt = delta["content"] as? String ?? ""
                let rsn = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String) ?? ""
                return (txt, rsn)
            }
            return ("", "")
        }
    }

    private static func extractNonStreamReply(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // OpenAI
        if let choices = obj["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let content = msg["content"] as? String {
            return content
        }
        // Anthropic
        if let contentArr = obj["content"] as? [[String: Any]] {
            let texts = contentArr.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined() }
        }
        // Gemini
        if let cands = obj["candidates"] as? [[String: Any]],
           let content = cands.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]] {
            let texts = parts.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined() }
        }
        return nil
    }

    private static func extractAPIErrorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? nil : String(raw.prefix(180))
        }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let errStr = obj["error"] as? String, !errStr.isEmpty {
            return errStr
        }
        if let msg = obj["message"] as? String, !msg.isEmpty {
            return msg
        }
        return nil
    }
}

// MARK: - 给模型的上下文打包

enum ContextPack {
    static let systemPrompt = """
    你是一名严谨的中国法律助手，正在协助用户阅读一份法律文书。

    规则：
    1. 只依据我提供的文书原文作答；原文没有写到的，明确说「文书未涉及」，不要补充外部推测。
    2. 每条结论后面用「（第N段）」标注依据段落，N 是我给出的段落编号，可以标多个。
    3. 回答用中文，简洁、分层；引用原文时用「」引号，不要改写原意。
    4. 涉及金额、日期、法条编号时，务必与原文一致。
    5. 如果用户的问题指向某个法条，请说明该法条在本案中是被谁主张、法院如何回应。
    """

    static func build(doc: CaseDoc?, paras: [Para], question: String,
                      focusedPara: Int?, selection: String?) -> String {
        var out = ""
        if let doc {
            out += "【案例信息】\n"
            out += "标题：\(doc.title)\n"
            if !doc.refNo.isEmpty { out += "入库编号：\(doc.refNo)\n" }
            out += "案件分类：\(doc.categoryBadge)\(doc.displayCause.isEmpty ? "" : " · \(doc.displayCause)")\n"
            if !doc.caseNo.isEmpty { out += "案号：\(doc.caseNo)\n" }
            if !doc.court.isEmpty { out += "审理法院：\(doc.court)\n" }
            if !doc.judgeDate.isEmpty { out += "裁判日期：\(doc.judgeDate)\n" }
            out += "\n"
        }

        let bodyParas = paras.filter { $0.kind == .body }
        let totalChars = bodyParas.reduce(0) { $0 + $1.text.count }

        out += "【文书原文（按段落编号）】\n"
        if totalChars <= 26000 {
            for p in paras {
                let mark = p.kind.isHeading ? "§标题 " : ""
                out += "\(mark)第\(p.number > 0 ? p.number : 0)段：\(p.text)\n"
            }
        } else {
            let keywords = Self.keywords(question)
            for p in paras where p.kind.isHeading {
                out += "§标题 \(p.text)\n"
            }
            var picked = Set<Int>()
            for (i, p) in bodyParas.enumerated() where p.kind == .body {
                if keywords.contains(where: { p.text.contains($0) }) { picked.insert(i) }
            }
            if let focusedPara, let fi = bodyParas.firstIndex(where: { $0.idx == focusedPara }) {
                for d in -3...6 { let j = fi + d; if j >= 0 && j < bodyParas.count { picked.insert(j) } }
            }
            for i in 0..<min(6, bodyParas.count) { picked.insert(i) }
            for i in max(0, bodyParas.count - 6)..<bodyParas.count { picked.insert(i) }
            for i in picked.sorted() {
                let p = bodyParas[i]
                out += "第\(p.number)段：\(p.text)\n"
            }
        }

        if let selection, !selection.isEmpty {
            out += "\n【用户选中的原文】\n「\(selection)」\n"
        }
        return out
    }

    static func keywords(_ q: String) -> [String] {
        var out: [String] = []
        let cleaned = q.replacingOccurrences(of: "？", with: " ").replacingOccurrences(of: "?", with: " ")
            .replacingOccurrences(of: "，", with: " ").replacingOccurrences(of: "。", with: " ")
        for w in cleaned.split(separator: " ") where w.count >= 2 {
            out.append(String(w))
        }
        let cjk = cleaned.filter { $0.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) } ?? false }
        if cjk.count >= 6 {
            let arr = Array(cjk)
            var i = 0
            while i + 3 <= arr.count && i < 40 {
                out.append(String(arr[i..<(i + 3)]))
                i += 2
            }
        }
        return Array(Set(out)).filter { $0.count >= 2 }
    }
}
