'use strict';

/**
 * 人民法院案例库结构化解析器（1:1 对应 Sources/CaseReaderCN/CaseLibraryParser.swift）
 */

const { CaseCategory, ParaKind, resolveCategory } = require('./models');
const { CiteKind, CitationEngine } = require('./citations');

const FIELD_NAMES = new Set([
  '标题',
  '入库编号',
  '一级分类',
  '二级分类',
  '庭审',
  '所属地区',
  '法院名称',
  '案件证号',
  '基本案情',
  '裁决要旨',
  '裁判结果',
  '裁判理由',
  '关键词',
  '关联索引',
  '裁判要旨',
  '案例类型',
  '入库日期',
  '省份',
  '终审日期',
]);

function looksLikeCaseLibrary(text) {
  const s = String(text || '');
  const head = s.slice(0, 600);
  return (
    head.startsWith('标题：') ||
    head.startsWith('标题:') ||
    (head.includes('入库编号：') &&
      (s.includes('关联索引：') || s.includes('裁决要旨：') || s.includes('裁判要旨：')))
  );
}

function decodeHTMLEntities(str) {
  const s = String(str || '');
  if (!s.includes('&')) return s;
  return s
    .replace(/&nbsp;/g, ' ')
    .replace(/&#160;/g, ' ')
    .replace(/&ldquo;/g, '“')
    .replace(/&rdquo;/g, '”')
    .replace(/&lsquo;/g, '‘')
    .replace(/&rsquo;/g, '’')
    .replace(/&mdash;/g, '—')
    .replace(/&hellip;/g, '…')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&');
}

function cleanInline(s) {
  return decodeHTMLEntities(s)
    .replace(/\s+/g, ' ')
    .replace(/^[ \t\n\r\u3000\u00A0]+|[ \t\n\r\u3000\u00A0]+$/g, '');
}

function normalizeCaseNo(s) {
  if (!s || s === '--' || s === '-') return '';
  return s.replace(/\(/g, '（').replace(/\)/g, '）');
}

function cleanDate(raw) {
  const t = String(raw || '').trim();
  if (!t || t === 'None' || t === 'NULL' || t === '--') return '';
  if (t.length >= 10 && /^\d{4}-\d{2}-\d{2}$/.test(t.slice(0, 10))) {
    const d = t.slice(0, 10);
    return d === '1900-01-01' ? '' : d;
  }
  return t;
}

function isValidContent(s) {
  const t = String(s || '').trim();
  return Boolean(t && t !== '--' && t !== '—' && t !== '-' && t !== '无' && t !== '略');
}

function trimCJKSpaces(str) {
  return String(str || '').replace(/^[ \t\u3000\u00A0]+|[ \t\u3000\u00A0]+$/g, '');
}

function htmlToParagraphs(html) {
  const rawHtml = String(html || '');
  if (!rawHtml) return [];
  let s = rawHtml.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  s = s.replace(/<br\s*\/?>/gi, '\n');
  s = s.replace(/<\/p\s*>/gi, '\n');
  s = s.replace(/<p[^>]*>/gi, '\n');
  s = s.replace(/<[^>]{1,120}>/g, '');
  s = decodeHTMLEntities(s);
  s = s.replace(/######/g, '\n');
  s = s.replace(/([。！？；”])\s*\u3000{2,}/g, '$1\n');

  const out = [];
  for (const raw of s.split('\n')) {
    const cleaned = trimCJKSpaces(raw);
    if (isValidContent(cleaned)) {
      out.push(cleaned);
    }
  }
  return out;
}

function htmlToRelatedLines(raw) {
  const input = String(raw || '');
  if (!input) return [];
  let s = input.replace(/######/g, '\n');
  s = s.replace(/<br\s*\/?>/gi, '\n');
  s = s.replace(/<\/p\s*>/gi, '\n');
  s = s.replace(/<p[^>]*>/gi, '\n');
  s = s.replace(/<[^>]{1,120}>/g, '');
  s = decodeHTMLEntities(s);
  s = s.replace(/\s+(一审|二审|再审|重审|复核|执行|原审)[：:]/g, '\n$1：');

  const out = [];
  for (const line of s.split('\n')) {
    const t = trimCJKSpaces(line.replace(/\s{2,}/g, ' '));
    if (isValidContent(t)) {
      out.push(t);
    }
  }
  return out;
}

function splitTxtSection(raw, isHolding) {
  if (!isValidContent(raw)) return [];
  let s = decodeHTMLEntities(raw).replace(/\r\n/g, '\n').replace(/######/g, '\n');

  if (isHolding) {
    s = s.replace(/([。；])\s*([0-9]{1,2}[.、．])/g, '$1\n$2');
  } else {
    s = s.replace(
      /([。！？；”])\s+(?=(原告|被告|上诉人|被上诉人|申请人|被申请人|第三人|公诉机关|辩护人|法院经审理查明|一审法院|二审法院|再审法院|法院生效裁判认为|本院认为|经审理查明|裁判结果|综上[，,]|综上所述|首先[，,]|其次[，,]|再次[，,]|最后[，,]))/g,
      '$1\n'
    );
    s = s.replace(/([。！？])\s{1,4}(?=[^\s0-9a-zA-Z）)”》])/g, '$1\n');
  }

  const out = [];
  for (const line of s.split('\n')) {
    const t = trimCJKSpaces(line);
    if (isValidContent(t)) out.push(t);
  }
  return out;
}

function extractLatestDate(related) {
  const re = /(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日/g;
  let last = null;
  let m;
  while ((m = re.exec(String(related || ''))) !== null) {
    last = m;
  }
  if (!last) return '';
  const y = last[1];
  const mo = String(parseInt(last[2], 10) || 1).padStart(2, '0');
  const d = String(parseInt(last[3], 10) || 1).padStart(2, '0');
  return `${y}-${mo}-${d}`;
}

function splitField(line) {
  for (const sep of ['：', ':']) {
    const idx = line.indexOf(sep);
    if (idx > 0) {
      const name = line.slice(0, idx).trim();
      if (FIELD_NAMES.has(name)) {
        return [name, line.slice(idx + sep.length).trim()];
      }
    }
  }
  return null;
}

function extractLawRefs(text) {
  const s = String(text || '');
  if (!s) return [];
  const out = [];
  const seen = new Set();
  for (const c of CitationEngine.scan(s)) {
    if (c.kind === CiteKind.STATUTE) {
      const full = c.canonicalArticleOnly;
      if (!seen.has(full)) {
        seen.add(full);
        out.push(full);
      }
    }
  }
  return out;
}

function extractCaseRefs(text) {
  const s = String(text || '');
  if (!s) return [];
  const out = [];
  const seen = new Set();
  const re = /[（(]\d{4}[）)][^号，,。；;）)\s]{2,30}号/g;
  let m;
  while ((m = re.exec(s)) !== null) {
    const norm = m[0].replace(/\(/g, '（').replace(/\)/g, '）');
    if (!seen.has(norm)) {
      seen.add(norm);
      out.push(norm);
    }
  }
  return out;
}

function extractHistoryLines(relatedIndex) {
  const s = String(relatedIndex || '');
  if (!s) return [];
  return htmlToRelatedLines(s).filter(
    (line) =>
      /^(一审|二审|再审|重审|复核|执行|原审|提审)[：:]/.test(line) ||
      (!line.startsWith('《') && line.includes('人民法院') && line.includes('号'))
  );
}

function assembleSections(p, { holdingLines, factsLines, resultLines, reasoningLines, relatedLines }) {
  p.paragraphs = [];
  function appendSection(heading, lines) {
    const valid = lines.filter(isValidContent);
    if (!valid.length) return;
    p.paragraphs.push({ kind: ParaKind.H2, text: heading });
    for (const line of valid) {
      p.paragraphs.push({ kind: ParaKind.BODY, text: line });
    }
  }

  appendSection('裁判要旨', holdingLines);
  appendSection('基本案情', factsLines);
  appendSection('裁判结果', resultLines);
  appendSection('裁判理由', reasoningLines);
  appendSection('关联索引', relatedLines);

  p.fullBodyText = [p.basicFacts, p.result, p.reasoning].filter(Boolean).join('\n');
  p.lawRefs = extractLawRefs(`${p.relatedIndex}\n${p.reasoning}`);
  p.caseRefs = extractCaseRefs(p.relatedIndex);
}

function parseFromDB({
  refNo = '',
  category = '',
  subCategory = '',
  title = '',
  court = '',
  judgeDateRaw = '',
  caseNo = '',
  instance = '',
  entryDateRaw = '',
  region = '',
  guidingRaw = '',
  keywordsRaw = '',
  holdingHTML = '',
  factsHTML = '',
  resultHTML = '',
  reasoningHTML = '',
  relatedHTML = '',
}) {
  const p = {
    refNo: cleanInline(refNo),
    title: cleanInline(title),
    court: cleanInline(court),
    caseNo: normalizeCaseNo(cleanInline(caseNo)),
    instance: cleanInline(instance),
    region: cleanInline(region),
    judgeDate: cleanDate(judgeDateRaw),
    entryDate: cleanDate(entryDateRaw),
    isGuiding: false,
    keywords: cleanInline(keywordsRaw),
    subCategory: cleanInline(subCategory),
    category: '',
    basicFacts: '',
    holding: '',
    result: '',
    reasoning: '',
    relatedIndex: '',
    paragraphs: [],
    fullBodyText: '',
    lawRefs: [],
    caseRefs: [],
  };

  const g = String(guidingRaw || '').replace(/'/g, '').trim();
  p.isGuiding = g === '1' || p.title.includes('指导性案例');

  const resolvedCat = resolveCategory({
    rawCategory: category,
    caseNo: p.caseNo,
    title: p.title,
    subCategory: p.subCategory,
    keywords: p.keywords,
  });
  p.category = resolvedCat === CaseCategory.OTHER ? cleanInline(category) : resolvedCat;

  const holdingLines = htmlToParagraphs(holdingHTML);
  const factsLines = htmlToParagraphs(factsHTML);
  const resultLines = htmlToParagraphs(resultHTML);
  const reasoningLines = htmlToParagraphs(reasoningHTML);
  const relatedLines = htmlToRelatedLines(relatedHTML);

  p.holding = holdingLines.join('\n');
  p.basicFacts = factsLines.join('\n');
  p.result = resultLines.join('\n');
  p.reasoning = reasoningLines.join('\n');
  p.relatedIndex = relatedLines.join('\n');

  assembleSections(p, { holdingLines, factsLines, resultLines, reasoningLines, relatedLines });
  return p;
}

function parse(text) {
  const p = {
    title: '',
    refNo: '',
    category: '',
    subCategory: '',
    instance: '',
    region: '',
    court: '',
    caseNo: '',
    judgeDate: '',
    entryDate: '',
    isGuiding: false,
    basicFacts: '',
    holding: '',
    result: '',
    reasoning: '',
    keywords: '',
    relatedIndex: '',
    paragraphs: [],
    fullBodyText: '',
    lawRefs: [],
    caseRefs: [],
  };

  let currentField = null;
  const buffers = {};

  for (const rawLine of String(text || '').split(/\r?\n/)) {
    const line = rawLine.trim();
    const pair = splitField(line);
    if (pair) {
      currentField = pair[0];
      if (!buffers[currentField]) buffers[currentField] = [];
      buffers[currentField].push(pair[1]);
    } else if (line && currentField) {
      if (!buffers[currentField]) buffers[currentField] = [];
      buffers[currentField].push(line);
    }
  }

  const joined = (name) => (buffers[name] || []).join('\n').trim();

  p.title = cleanInline(joined('标题'));
  p.refNo = cleanInline(joined('入库编号'));
  p.subCategory = cleanInline(joined('二级分类'));
  p.instance = cleanInline(joined('庭审'));
  p.region = cleanInline(joined('所属地区') || joined('省份'));
  p.court = cleanInline(joined('法院名称'));
  p.caseNo = normalizeCaseNo(cleanInline(joined('案件证号')));
  p.judgeDate = cleanDate(joined('终审日期'));
  p.entryDate = cleanDate(joined('入库日期'));
  p.keywords = cleanInline(joined('关键词'));
  p.isGuiding = p.title.includes('指导性案例') || joined('案例类型').includes('指导');

  const rawCat = joined('一级分类');
  const resolvedCat = resolveCategory({
    rawCategory: rawCat,
    caseNo: p.caseNo,
    title: p.title,
    subCategory: p.subCategory,
    keywords: p.keywords,
  });
  p.category = resolvedCat === CaseCategory.OTHER ? cleanInline(rawCat) : resolvedCat;

  const rawHolding = joined('裁决要旨') || joined('裁判要旨');
  const holdingLines = splitTxtSection(rawHolding, true);
  const factsLines = splitTxtSection(joined('基本案情'), false);
  const resultLines = splitTxtSection(joined('裁判结果'), false);
  const reasoningLines = splitTxtSection(joined('裁判理由'), false);
  const relatedLines = htmlToRelatedLines(joined('关联索引'));

  p.holding = holdingLines.join('\n');
  p.basicFacts = factsLines.join('\n');
  p.result = resultLines.join('\n');
  p.reasoning = reasoningLines.join('\n');
  p.relatedIndex = relatedLines.join('\n');

  if (!p.judgeDate) {
    p.judgeDate = extractLatestDate(p.relatedIndex);
  }

  assembleSections(p, { holdingLines, factsLines, resultLines, reasoningLines, relatedLines });
  return p;
}

const CaseLibraryParser = {
  looksLikeCaseLibrary,
  parseFromDB,
  parse,
  htmlToParagraphs,
  htmlToRelatedLines,
  splitTxtSection,
  decodeHTMLEntities,
  extractLawRefs,
  extractCaseRefs,
  extractHistoryLines,
};

module.exports = {
  CaseLibraryParser,
};
