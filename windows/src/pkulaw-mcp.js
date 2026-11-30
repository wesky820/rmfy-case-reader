'use strict';

/**
 * 北大法宝 MCP 原生客户端（1:1 对应 Sources/CaseReaderCN/PKULawMCP.swift）
 *
 * 隐私与安全红线：
 *  - 默认完全未配置（静默，不发起任何外部请求）；
 *  - 仅读取用户在应用「设置」中填入的 Bearer Token（通过 safeStorage 加密保存）或显式环境变量 PKULAW_MCP_TOKEN；
 *  - 绝不扫描任何本地外部目录或第三方配置文件。
 *
 * 支持四大网关协同与三级全文获取机制：
 *  1. 聚合与全文网关（mcp-law-agg/1.0.0/mcp）：get_document_content(gid) & list_entitlements
 *  2. 案例关键词与结构段网关（mcp-case）：search_cases_by_keyword 8 大结构段
 *  3. 案例语义全文网关（mcp-case-search-service）：search_cases 权威案例与类案全文
 *  4. 法条原文网关（mcp-fatiao）：get_law_article 即点即看法条原文与时效
 */

const DEFAULT_ENDPOINTS = Object.freeze({
  aggURL: 'https://apim-gateway.pkulaw.com/mcp-law-agg/1.0.0/mcp',
  caseURL: 'https://apim-gateway.pkulaw.com/mcp-case',
  semanticCaseURL: 'https://apim-gateway.pkulaw.com/mcp-case-search-service',
  lawURL: 'https://apim-gateway.pkulaw.com/mcp-fatiao',
});

function cleanText(s) {
  return String(s || '')
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .split('\n')
    .map((l) => l.replace(/^[ \t\u3000]+|[ \t\u3000]+$/g, ''))
    .filter(Boolean)
    .join('\n');
}

function truncateText(s, maxLen = 160) {
  const flat = String(s || '').replace(/\n+/g, ' ');
  return flat.length > maxLen ? `${flat.slice(0, maxLen)}…` : flat;
}

function nonNullString(v) {
  if (typeof v !== 'string') return null;
  const t = v.trim();
  return !t || t === 'null' ? null : t;
}

function stringArray(v) {
  if (Array.isArray(v)) {
    return v
      .map((x) => (typeof x === 'string' ? x.trim() : ''))
      .filter(Boolean);
  }
  const s = nonNullString(v);
  return s ? [s] : [];
}

function normalizeCaseNoKey(s) {
  return String(s || '')
    .replace(/（/g, '(')
    .replace(/）/g, ')')
    .replace(/\s+/g, '');
}

function splitRawJudgmentIntoSections(raw) {
  const cleaned = cleanText(raw);
  if (!cleaned) return [];
  const markers = [
    '基本案情',
    '案情摘要',
    '裁判要旨',
    '裁判要点',
    '审理经过',
    '本院查明',
    '本院认为',
    '裁判理由',
    '裁判结果',
    '典型意义',
  ];
  const sections = [];
  let currentTitle = '案例正文';
  let buffer = [];

  for (const line of cleaned.split('\n')) {
    const trimmed = line.trim();
    const matched = markers.find(
      (m) =>
        trimmed === m ||
        trimmed === `【${m}】` ||
        trimmed.startsWith(`${m}：`) ||
        trimmed.startsWith(`${m}:`)
    );
    if (matched) {
      if (buffer.length) {
        sections.push({ title: currentTitle, content: buffer.join('\n') });
        buffer = [];
      }
      currentTitle = matched;
      const rest = trimmed
        .replace(`【${matched}】`, '')
        .replace(`${matched}：`, '')
        .replace(`${matched}:`, '')
        .trim();
      if (rest && rest !== matched) buffer.push(rest);
    } else {
      buffer.push(trimmed);
    }
  }
  if (buffer.length) {
    sections.push({ title: currentTitle, content: buffer.join('\n') });
  }
  return sections;
}

