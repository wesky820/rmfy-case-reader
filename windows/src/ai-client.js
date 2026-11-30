'use strict';

/**
 * 多服务商通用 AI 协议与实时 SSE 流式客户端（1:1 对应 Sources/CaseReaderCN/AI.swift）
 * 内置全部 10 大服务商预设：
 *  1. OpenAI / 通用兼容接口（自定义）
 *  2. Anthropic Claude（/v1/messages）
 *  3. Google Gemini（兼容 /v1beta/openai 与原生 streamGenerateContent）
 *  4. DeepSeek（深度求索）
 *  5. Kimi（月之暗面 Moonshot）
 *  6. 通义千问（阿里云百炼）
 *  7. 智谱 GLM
 *  8. 硅基流动 SiliconFlow
 *  9. 火山方舟 · 豆包
 *  10. 本地 Ollama / LM Studio（免 Key）
 */

const { isHeadingKind, enrichDoc } = require('./models');

const AI_PRESETS = Object.freeze([
  {
    id: 'openai',
    displayName: 'OpenAI / 通用兼容接口（自定义）',
    shortName: 'OpenAI/兼容',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4.1',
    suggestedModels: ['gpt-4.1', 'gpt-4o', 'gpt-4.1-mini', 'o3-mini', 'claude-sonnet-4-5'],
    envVar: 'OPENAI_API_KEY',
    keyPlaceholder: 'sk-…',
  },
  {
    id: 'anthropic',
    displayName: 'Anthropic Claude',
    shortName: 'Claude',
    wireProtocol: 'anthropicMessages',
    requiresAPIKey: true,
    defaultBaseURL: 'https://api.anthropic.com/v1',
    defaultModel: 'claude-sonnet-4-5-20250929',
    suggestedModels: [
      'claude-sonnet-4-5-20250929',
      'claude-3-7-sonnet-latest',
      'claude-3-5-haiku-latest',
    ],
    envVar: 'ANTHROPIC_API_KEY',
    keyPlaceholder: 'sk-ant-…',
  },
  {
    id: 'gemini',
    displayName: 'Google Gemini',
    shortName: 'Gemini',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModel: 'gemini-2.5-pro',
    suggestedModels: ['gemini-2.5-pro', 'gemini-2.5-flash', 'gemini-2.5-flash-lite'],
    envVar: 'GEMINI_API_KEY',
    keyPlaceholder: 'AIza…',
  },
  {
    id: 'deepseek',
    displayName: 'DeepSeek（深度求索）',
    shortName: 'DeepSeek',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
    suggestedModels: ['deepseek-chat', 'deepseek-reasoner'],
    envVar: 'DEEPSEEK_API_KEY',
    keyPlaceholder: 'sk-…',
  },
  {
    id: 'moonshot',
    displayName: 'Kimi（月之暗面 Moonshot）',
    shortName: 'Kimi',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://api.moonshot.cn/v1',
    defaultModel: 'kimi-k2-0711-preview',
    suggestedModels: ['kimi-k2-0711-preview', 'moonshot-v1-128k', 'moonshot-v1-32k'],
    envVar: 'MOONSHOT_API_KEY',
    keyPlaceholder: 'sk-…',
  },
  {
    id: 'qwen',
    displayName: '通义千问（阿里云百炼）',
    shortName: '通义千问',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultModel: 'qwen-max',
    suggestedModels: ['qwen-max', 'qwen-plus', 'qwen-long', 'qwq-plus'],
    envVar: 'DASHSCOPE_API_KEY',
    keyPlaceholder: 'sk-…',
  },
  {
    id: 'zhipu',
    displayName: '智谱 GLM',
    shortName: '智谱GLM',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModel: 'glm-4.5',
    suggestedModels: ['glm-4.5', 'glm-4-plus', 'glm-4-long', 'glm-4-flash'],
    envVar: 'ZHIPUAI_API_KEY',
    keyPlaceholder: 'sk-…',
  },
  {
    id: 'siliconflow',
    displayName: '硅基流动 SiliconFlow',
    shortName: 'SiliconFlow',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://api.siliconflow.cn/v1',
    defaultModel: 'deepseek-ai/DeepSeek-V3',
    suggestedModels: [
      'deepseek-ai/DeepSeek-V3',
      'deepseek-ai/DeepSeek-R1',
      'Qwen/Qwen2.5-72B-Instruct',
    ],
    envVar: 'SILICONFLOW_API_KEY',
    keyPlaceholder: 'sk-…',
  },
  {
    id: 'doubao',
    displayName: '火山方舟 · 豆包',
    shortName: '豆包方舟',
    wireProtocol: 'openAIChat',
    requiresAPIKey: true,
    defaultBaseURL: 'https://ark.cn-beijing.volces.com/api/v3',
    defaultModel: 'doubao-seed-1-6-250615',
    suggestedModels: ['doubao-seed-1-6-250615', 'doubao-1-5-pro-32k-250115'],
    envVar: 'ARK_API_KEY',
    keyPlaceholder: 'sk-…',
  },
  {
    id: 'ollama',
    displayName: '本地 Ollama / LM Studio（免 Key）',
    shortName: '本地模型',
    wireProtocol: 'openAIChat',
    requiresAPIKey: false,
    defaultBaseURL: 'http://127.0.0.1:11434/v1',
    defaultModel: 'qwen2.5:14b',
    suggestedModels: ['qwen2.5:14b', 'qwen2.5:7b', 'deepseek-r1:14b', 'llama3.1:8b'],
    envVar: null,
    keyPlaceholder: '本地模型无需填写 Key（如有鉴权可填）',
  },
]);