function finalizeCaseItem(raw) {
  const sections = Array.isArray(raw.sections) ? raw.sections : [];
  const trimmedRaw = cleanText(raw.rawFullText || '');
  const gist = raw.gist || '';
  const parties = raw.parties || '';
  const agents = Array.isArray(raw.agents) ? raw.agents : [];
  const judges = Array.isArray(raw.judges) ? raw.judges : [];
  const date = raw.date || '';

  let assembledFullText = '';
  if (trimmedRaw.length >= 120 && sections.length <= 1) {
    assembledFullText = trimmedRaw;
  } else {
    const blocks = [];
    if (gist && !gist.includes('库里没有')) {
      blocks.push(`【裁判要旨】\n${cleanText(gist)}`);
    }
    if (parties) {
      blocks.push(
        `【当事人】\n${cleanText(parties)}${
          agents.length ? `\n诉讼代理人：${agents.join('；')}` : ''
        }`
      );
    }
    for (const sec of sections) {
      if (sec.content) {
        blocks.push(`【${sec.title}】\n${cleanText(sec.content)}`);
      }
    }
    if (!blocks.length && trimmedRaw) {
      assembledFullText = trimmedRaw;
    } else {
      if (judges.length || date) {
        const sig = [];
        if (judges.length) sig.push(`审理法官：${judges.join('、')}`);
        if (date) sig.push(`裁判日期：${date}`);
        blocks.push(sig.join('\n'));
      }
      assembledFullText = blocks.join('\n\n');
    }
  }

  let previewExcerpt = '';
  if (gist && !gist.includes('库里没有')) {
    previewExcerpt = truncateText(cleanText(gist), 160);
  } else {
    const opinion = sections.find((s) => s.title === '本院认为' || s.title === '争议焦点');
    const resSec = sections.find((s) => s.title === '裁判结果');
    if (opinion && opinion.content) {
      previewExcerpt = truncateText(cleanText(opinion.content), 160);
    } else if (resSec && resSec.content) {
      previewExcerpt = truncateText(cleanText(resSec.content), 140);
    } else if (trimmedRaw) {
      previewExcerpt = truncateText(trimmedRaw, 160);
    }
  }

  const hasFullText = assembledFullText.length >= 60;
  return {
    id: raw.gid || `${raw.caseNumber || ''}-${raw.title || ''}`,
    gid: raw.gid || '',
    title: raw.title || '',
    caseNumber: raw.caseNumber || '',
    court: raw.court || '',
    date,
    docType: raw.docType || '',
    grades: Array.isArray(raw.grades) ? raw.grades : [],
    resultType: raw.resultType || '',
    judges,
    parties,
    agents,
    category: raw.category || '',
    cause: raw.cause || '',
    instance: raw.instance || '',
    gist,
    refereeBasis: raw.refereeBasis || '',
    sourceNote: raw.sourceNote || '',
    url: raw.url || '',
    sections,
    rawFullText: raw.rawFullText || '',
    assembledFullText,
    hasFullText,
    charCount: assembledFullText.length,
    previewExcerpt,
  };
}

function mergeCaseItems(primary, secondary) {
  const mergedSections = [...(primary.sections || [])];
  for (const sec of secondary.sections || []) {
    const idx = mergedSections.findIndex((s) => s.title === sec.title);
    if (idx >= 0) {
      if ((sec.content || '').length > (mergedSections[idx].content || '').length) {
        mergedSections[idx] = sec;
      }
    } else {
      mergedSections.push(sec);
    }
  }

  const order = [
    '审理经过',
    '基本案情',
    '案情摘要',
    '诉辩主张',
    '答辩意见',
    '本院查明',
    '争议焦点',
    '本院认为',
    '裁判理由',
    '裁判依据',
    '裁判结果',
    '典型意义',
    '案例正文',
    '正文节选',
  ];
  mergedSections.sort((a, b) => {
    const ia = order.indexOf(a.title);
    const ib = order.indexOf(b.title);
    return (ia >= 0 ? ia : 99) - (ib >= 0 ? ib : 99);
  });

  return finalizeCaseItem({
    gid: primary.gid || secondary.gid,
    title: primary.title || secondary.title,
    caseNumber: primary.caseNumber || secondary.caseNumber,
    court: primary.court || secondary.court,
    date: primary.date || secondary.date,
    docType: primary.docType || secondary.docType,
    grades: primary.grades?.length ? primary.grades : secondary.grades,
    resultType: primary.resultType || secondary.resultType,
    judges: primary.judges?.length ? primary.judges : secondary.judges,
    parties: primary.parties || secondary.parties,
    agents: primary.agents?.length ? primary.agents : secondary.agents,
    category: primary.category || secondary.category,
    cause: primary.cause || secondary.cause,
    instance: primary.instance || secondary.instance,
    gist: primary.gist || secondary.gist,
    refereeBasis: primary.refereeBasis || secondary.refereeBasis,
    sourceNote: primary.sourceNote || secondary.sourceNote,
    url: primary.url || secondary.url,
    sections: mergedSections,
    rawFullText:
      (primary.rawFullText || '').length >= (secondary.rawFullText || '').length
        ? primary.rawFullText
        : secondary.rawFullText,
  });
}