function getPresetById(id) {
  return AI_PRESETS.find((p) => p.id === id) || AI_PRESETS[0];
}

// MARK: - 上下文打包（ContextPack）
const SYSTEM_PROMPT = `你是一名严谨的中国法律助手，正在协助用户阅读一份法律文书。

规则：
1. 只依据我提供的文书原文作答；原文没有写到的，明确说「文书未涉及」，不要补充外部推测。
2. 每条结论后面用「（第N段）」标注依据段落，N 是我给出的段落编号，可以标多个。
3. 回答用中文，简洁、分层；引用原文时用「」引号，不要改写原意。
4. 涉及金额、日期、法条编号时，务必与原文一致。
5. 如果用户的问题指向某个法条，请说明该法条在本案中是被谁主张、法院如何回应。`;

function extractQuestionKeywords(q) {
  const out = [];
  const cleaned = String(q || '').replace(/[？?，。、；;！!\n]+/g, ' ');
  for (const w of cleaned.split(/\s+/)) {
    if (w.length >= 2) out.push(w);
  }
  const cjkChars = Array.from(cleaned).filter((c) => {
    const code = c.codePointAt(0);
    return code >= 0x4e00 && code <= 0x9fff;
  });
  if (cjkChars.length >= 6) {
    for (let i = 0; i + 3 <= cjkChars.length && i < 40; i += 2) {
      out.push(cjkChars.slice(i, i + 3).join(''));
    }
  }
  return Array.from(new Set(out)).filter((w) => w.length >= 2);
}

function buildContextPack({ doc: rawDoc, paras = [], question = '', focusedPara = null, selection = '' }) {
  let out = '';
  if (rawDoc) {
    const doc = enrichDoc(rawDoc);
    out += '【案例信息】\n';
    out += `标题：${doc.title}\n`;
    if (doc.refNo) out += `入库编号：${doc.refNo}\n`;
    out += `案件分类：${doc.categoryBadge}${doc.displayCause ? ` · ${doc.displayCause}` : ''}\n`;
    if (doc.caseNo) out += `案号：${doc.caseNo}\n`;
    if (doc.court) out += `审理法院：${doc.court}\n`;
    if (doc.judgeDate) out += `裁判日期：${doc.judgeDate}\n`;
    out += '\n';
  }

  const bodyParas = paras.filter((p) => p.kind === 'body');
  const totalChars = bodyParas.reduce((acc, p) => acc + (p.text || '').length, 0);

  out += '【文书原文（按段落编号）】\n';
  if (totalChars <= 26000) {
    for (const p of paras) {
      const mark = isHeadingKind(p.kind) ? '§标题 ' : '';
      out += `${mark}第${p.number > 0 ? p.number : 0}段：${p.text}\n`;
    }
  } else {
    const keywords = extractQuestionKeywords(question);
    for (const p of paras) {
      if (isHeadingKind(p.kind)) {
        out += `§标题 ${p.text}\n`;
      }
    }
    const picked = new Set();
    bodyParas.forEach((p, idx) => {
      if (keywords.some((kw) => p.text.includes(kw))) picked.add(idx);
    });
    if (focusedPara != null) {
      const fi = bodyParas.findIndex((p) => p.idx === focusedPara);
      if (fi >= 0) {
        for (let d = -3; d <= 6; d++) {
          const j = fi + d;
          if (j >= 0 && j < bodyParas.length) picked.add(j);
        }
      }
    }
    for (let i = 0; i < Math.min(6, bodyParas.length); i++) picked.add(i);
    for (let i = Math.max(0, bodyParas.length - 6); i < bodyParas.length; i++) picked.add(i);

    for (const i of Array.from(picked).sort((a, b) => a - b)) {
      const p = bodyParas[i];
      out += `第${p.number}段：${p.text}\n`;
    }
  }

  if (selection && selection.trim()) {
    out += `\n【用户选中的原文】\n「${selection.trim()}」\n`;
  }
  return out;
}

// MARK: - 协议构造与响应解析
function buildChatRequest({
  presetId,
  baseURL,
  apiKey,
  model,
  systemPrompt = SYSTEM_PROMPT,
  turns = [],
  stream = true,
  maxTokens = 3200,
}) {
  const preset = getPresetById(presetId);
  const trimmedBase = String(baseURL || preset.defaultBaseURL)
    .trim()
    .replace(/\/+$/, '');
  const cleanKey = String(apiKey || '').trim();
  const cleanModel = String(model || preset.defaultModel).trim();

  let effectiveProto = preset.wireProtocol;
  if (
    preset.id === 'gemini' &&
    !trimmedBase.includes('/openai') &&
    trimmedBase.includes('generativelanguage.googleapis.com')
  ) {
    effectiveProto = 'geminiNative';
  }

  if (effectiveProto === 'anthropicMessages') {
    let endpoint;
    const parsedUrl = new URL(trimmedBase);
    if (trimmedBase.endsWith('/messages')) {
      endpoint = trimmedBase;
    } else if (!parsedUrl.pathname || parsedUrl.pathname === '/') {
      endpoint = `${trimmedBase}/v1/messages`;
    } else {
      endpoint = `${trimmedBase}/messages`;
    }

    const headers = {
      'Content-Type': 'application/json',
      'anthropic-version': '2023-06-01',
    };
    if (cleanKey) {
      const rawKey = cleanKey.replace(/^[Bb]earer\s+/, '');
      headers['x-api-key'] = rawKey;
      if (parsedUrl.hostname !== 'api.anthropic.com') {
        headers.Authorization = `Bearer ${rawKey}`;
      }
    }
    const messages = turns.map((t) => ({
      role: t.role === 'assistant' ? 'assistant' : 'user',
      content: t.content,
    }));
    return {
      url: endpoint,
      proto: 'anthropicMessages',
      headers,
      body: JSON.stringify({
        model: cleanModel,
        system: systemPrompt,
        messages,
        max_tokens: maxTokens,
        temperature: 0.2,
        stream,
      }),
    };
  }

  if (effectiveProto === 'geminiNative') {
    const action = stream ? 'streamGenerateContent?alt=sse' : 'generateContent';
    const sep = action.includes('?') ? '&' : '?';
    const endpoint = `${trimmedBase}/models/${encodeURIComponent(cleanModel)}:${action}${sep}key=${encodeURIComponent(cleanKey)}`;
    const contents = turns.map((t) => ({
      role: t.role === 'assistant' ? 'model' : 'user',
      parts: [{ text: t.content }],
    }));
    return {
      url: endpoint,
      proto: 'geminiNative',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: systemPrompt }] },
        contents,
        generationConfig: { temperature: 0.2, maxOutputTokens: maxTokens },
      }),
    };
  }

  // OpenAI Chat Completions 协议
  const parsedUrl = new URL(trimmedBase);
  let endpoint;
  if (trimmedBase.endsWith('/chat/completions')) {
    endpoint = trimmedBase;
  } else if (!parsedUrl.pathname || parsedUrl.pathname === '/') {
    endpoint = `${trimmedBase}/v1/chat/completions`;
  } else {
    endpoint = `${trimmedBase}/chat/completions`;
  }

  const headers = { 'Content-Type': 'application/json' };
  if (cleanKey) {
    headers.Authorization = cleanKey.toLowerCase().startsWith('bearer ')
      ? cleanKey
      : `Bearer ${cleanKey}`;
  }
  const messages = [
    { role: 'system', content: systemPrompt },
    ...turns.map((t) => ({ role: t.role, content: t.content })),
  ];
  return {
    url: endpoint,
    proto: 'openAIChat',
    headers,
    body: JSON.stringify({
      model: cleanModel,
      messages,
      stream,
      temperature: 0.2,
      max_tokens: maxTokens,
    }),
  };
}