function parseKeywordCaseItem(item, fallbackCaseNo = '', contentLinks = []) {
  const gid = nonNullString(item.gid) || '';
  let url = '';
  if (item.citation && typeof item.citation.url === 'string' && item.citation.url) {
    url = item.citation.url;
  } else if (gid) {
    const matched = contentLinks.find((l) => l.includes(gid));
    url = matched || `https://www.pkulaw.com/pfnl/${gid}.html?way=mcp`;
  }

  const docTypes = stringArray(item.document_attr);
  const grades = stringArray(item.case_grade);
  const judges = stringArray(item.judge);
  const agents = stringArray(item.agent).map((a) => a.replace(/#/g, '·'));
  const resType = stringArray(item.result_type)[0] || stringArray(item.final_result)[0] || '';
  const catArr = stringArray(item.category);
  const rawCat = catArr[0] || nonNullString(item.case_class_name) || '';
  const accusations = stringArray(item.accusation);
  const cause = accusations[0] || (catArr.length >= 2 ? catArr[catArr.length - 1] : '');
  const procs = stringArray(item.procedure);
  const gist = nonNullString(item.gist) || nonNullString(item.core) || '';
  const refBasis = nonNullString(item.referee_basis) || '';

  const sectionPairs = [
    ['审理经过', nonNullString(item.trial_after)],
    ['诉辩主张', nonNullString(item.plaintiff_claims)],
    ['答辩意见', nonNullString(item.defense_viewpoint)],
    ['本院查明', nonNullString(item.ascertain)],
    ['争议焦点', nonNullString(item.controversial_focus)],
    ['本院认为', nonNullString(item.identified)],
    ['裁判依据', refBasis || null],
    ['裁判结果', nonNullString(item.judgment_result)],
  ];

  const sections = [];
  for (const [secTitle, rawVal] of sectionPairs) {
    if (rawVal && !rawVal.includes('库里没有')) {
      if (
        secTitle === '争议焦点' &&
        nonNullString(item.identified) &&
        nonNullString(item.identified).startsWith(rawVal)
      ) {
        continue;
      }
      sections.push({ title: secTitle, content: cleanText(rawVal) });
    }
  }
  if (!sections.length) {
    const snip = nonNullString(item.fulltext_snippet);
    if (snip) sections.push({ title: '正文节选', content: cleanText(snip) });
  }

  return finalizeCaseItem({
    gid,
    title: nonNullString(item.title) || fallbackCaseNo,
    caseNumber: nonNullString(item.case_number) || fallbackCaseNo,
    court: nonNullString(item.court) || '',
    date: nonNullString(item.last_instance_date) || nonNullString(item.issue_date) || '',
    docType: docTypes[0] || '',
    grades,
    resultType: resType,
    judges,
    parties: nonNullString(item.party) || '',
    agents,
    category: rawCat,
    cause,
    instance: procs[0] || '',
    gist,
    refereeBasis: refBasis,
    sourceNote: nonNullString(item.source_note) || '',
    url,
    sections,
    rawFullText: '',
  });
}

function parseSemanticCaseItem(item) {
  const gid = nonNullString(item.gid) || '';
  const url =
    nonNullString(item.url) || (gid ? `https://www.pkulaw.com/pfnl/${gid}.html?way=mcp` : '');
  const grade = nonNullString(item.case_grade) || '';
  const fullContent = nonNullString(item.content) || '';

  let sections = [];
  const asc = nonNullString(item.ascertain);
  const idf = nonNullString(item.identified);
  const res = nonNullString(item.referee_result);
  if (asc) sections.push({ title: '本院查明', content: cleanText(asc) });
  if (idf) sections.push({ title: '本院认为', content: cleanText(idf) });
  if (res) sections.push({ title: '裁判结果', content: cleanText(res) });
  if (!sections.length && fullContent) {
    sections = splitRawJudgmentIntoSections(fullContent);
  }

  return finalizeCaseItem({
    gid,
    title: nonNullString(item.title) || '',
    caseNumber: nonNullString(item.case_number) || '',
    court: nonNullString(item.courthouse_name) || nonNullString(item.court) || '',
    date: nonNullString(item.decision_date) || '',
    docType: nonNullString(item.doc_type) || '',
    grades: grade ? [grade] : [],
    resultType: '',
    judges: [],
    parties: '',
    agents: [],
    category: nonNullString(item.case_type) || '',
    cause: nonNullString(item.cause_of_action) || '',
    instance: '',
    gist: '',
    refereeBasis: '',
    sourceNote: '',
    url,
    sections,
    rawFullText: fullContent,
  });
}

function extractFullDocumentBody(result) {
  const sc = result && result.structuredContent;
  if (sc && typeof sc === 'object') {
    for (const key of [
      'content',
      'document_content',
      'fulltext',
      'full_text',
      'markdown',
      'body',
      'text',
      'original_text',
    ]) {
      if (typeof sc[key] === 'string' && sc[key].trim().length >= 40) {
        return cleanText(sc[key]);
      }
    }
    if (Array.isArray(sc.sections) && sc.sections.length) {
      const joined = sc.sections
        .map((dict) => {
          const t = dict.title || dict.heading || '';
          const b = dict.content || dict.text || '';
          if (!b) return '';
          return t ? `【${t}】\n${b}` : b;
        })
        .filter(Boolean)
        .join('\n\n');
      if (joined.length >= 40) return cleanText(joined);
    }
  }
  if (Array.isArray(result && result.content)) {
    const joined = result.content
      .map((c) => c.text || '')
      .join('\n')
      .trim();
    if (joined.length >= 120) return cleanText(joined);
  }
  return null;
}

function extractContentText(result) {
  if (!result || !Array.isArray(result.content)) return '';
  return result.content
    .map((c) => c.text || '')
    .filter(Boolean)
    .join('\n');
}

function extractMarkdownLinks(text) {
  const re = /https:\/\/www\.pkulaw\.com\/[^\s)]+/g;
  return String(text || '').match(re) || [];
}

class PKULawClient {
  constructor({ settingsStore, fetchImpl = global.fetch } = {}) {
    this.settingsStore = settingsStore;
    this.fetchImpl = fetchImpl;
    this.caseCache = new Map();
    this.fullTextCache = new Map();
    this.lawCache = new Map();
    this.sessionIDs = new Map();
  }

  clearCaches() {
    this.caseCache.clear();
    this.fullTextCache.clear();
    this.lawCache.clear();
    this.sessionIDs.clear();
  }

  getToken() {
    const saved = this.settingsStore.getSecret('pkulaw_token');
    if (saved) return saved;
    if (process.env.PKULAW_MCP_TOKEN) {
      return String(process.env.PKULAW_MCP_TOKEN).trim();
    }
    return '';
  }

  getAuthHeader() {
    const trimmed = this.getToken().trim();
    if (!trimmed) return '';
    return trimmed.toLowerCase().startsWith('bearer ') ? trimmed : `Bearer ${trimmed}`;
  }

  isConfigured() {
    return Boolean(this.getAuthHeader());
  }

  getEndpoints() {
    const cfg = this.settingsStore.getPKUConfig();
    return {
      aggURL: cfg.aggURL || DEFAULT_ENDPOINTS.aggURL,
      caseURL: cfg.caseURL || DEFAULT_ENDPOINTS.caseURL,
      semanticCaseURL: cfg.semanticCaseURL || DEFAULT_ENDPOINTS.semanticCaseURL,
      lawURL: cfg.lawURL || DEFAULT_ENDPOINTS.lawURL,
    };
  }

  getConfigSnapshot() {
    const endpoints = this.getEndpoints();
    const token = this.getToken();
    return {
      isConfigured: Boolean(token),
      token,
      ...endpoints,
      defaults: DEFAULT_ENDPOINTS,
    };
  }

  saveConfig({ token, aggURL, caseURL, semanticCaseURL, lawURL }) {
    if (token !== undefined) {
      this.settingsStore.setSecret('pkulaw_token', token);
    }
    this.settingsStore.setPKUConfig({ aggURL, caseURL, semanticCaseURL, lawURL });
    this.clearCaches();
    return this.getConfigSnapshot();
  }

  async sendJSONRPC(endpoint, method, params) {
    const headers = {
      'Content-Type': 'application/json',
      Accept: 'application/json, text/event-stream',
    };
    const auth = this.getAuthHeader();
    if (auth) headers.Authorization = auth;
    const sid = this.sessionIDs.get(endpoint);
    if (sid) headers['Mcp-Session-Id'] = sid;

    const payload = {
      jsonrpc: '2.0',
      id: Math.floor(Math.random() * 999999) + 1,
      method,
      params,
    };

    const resp = await this.fetchImpl(endpoint, {
      method: 'POST',
      headers,
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(22000),
    });

    const respSid = resp.headers.get('mcp-session-id') || resp.headers.get('Mcp-Session-Id');
    if (respSid) {
      this.sessionIDs.set(endpoint, respSid);
    }

    const rawText = await resp.text();
    if (!resp.ok) {
      const err = new Error(`北大法宝网关响应 HTTP ${resp.status} ${rawText.slice(0, 200)}`);
      err.statusCode = resp.status;
      throw err;
    }

    // 优先尝试直接 JSON
    try {
      const jsonObj = JSON.parse(rawText);
      if (jsonObj.error && jsonObj.error.message) {
        throw new Error(jsonObj.error.message);
      }
      if (jsonObj.result && typeof jsonObj.result === 'object') {
        return jsonObj.result;
      }
    } catch (e) {
      if (e && e.message && !rawText.includes('data:') && !e.message.includes('JSON')) {
        throw e;
      }
    }

    // 解析 SSE data: 多行流
    let sseBuffer = [];
    let lastResult = null;
    const flush = () => {
      if (!sseBuffer.length) return;
      const joined = sseBuffer.join('\n');
      sseBuffer = [];
      try {
        const obj = JSON.parse(joined);
        if (obj.error && obj.error.message) {
          throw new Error(obj.error.message);
        }
        if (obj.result && typeof obj.result === 'object') {
          lastResult = obj.result;
        }
      } catch (err) {
        if (err && err.message && !err.message.includes('JSON')) throw err;
      }
    };

    for (const rawLine of rawText.split(/\r?\n/)) {
      const trimmed = rawLine.trim();
      if (!trimmed) {
        flush();
        if (lastResult) return lastResult;
      } else if (trimmed.startsWith('data:')) {
        sseBuffer.push(trimmed.slice(5).trim());
      }
    }
    flush();
    if (lastResult) return lastResult;

    throw new Error('无法解析法宝 MCP 响应');
  }

  async callMCPTool(endpoint, toolName, args = {}) {
    try {
      return await this.sendJSONRPC(endpoint, 'tools/call', {
        name: toolName,
        arguments: args,
      });
    } catch (err) {
      const code = err && err.statusCode;
      const msg = String((err && err.message) || '').toLowerCase();
      if (code === 400 || code === 404 || msg.includes('session')) {
        try {
          await this.sendJSONRPC(endpoint, 'initialize', {
            protocolVersion: '2025-03-26',
            capabilities: {},
            clientInfo: { name: 'CaseReaderCN', version: '0.4.0' },
          });
        } catch (_) {}
        return await this.sendJSONRPC(endpoint, 'tools/call', {
          name: toolName,
          arguments: args,
        });
      }
      throw err;
    }
  }

  async checkAccountStatus() {
    if (!this.isConfigured()) {
      return '未检测到 Authorization Token';
    }
    const { aggURL } = this.getEndpoints();
    try {
      const res = await this.callMCPTool(aggURL, 'list_entitlements', {});
      const sc = res && res.structuredContent;
      if (sc && typeof sc === 'object') {
        const total = Number(sc.total_count || 0);
        const on = Number(sc.turned_on_count || 0);
        const items = Array.isArray(sc.items) ? sc.items : [];
        const hasDocContent = items.some((it) => {
          const sid = String(it.server_id || '').toLowerCase();
          const title = String(it.title || '');
          return (sid.includes('doc') && !sid.includes('link')) || title.includes('正文');
        });
        const docNote = hasDocContent
          ? '含法宝正文接口'
          : '已开启案例结构化全文与语义全文检索';
        return `连接正常 · 已开启 ${on}/${total} 项法宝 MCP 服务（${docNote}）`;
      }
      const firstLine = extractContentText(res).split('\n')[0];
      if (firstLine) return `连接正常 · ${firstLine}`;
      return '北大法宝网关连接成功';
    } catch (err) {
      const test = await this.performKeywordCaseSearch(
        { case_number: '（2021）最高法知民终824号', page_size: 1 },
        ''
      );
      if (!test.errorMessage) {
        return `案例与法条网关连接正常（聚合网关提示：${err.message}）`;
      }
      return `连接失败：${err.message}`;
    }
  }

  async lookupLawArticle(lawName, articleRaw) {
    const cleanLaw = String(lawName || '')
      .replace(/[《》]/g, '')
      .trim();
    let cleanArt = String(articleRaw || '').trim();
    if (!cleanArt.startsWith('第') && cleanArt.includes('之')) {
      cleanArt = `第${cleanArt}`;
      if (!cleanArt.includes('条')) {
        cleanArt = cleanArt.replace('之', '条之');
      }
    }
    const cacheKey = `${cleanLaw}#${cleanArt}`;
    if (this.lawCache.has(cacheKey)) return this.lawCache.get(cacheKey);
    if (!this.isConfigured()) {
      return {
        lawTitle: cleanLaw,
        articleLabel: cleanArt,
        content: '',
        timeliness: '',
        documentNo: '',
        url: '',
        error: '未配置北大法宝 MCP 凭证，可在「设置」中填入 Token',
      };
    }

    const { lawURL } = this.getEndpoints();
    try {
      const result = await this.callMCPTool(lawURL, 'get_law_article', {
        law_title: cleanLaw,
        article_number: cleanArt,
      });
      const sc = result && result.structuredContent;
      if (sc && typeof sc.article_content === 'string' && sc.article_content.trim()) {
        let url = '';
        if (sc.citation && sc.citation.url) {
          url = String(sc.citation.url).replace(/\.0$/, '');
        } else if (sc.gid) {
          url = `https://www.pkulaw.com/chl/${sc.gid}.html?way=mcp`;
        }
        const out = {
          lawTitle: sc.law_title || cleanLaw,
          articleLabel: sc.article_label || cleanArt,
          content: sc.article_content,
          timeliness: sc.timeliness || '',
          documentNo: sc.document_no || '',
          url,
          error: '',
        };
        this.lawCache.set(cacheKey, out);
        return out;
      }
      const msg = extractContentText(result).split('\n')[0] || '未查到对应现行条文';
      return {
        lawTitle: cleanLaw,
        articleLabel: cleanArt,
        content: '',
        timeliness: '',
        documentNo: '',
        url: '',
        error: msg,
      };
    } catch (err) {
      return {
        lawTitle: cleanLaw,
        articleLabel: cleanArt,
        content: '',
        timeliness: '',
        documentNo: '',
        url: '',
        error: err.message || '法条查询失败',
      };
    }
  }

  async performKeywordCaseSearch(args, fallbackCaseNo = '') {
    const { caseURL } = this.getEndpoints();
    try {
      const result = await this.callMCPTool(caseURL, 'search_cases_by_keyword', args);
      if (result && result.isError) {
        return {
          totalCount: 0,
          items: [],
          errorMessage: extractContentText(result) || '法宝接口返回错误',
        };
      }
      const sc = result && result.structuredContent;
      if (!sc || typeof sc !== 'object') {
        const txt = extractContentText(result);
        return { totalCount: 0, items: [], errorMessage: txt ? null : '无结构化响应' };
      }
      const total = Number(sc.total_count || 0);
      const rawItems = Array.isArray(sc.items) ? sc.items : [];
      const links = extractMarkdownLinks(extractContentText(result));
      const parsedItems = rawItems.map((it) => parseKeywordCaseItem(it, fallbackCaseNo, links));
      return {
        totalCount: Math.max(total, parsedItems.length),
        items: parsedItems,
        errorMessage: null,
      };
    } catch (err) {
      return { totalCount: 0, items: [], errorMessage: err.message };
    }
  }

  async performSemanticCaseSearch(text, size = 6) {
    const clean = String(text || '').trim().slice(0, 200);
    if (clean.length < 2) return { totalCount: 0, items: [], errorMessage: null };
    const { semanticCaseURL } = this.getEndpoints();
    try {
      const result = await this.callMCPTool(semanticCaseURL, 'search_cases', {
        text: clean,
        size,
      });
      const sc = result && result.structuredContent;
      if (!sc || typeof sc !== 'object') {
        return { totalCount: 0, items: [], errorMessage: null };
      }
      const authCases = Array.isArray(sc.authoritative_cases) ? sc.authoritative_cases : [];
      const ordCases = Array.isArray(sc.ordinary_cases) ? sc.ordinary_cases : [];
      const parsed = [...authCases, ...ordCases].map(parseSemanticCaseItem);
      return { totalCount: parsed.length, items: parsed, errorMessage: null };
    } catch (err) {
      return { totalCount: 0, items: [], errorMessage: err.message };
    }
  }

  async lookupCase(caseNo) {
    const cleanNo = String(caseNo || '').trim();
    if (!cleanNo) {
      return { totalCount: 0, items: [], errorMessage: '案号为空' };
    }
    const cacheKey = `no:${cleanNo}`;
    if (this.caseCache.has(cacheKey)) return this.caseCache.get(cacheKey);
    if (!this.isConfigured()) {
      return {
        totalCount: 0,
        items: [],
        errorMessage: '未配置北大法宝 MCP 凭证，请在「设置」中填入',
      };
    }
    const resp = await this.performKeywordCaseSearch(
      { case_number: cleanNo, page_size: 5 },
      cleanNo
    );
    if (!resp.errorMessage) this.caseCache.set(cacheKey, resp);
    return resp;
  }

  async searchCasesUniversal(query) {
    const q = String(query || '').trim();
    if (!q) {
      return { totalCount: 0, items: [], errorMessage: '请输入案号、标题或争议焦点关键词' };
    }
    const cacheKey = `uni:${q}`;
    if (this.caseCache.has(cacheKey)) return this.caseCache.get(cacheKey);
    if (!this.isConfigured()) {
      return {
        totalCount: 0,
        items: [],
        errorMessage: '未配置北大法宝 MCP 凭证，请在「设置」中填入',
      };
    }

    if (/[（(]?[12][09][0-9]{2}[）)]?.*号/.test(q)) {
      const byNo = await this.lookupCase(q);
      if (byNo.items.length) return byNo;
    }

    const [semResp, kwResp] = await Promise.all([
      this.performSemanticCaseSearch(q, 6),
      this.performKeywordCaseSearch({ fulltext: q.slice(0, 38), page_size: 5 }, ''),
    ]);

    const merged = [];
    const byKey = new Map();
    for (const item of [...kwResp.items, ...semResp.items]) {
      const key = item.gid || `${item.caseNumber}#${item.title}`;
      if (byKey.has(key)) {
        const idx = byKey.get(key);
        merged[idx] =
          item.assembledFullText.length > merged[idx].assembledFullText.length
            ? mergeCaseItems(item, merged[idx])
            : mergeCaseItems(merged[idx], item);
      } else {
        byKey.set(key, merged.length);
        merged.push(item);
      }
    }

    const errorMessage = merged.length ? null : kwResp.errorMessage || semResp.errorMessage;
    const out = {
      totalCount: Math.max(kwResp.totalCount, merged.length),
      items: merged,
      errorMessage,
    };
    if (!errorMessage) this.caseCache.set(cacheKey, out);
    return out;
  }

  // MARK: - 三级全文获取机制（get_document_content -> mcp-case 结构段 -> mcp-case-search-service 语义全文）
  async fetchFullText(item) {
    const cacheKey = item.gid || item.id;
    if (this.fullTextCache.has(cacheKey)) return this.fullTextCache.get(cacheKey);
    if (!this.isConfigured()) {
      return {
        item: finalizeCaseItem(item),
        sourceLabel: '',
        note: null,
        errorMessage: '未配置北大法宝 MCP 凭证',
      };
    }

    let enriched = finalizeCaseItem(item);
    let docContentNote = null;
    const { aggURL } = this.getEndpoints();

    // 第一级：get_document_content(gid)
    if (enriched.gid) {
      try {
        const res = await this.callMCPTool(aggURL, 'get_document_content', {
          gid: enriched.gid,
        });
        if (!res?.isError) {
          const docBody = extractFullDocumentBody(res);
          if (docBody && docBody.length >= 60) {
            const sections = enriched.sections.length
              ? enriched.sections
              : splitRawJudgmentIntoSections(docBody);
            enriched = finalizeCaseItem({
              ...enriched,
              rawFullText: docBody,
              sections,
            });
            const out = {
              item: enriched,
              sourceLabel: '北大法宝全文接口（get_document_content）',
              note: null,
              errorMessage: null,
            };
            this.fullTextCache.set(cacheKey, out);
            return out;
          }
        }
      } catch (err) {
        const desc = String(err.message || '');
        if (desc.includes('403') || desc.includes('900906') || desc.includes('900908')) {
          docContentNote =
            '当前法宝密钥未单独开通 get_document_content 原始版式接口，已自动通过法宝案例 MCP 组装完整裁判结构正文。';
        }
      }
    }

    // 第二级：mcp-case 补齐 8 大裁判段落
    if (enriched.sections.length <= 2 && enriched.caseNumber) {
      const kw = await this.performKeywordCaseSearch(
        { case_number: enriched.caseNumber, page_size: 3 },
        enriched.caseNumber
      );
      const hit =
        kw.items.find(
          (x) =>
            (enriched.gid && x.gid === enriched.gid) || x.caseNumber === enriched.caseNumber
        ) || kw.items[0];
      if (hit) {
        enriched = mergeCaseItems(enriched, hit);
      }
    }

    // 第三级：mcp-case-search-service 语义案例库全文补齐
    if (!enriched.hasFullText) {
      const queryText = [enriched.caseNumber, enriched.title].filter(Boolean).join(' ');
      if (queryText.length >= 2) {
        const sem = await this.performSemanticCaseSearch(queryText, 5);
        const hit = sem.items.find(
          (x) =>
            (enriched.gid && x.gid === enriched.gid) ||
            (enriched.caseNumber &&
              normalizeCaseNoKey(x.caseNumber) === normalizeCaseNoKey(enriched.caseNumber)) ||
            x.title === enriched.title
        );
        if (hit) {
          enriched = mergeCaseItems(hit, enriched);
        }
      }
    }

    if (enriched.hasFullText) {
      const src =
        enriched.rawFullText.length >= 120 && enriched.sections.length <= 1
          ? '北大法宝权威案例全文'
          : `北大法宝裁判结构化全文（共 ${enriched.sections.length} 节 · ${enriched.assembledFullText.length} 字）`;
      const out = {
        item: enriched,
        sourceLabel: src,
        note: docContentNote,
        errorMessage: null,
      };
      this.fullTextCache.set(cacheKey, out);
      return out;
    }

    return {
      item: enriched,
      sourceLabel: '北大法宝题录',
      note: docContentNote,
      errorMessage: '该篇文书在法宝公开接口中仅含题录摘要，可点击「法宝网页」核阅原始页面。',
    };
  }
}

module.exports = {
  DEFAULT_ENDPOINTS,
  cleanText,
  splitRawJudgmentIntoSections,
  finalizeCaseItem,
  mergeCaseItems,
  PKULawClient,
};