function parseSSEDelta(obj, proto) {
  if (!obj || typeof obj !== 'object') return { text: '', reasoning: '' };
  if (proto === 'anthropicMessages') {
    const delta = obj.delta;
    if (delta && typeof delta === 'object') {
      return {
        text: typeof delta.text === 'string' ? delta.text : '',
        reasoning: typeof delta.thinking === 'string' ? delta.thinking : '',
      };
    }
    return { text: '', reasoning: '' };
  }
  if (proto === 'geminiNative') {
    const parts = obj.candidates?.[0]?.content?.parts;
    if (Array.isArray(parts)) {
      return {
        text: parts.map((p) => p.text || '').join(''),
        reasoning: '',
      };
    }
    return { text: '', reasoning: '' };
  }
  const delta = obj.choices?.[0]?.delta;
  if (delta && typeof delta === 'object') {
    return {
      text: typeof delta.content === 'string' ? delta.content : '',
      reasoning:
        typeof delta.reasoning_content === 'string'
          ? delta.reasoning_content
          : typeof delta.reasoning === 'string'
          ? delta.reasoning
          : '',
    };
  }
  return { text: '', reasoning: '' };
}

function extractNonStreamReply(rawText) {
  try {
    const obj = JSON.parse(rawText);
    const openAIContent = obj.choices?.[0]?.message?.content;
    if (typeof openAIContent === 'string') return openAIContent;
    if (Array.isArray(obj.content)) {
      const texts = obj.content.map((c) => c.text || '').filter(Boolean);
      if (texts.length) return texts.join('');
    }
    const gemParts = obj.candidates?.[0]?.content?.parts;
    if (Array.isArray(gemParts)) {
      const texts = gemParts.map((p) => p.text || '').filter(Boolean);
      if (texts.length) return texts.join('');
    }
  } catch (_) {}
  return null;
}

function extractAPIErrorMessage(rawText) {
  try {
    const obj = JSON.parse(rawText);
    if (obj.error && typeof obj.error === 'object' && obj.error.message) {
      return String(obj.error.message);
    }
    if (typeof obj.error === 'string' && obj.error) return obj.error;
    if (typeof obj.message === 'string' && obj.message) return obj.message;
  } catch (_) {}
  const trimmed = String(rawText || '').trim();
  return trimmed ? trimmed.slice(0, 180) : null;
}

// MARK: - AIClient 服务类
class AIClient {
  constructor({ settingsStore, fetchImpl = global.fetch } = {}) {
    this.settingsStore = settingsStore;
    this.fetchImpl = fetchImpl;
    this.activeAbortController = null;
  }

  getActiveProviderId() {
    const cfg = this.settingsStore.getAIConfig();
    return getPresetById(cfg.provider || 'openai').id;
  }

  setActiveProviderId(presetId) {
    const p = getPresetById(presetId);
    this.settingsStore.setAIProvider(p.id);
    return this.getFullConfigSnapshot();
  }

  getAPIKey(presetId) {
    const preset = getPresetById(presetId);
    const saved = this.settingsStore.getSecret(`ai.key.${preset.id}`);
    if (saved) return saved;
    if (preset.envVar && process.env[preset.envVar]) {
      return String(process.env[preset.envVar]).trim();
    }
    return '';
  }

  setAPIKey(presetId, key) {
    const preset = getPresetById(presetId);
    this.settingsStore.setSecret(`ai.key.${preset.id}`, key);
  }

  getBaseURL(presetId) {
    const preset = getPresetById(presetId);
    const custom = this.settingsStore.getAIConfig().providers?.[preset.id]?.baseURL || '';
    return custom.trim() || preset.defaultBaseURL;
  }

  getModel(presetId) {
    const preset = getPresetById(presetId);
    const custom = this.settingsStore.getAIConfig().providers?.[preset.id]?.model || '';
    return custom.trim() || preset.defaultModel;
  }

  saveProviderConfig(presetId, { baseURL, apiKey, model }) {
    const preset = getPresetById(presetId);
    this.settingsStore.setAIProviderSettings(preset.id, { baseURL, model });
    if (apiKey !== undefined) {
      this.setAPIKey(preset.id, apiKey);
    }
    return this.getFullConfigSnapshot();
  }

  getFullConfigSnapshot() {
    const activeId = this.getActiveProviderId();
    const presets = AI_PRESETS.map((p) => {
      const key = this.getAPIKey(p.id);
      const baseURL = this.getBaseURL(p.id);
      const model = this.getModel(p.id);
      const isReady = !p.requiresAPIKey || Boolean(key);
      return {
        ...p,
        baseURL,
        model,
        hasKey: Boolean(key),
        apiKey: key,
        isReady,
      };
    });
    const active = presets.find((p) => p.id === activeId) || presets[0];
    return {
      activeProviderId: active.id,
      activeProvider: active,
      presets,
    };
  }

  stopStreaming() {
    if (this.activeAbortController) {
      this.activeAbortController.abort();
      this.activeAbortController = null;
    }
  }

  async fetchAvailableModels({ presetId, overrideBaseURL = '', overrideKey = '' }) {
    const preset = getPresetById(presetId);
    const base = (overrideBaseURL.trim() || this.getBaseURL(preset.id)).replace(/\/+$/, '');
    const key = overrideKey !== undefined && overrideKey !== null ? overrideKey.trim() : this.getAPIKey(preset.id);

    // 1. Ollama /api/tags
    if (preset.id === 'ollama' || base.includes(':11434')) {
      const root = base.replace(/\/v1$/, '');
      try {
        const resp = await this.fetchImpl(`${root}/api/tags`, {
          signal: AbortSignal.timeout(6000),
        });
        if (resp.ok) {
          const obj = await resp.json();
          if (Array.isArray(obj.models)) {
            const names = obj.models.map((m) => m.name).filter(Boolean);
            if (names.length) return names;
          }
        }
      } catch (_) {}
    }

    // 2. 标准 /models
    const cleanBase = base.replace(/\/chat\/completions$/, '').replace(/\/messages$/, '');
    const parsed = new URL(cleanBase);
    const modelsURL =
      !parsed.pathname || parsed.pathname === '/'
        ? `${cleanBase}/v1/models`
        : `${cleanBase}/models`;

    const headers = {};
    if (preset.wireProtocol === 'anthropicMessages') {
      if (key) headers['x-api-key'] = key.replace(/^[Bb]earer\s+/, '');
      headers['anthropic-version'] = '2023-06-01';
    } else if (key) {
      headers.Authorization = key.toLowerCase().startsWith('bearer ') ? key : `Bearer ${key}`;
    }

    const resp = await this.fetchImpl(modelsURL, {
      headers,
      signal: AbortSignal.timeout(12000),
    });
    const rawText = await resp.text();
    if (!resp.ok) {
      throw new Error(extractAPIErrorMessage(rawText) || `HTTP ${resp.status}`);
    }
    try {
      const obj = JSON.parse(rawText);
      if (Array.isArray(obj.data)) {
        const ids = obj.data
          .map((d) => String(d.id || '').replace(/^models\//, ''))
          .filter(Boolean);
        if (ids.length) return ids;
      }
      if (Array.isArray(obj.models)) {
        const ids = obj.models
          .map((m) => String(m.name || m.id || '').replace(/^models\//, ''))
          .filter(Boolean);
        if (ids.length) return ids;
      }
    } catch (_) {}
    return preset.suggestedModels;
  }

  async testConnection({ presetId, overrideBaseURL = '', overrideKey = '', overrideModel = '' }) {
    const preset = getPresetById(presetId);
    const base = overrideBaseURL.trim() || this.getBaseURL(preset.id);
    const key = overrideKey !== undefined ? overrideKey.trim() : this.getAPIKey(preset.id);
    const model = overrideModel.trim() || this.getModel(preset.id);

    if (preset.requiresAPIKey && !key) {
      throw new Error('请先填写 API Key');
    }

    const reqSpec = buildChatRequest({
      presetId: preset.id,
      baseURL: base,
      apiKey: key,
      model,
      systemPrompt: '你是测试助手。',
      turns: [{ role: 'user', content: '请仅回复OK两个字母' }],
      stream: false,
      maxTokens: 24,
    });

    const resp = await this.fetchImpl(reqSpec.url, {
      method: 'POST',
      headers: reqSpec.headers,
      body: reqSpec.body,
      signal: AbortSignal.timeout(20000),
    });
    const rawText = await resp.text();
    if (!resp.ok) {
      throw new Error(extractAPIErrorMessage(rawText) || `HTTP ${resp.status}`);
    }
    const reply = extractNonStreamReply(rawText) || '已收到响应';
    const preview = reply.replace(/\n+/g, ' ').slice(0, 36);
    return `连接成功（${model}）：${preview}`;
  }

  async streamAsk({
    question,
    priorTurns = [],
    doc = null,
    paras = [],
    focusedPara = null,
    selection = '',
    onChunk,
  }) {
    const presetId = this.getActiveProviderId();
    const preset = getPresetById(presetId);
    const baseURL = this.getBaseURL(presetId);
    const apiKey = this.getAPIKey(presetId);
    const model = this.getModel(presetId);

    if (preset.requiresAPIKey && !apiKey) {
      throw new Error(`请先在「设置」中为 ${preset.shortName} 填写 API Key（或切换至本地 Ollama）。`);
    }

    this.stopStreaming();
    const abortController = new AbortController();
    this.activeAbortController = abortController;

    const context = buildContextPack({ doc, paras, question, focusedPara, selection });
    const cleanPrior = (priorTurns || [])
      .slice(-6)
      .filter((t) => t && t.content && (t.role === 'user' || t.role === 'assistant'));

    const turns = [];
    if (!cleanPrior.length) {
      turns.push({ role: 'user', content: `${context}\n\n【我的问题】\n${question}` });
    } else {
      turns.push({ role: 'user', content: `${context}\n\n【首轮问题】\n${cleanPrior[0].content}` });
      for (const t of cleanPrior.slice(1)) {
        turns.push({ role: t.role, content: t.content });
      }
      const selBlock = selection && selection.trim() ? `\n【当前选中文本】「${selection.trim()}」\n` : '';
      turns.push({ role: 'user', content: `${selBlock}【继续提问】\n${question}` });
    }

    const reqSpec = buildChatRequest({
      presetId,
      baseURL,
      apiKey,
      model,
      systemPrompt: SYSTEM_PROMPT,
      turns,
      stream: true,
      maxTokens: 3200,
    });

    const providerLabel = `${preset.shortName} · ${model}`;
    let contentAcc = '';
    let reasoningAcc = '';
    const rawFallbackLines = [];

    try {
      const resp = await this.fetchImpl(reqSpec.url, {
        method: 'POST',
        headers: reqSpec.headers,
        body: reqSpec.body,
        signal: abortController.signal,
      });

      if (!resp.ok) {
        const errText = await resp.text();
        throw new Error(extractAPIErrorMessage(errText) || `接口响应 HTTP ${resp.status}`);
      }

      if (!resp.body) {
        const fullText = await resp.text();
        contentAcc = extractNonStreamReply(fullText) || fullText;
        if (onChunk) {
          onChunk({ content: contentAcc, reasoning: reasoningAcc, providerLabel, pending: false });
        }
        return { content: contentAcc, reasoning: reasoningAcc, providerLabel };
      }

      const decoder = new TextDecoder('utf-8');
      let lineBuf = '';
      let lastFlush = 0;

      const processLine = (rawLine) => {
        const line = rawLine.trim();
        if (!line) return false;
        if (line.startsWith('data:')) {
          const payload = line.slice(5).trim();
          if (payload === '[DONE]') return true;
          try {
            const obj = JSON.parse(payload);
            if (obj.error && obj.error.message) {
              throw new Error(obj.error.message);
            }
            const { text, reasoning } = parseSSEDelta(obj, reqSpec.proto);
            if (reasoning) reasoningAcc += reasoning;
            if (text) contentAcc += text;
            const now = Date.now();
            if (now - lastFlush >= 30 && onChunk) {
              lastFlush = now;
              onChunk({
                content: contentAcc,
                reasoning: reasoningAcc,
                providerLabel,
                pending: true,
              });
            }
          } catch (innerErr) {
            if (innerErr && innerErr.message && !innerErr.message.includes('JSON')) {
              throw innerErr;
            }
          }
        } else if (!line.startsWith('event:') && !line.startsWith(':')) {
          rawFallbackLines.push(line);
        }
        return false;
      };

      for await (const chunk of resp.body) {
        if (abortController.signal.aborted) break;
        lineBuf += decoder.decode(chunk, { stream: true });
        let nlIdx;
        while ((nlIdx = lineBuf.indexOf('\n')) >= 0) {
          const line = lineBuf.slice(0, nlIdx);
          lineBuf = lineBuf.slice(nlIdx + 1);
          if (processLine(line)) break;
        }
      }
      if (lineBuf.trim()) {
        processLine(lineBuf);
      }

      if (!contentAcc && rawFallbackLines.length) {
        const rawJoined = rawFallbackLines.join('\n');
        const errMsg = extractAPIErrorMessage(rawJoined);
        const reply = extractNonStreamReply(rawJoined);
        if (reply) {
          contentAcc = reply;
        } else if (errMsg) {
          throw new Error(errMsg);
        }
      }

      if (onChunk) {
        onChunk({
          content: contentAcc,
          reasoning: reasoningAcc,
          providerLabel,
          pending: false,
        });
      }
      return { content: contentAcc, reasoning: reasoningAcc, providerLabel };
    } catch (err) {
      if (err && err.name === 'AbortError') {
        if (onChunk) {
          onChunk({
            content: contentAcc,
            reasoning: reasoningAcc,
            providerLabel,
            pending: false,
            aborted: true,
          });
        }
        return { content: contentAcc, reasoning: reasoningAcc, providerLabel, aborted: true };
      }
      throw err;
    } finally {
      if (this.activeAbortController === abortController) {
        this.activeAbortController = null;
      }
    }
  }
}

module.exports = {
  AI_PRESETS,
  SYSTEM_PROMPT,
  getPresetById,
  buildContextPack,
  buildChatRequest,
  parseSSEDelta,
  AIClient,
};
