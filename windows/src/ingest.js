'use strict';

/**
 * 外部法律文书解析与人民法院案例库目录同步引擎
 * （1:1 对应 Sources/CaseReaderCN/Ingest.swift & CaseLibraryImporter.swift，纯跨平台 Node 实现，零 macOS Process 依赖）
 */

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const JSZip = require('jszip');
const { PDFParse } = require('pdf-parse');
const { Database } = require('node-sqlite3-wasm');

const {
  CaseCategory,
  ParaKind,
  resolveCategory,
  detectDocKind,
  isHeadingKind,
} = require('./models');
const { CitationEngine } = require('./citations');
const { CaseLibraryParser } = require('./parser');
const { HTMLBuilder } = require('./html-builder');

const SUPPORTED_EXTENSIONS = new Set([
  'pdf',
  'docx',
  'doc',
  'txt',
  'md',
  'markdown',
  'rtf',
  'text',
]);

// FNV-1a 64-bit 稳定哈希（与 CaseLibraryImporter.stableID 完全一致）
function stableCaseID(seed) {
  let h = 0xcbf29ce484222325n;
  const bytes = Buffer.from(String(seed || ''), 'utf8');
  for (const b of bytes) {
    h ^= BigInt(b);
    h = BigInt.asUintN(64, h * 0x100000001b3n);
  }
  return h.toString(16).padStart(16, '0');
}

function sha256Hex(str) {
  return crypto.createHash('sha256').update(String(str || ''), 'utf8').digest('hex');
}

function fingerprintText(s) {
  return sha256Hex(String(s || '').slice(0, 200000));
}

function stableFileDocID(filePath, fp) {
  return sha256Hex(`${filePath}${fp}`).slice(0, 16);
}

// MARK: - DOCX XML 解析
function decodeXMLEntities(s) {
  if (!s || !s.includes('&')) return s || '';
  return s
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&');
}

function extractDocxXMLText(xmlString) {
  if (!xmlString) return '';
  let xml = String(xmlString)
    .replace(/<w:p>/g, '<w:p ')
    .replace(/<w:tab\s*\/>/g, ' ')
    .replace(/<w:br[^>]*\/>/g, '\n')
    .replace(/<w:cr[^>]*\/>/g, '\n');

  const out = [];
  const paraSplit = xml.split('<w:p ');
  for (let i = 1; i < paraSplit.length; i++) {
    let body = paraSplit[i];
    const closeIdx = body.indexOf('</w:p>');
    if (closeIdx >= 0) body = body.slice(0, closeIdx);
    const hasFirstLineIndent = /<w:ind\b[^>]*\bw:(?:firstLine|firstLineChars)=["']?[1-9]/.test(body);
    let text = '';
    const re = /<w:t[^>]*>([^<]*)<\/w:t>/g;
    let m;
    while ((m = re.exec(body)) !== null) {
      text += decodeXMLEntities(m[1]);
    }
    if (hasFirstLineIndent && text.trim() && !text.startsWith('\u3000')) {
      text = '\u3000\u3000' + text;
    }
    out.push(text);
  }
  return out.join('\n');
}

async function extractDOCX(filePath) {
  const buf = fs.readFileSync(filePath);
  const zip = await JSZip.loadAsync(buf);
  const docXmlFile = zip.file('word/document.xml');
  if (!docXmlFile) {
    throw new Error('DOCX 缺少 word/document.xml');
  }
  const xml = await docXmlFile.async('string');
  return extractDocxXMLText(xml);
}

async function extractPDF(filePath) {
  const buf = fs.readFileSync(filePath);
  const parser = new PDFParse({ data: buf });
  try {
    const res = await parser.getText();
    const text = (res && res.text) || '';
    const pageCount = (res && res.total) || 0;
    return { text, pageCount };
  } finally {
    try {
      await parser.destroy();
    } catch (_) {
      // ignore cleanup errors
    }
  }
}

function extractRTF(filePath) {
  const raw = fs.readFileSync(filePath, 'latin1');
  // 处理 Unicode 转义 \uN? 与段换行 \par
  let out = raw
    .replace(/\\par\b\s*/g, '\n')
    .replace(/\\line\b\s*/g, '\n')
    .replace(/\\tab\b\s*/g, ' ')
    .replace(/\\u(-?\d+)\??/g, (_, code) => {
      let n = parseInt(code, 10);
      if (n < 0) n += 65536;
      return String.fromCharCode(n);
    });
  out = out
    .replace(/\{\\\*[^{}]*\}/g, '')
    .replace(/\\'[0-9a-fA-F]{2}/g, '')
    .replace(/\\[a-zA-Z]+-?\d*\s?/g, '')
    .replace(/[{}]/g, '');
  return out;
}

// MARK: - Markdown 清洗
function markdownToPlain(md) {
  let s = String(md || '').replace(/\r\n/g, '\n');
  s = s.replace(/^```[a-zA-Z]*\s*$/gm, '');
  s = s.replace(/!\[[^\]]*\]\([^)]*\)/g, '');
  s = s.replace(/\[([^\]]*)\]\([^)]*\)/g, '$1');
  s = s.replace(/^#{1,6}\s*/gm, '');
  s = s.replace(/^>\s?/gm, '');
  s = s.replace(/^[-*+]\s+/gm, '');
  s = s.replace(/^([-*_]\s*){3,}$/gm, '');
  s = s.replace(/<[^>]{1,80}>/g, '');
  s = s.replace(/\*\*/g, '').replace(/__/g, '');
  s = s.replace(/^\s*\|/gm, '');
  s = s.replace(/\|---/g, '|');
  return s;
}

// MARK: - 文本规范化（TextCleaner）
function isCJKChar(ch) {
  if (!ch) return false;
  const code = ch.codePointAt(0);
  return (
    (code >= 0x4e00 && code <= 0x9fff) ||
    (code >= 0x3400 && code <= 0x4dbf) ||
    (code >= 0x3000 && code <= 0x303f) ||
    (code >= 0xff00 && code <= 0xffef)
  );
}

function isDigitChar(ch) {
  if (!ch) return false;
  const code = ch.charCodeAt(0);
  return code >= 0x30 && code <= 0x39;
}

function deSpaceCJK(s) {
  const chars = Array.from(s);
  let out = '';
  let i = 0;
  while (i < chars.length) {
    const c = chars[i];
    if (c === ' ' || c === '\u3000') {
      let j = i;
      while (j < chars.length && (chars[j] === ' ' || chars[j] === '\u3000')) j++;
      const prev = out.length ? out[out.length - 1] : null;
      const next = j < chars.length ? chars[j] : null;
      if (prev === null || prev === '\n' || next === null || next === '\n') {
        out += chars.slice(i, j).join('');
        i = j;
        continue;
      }
      if (
        (isCJKChar(prev) && (isCJKChar(next) || isDigitChar(next))) ||
        (isDigitChar(prev) && isCJKChar(next))
      ) {
        i = j;
        continue;
      }
      out += ' ';
      i = j;
      continue;
    }
    out += c;
    i++;
  }
  return out;
}

function stripVendorBoilerplate(s) {
  const junkMarkers = [
    '北大法宝',
    'pkulaw.com',
    '扫描二维码阅读原文',
    '【法宝引证码】',
    '下载日期：',
    'PAGE / NUMPAGES',
    'PAGE/NUMPAGES',
    '法宝快讯',
    '欢迎查看所有产品和服务',
    '专业提供法律信息',
    '正式引用法规条文',
    '原文链接：',
    '©北大法宝',
    '北大法律信息网',
  ];
  const metaLabels = [
    '案由：',
    '案 号：',
    '案号：',
    '审理法官',
    '文书类型',
    '公开类型',
    '审理法院',
    '审结日期',
    '案件类型',
    '审理程序',
    '权责关键词',
    '引用法规',
    '相关法规',
    '案例评析',
  ];

  let lines = s.split('\n').filter((line) => {
    const t = line.trim();
    if (junkMarkers.some((m) => t.includes(m))) return false;
    if (t === '//' || t === '/') return false;
    return true;
  });

  let dropUntil = 0;
  let metaCount = 0;
  const checkCount = Math.min(20, lines.length);
  for (let i = 0; i < checkCount; i++) {
    const t = lines[i].trim();
    if (metaLabels.some((m) => t.includes(m))) {
      metaCount += 1;
      dropUntil = i + 1;
    }
  }
  if (metaCount >= 3) {
    lines = lines.slice(Math.min(dropUntil, lines.length));
  }
  return lines.join('\n');
}

function stripRunningFurniture(s) {
  const lines = s.split('\n');
  const pageNoPatterns = [
    /^\s*[-—–－]?\s*[0-9]{1,4}\s*[-—–－]?\s*$/,
    /^\s*第\s*[0-9]{1,4}\s*页(\s*[,，/]?\s*共\s*[0-9]{1,4}\s*页)?\s*$/,
    /^\s*[0-9]{1,4}\s*\/\s*[0-9]{1,4}\s*$/,
    /^\s*[Pp]age\s*[0-9]{1,4}(\s*of\s*[0-9]{1,4})?\s*$/,
  ];

  const counts = new Map();
  for (const l of lines) {
    const t = l.trim();
    if (t && t.length <= 24) {
      counts.set(t, (counts.get(t) || 0) + 1);
    }
  }

  const out = [];
  for (const l of lines) {
    const t = l.trim();
    if (!t) {
      out.push(l);
      continue;
    }
    let drop = pageNoPatterns.some((pat) => pat.test(t));
    if (!drop && t.length <= 24 && (counts.get(t) || 0) >= 3 && !t.startsWith('（') && !t.startsWith('(')) {
      drop = true;
    }
    if (!drop) out.push(l);
  }
  return out.join('\n');
}

function normalizeText(raw) {
  let s = String(raw || '')
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .replace(/\u2028/g, '\n')
    .replace(/\u2029/g, '\n')
    .replace(/\\t\s*"_blank"/g, '');

  if (s.includes('HYPERLINK')) {
    s = s.replace(/HYPERLINK\s+"[^"]*"\s*(\\t\s+"[^"]*")?/g, '');
    s = s.replace(/\\l\s+"[^"]*"/g, '');
    s = s.replace(/\s*HYPERLINK\s+"[^"]*"(\s*\\t\s*"[^"]*")?/g, '');
  }

  s = s.replace(/\u000C/g, '\n');
  s = s.replace(/[\u200B-\u200D\uFEFF]/g, '');
  s = s.replace(/\t/g, ' ');
  s = stripVendorBoilerplate(s);
  s = stripRunningFurniture(s);
  s = s.replace(/\n{3,}/g, '\n\n');
  s = s.replace(/^[ \t]*[-—–－][ \t]*[0-9]{1,3}[ \t]*[-—–－][ \t]*/gm, '');
  s = deSpaceCJK(s);
  s = s.replace(/(审\s*判\s*长|审\s*判\s*员|书\s*记\s*员|法官助理|人民陪审员)\s*[0-9]{1,2}\s*/g, '$1');
  s = s
    .split('\n')
    .map((line) => line.replace(/[ \u3000]+$/g, ''))
    .join('\n');
  return s.trim();
}

// MARK: - 段落切分与标题识别（ParagraphSplitter & MetaExtractor）
const H2_PATTERNS = [/^[一二三四五六七八九十百零〇]{1,4}、/, /^第[一二三四五六七八九十百零〇]{1,4}[编章]/];
const H3_PATTERNS = [/^[（(][一二三四五六七八九十百零〇]{1,4}[）)]/];
const H4_PATTERNS = [/^[0-9]{1,2}[.、．](?!\d)/, /^[（(][0-9]{1,2}[）)](?!\d)/];
const SIGNATURE_PATTERNS = [
  /^(审\s*判\s*长|审\s*判\s*员|人民陪审员|书\s*记\s*员|法官助理|助理审判员)/,
  /^[二〇零一二三四五六七八九十]{2,6}年[〇零一二三四五六七八九十]{1,3}月[〇零一二三四五六七八九十]{1,3}日$/,
  /^(本件与原本核对无异|本判决为终审判决|本裁定为终审裁定)/,
];
const H1_PATTERNS = [
  /^[民刑行商知]事(判决书|裁定书|调解书)$/,
  /^[民刑行]事(附带民事)?(判决书|裁定书)$/,
  /^(民事|刑事|行政|执行)(判决书|裁定书|调解书)$/,
];
const META_PATTERNS = [
  /^案\s*号[：:]/,
  /^案\s*由[：:]/,
  /^[\u4e00-\u9fa5]{2,16}人民法院$/,
  /^[（(][0-9〇零一二三四五六七八九十]{4}[）)][^\s，。；]{1,26}号$/,
  /^审理(法院|法官|程序|日期)[：:]/,
  /^(上诉人|被上诉人|原审原告|原审被告|原审第三人|第三人|原告|被告|申请人|被申请人|再审申请人|罪犯|被告人|公诉机关|抗诉机关|自诉人|被害人|案外人|异议人|被执行人|法定代表人|负责人|诉讼代表人|委托(诉讼)?代理人|辩护人)[^，。]{0,8}[：:]/,
];
const STARTER_PATTERNS = [
  /^(上诉人|被上诉人|原审原告|原审被告|原审第三人|再申申请人|再审申请人|再审被申请人)[^。]{0,40}(一案|因与|不服|请求|主张)/,
  /^上列/,
  /^(本院|原审法院|一审法院|二审法院|原审|一审)[^。]{0,12}(认为|查明|经审理)/,
  /^经审理查明/,
  /^(上诉人|被上诉人|原审原告|原审被告)[^。]{0,20}(上诉请求|答辩|辩称|称)[：:]/,
  /^上诉请求/,
  /^答辩/,
  /^再审请求/,
  /^综上所述/,
  /^综上/,
  /^据此/,
  /^依照/,
  /^依据/,
  /^(判决|裁定)如下/,
  /^如不服本(判决|裁定)/,
  /^附[：:]/,
  /^关键词/,
  /^裁判要旨/,
  /^【裁判要旨】/,
  /^(一审|二审|原审)?案件受理费/,
  /^本(判决|裁定)为终审/,
  /^(裁判|审理)(日期|法官)/,
];

function isStarter(line) {
  return STARTER_PATTERNS.some((p) => p.test(line));
}

function classifyLine(line) {
  const t = String(line || '').replace(/^[ \u3000]+|[ \u3000]+$/g, '');
  if (!t) return ParaKind.BODY;
  const bare = t.replace(/\s+/g, '');
  if (H1_PATTERNS.some((p) => p.test(bare))) return ParaKind.H1;
  if (META_PATTERNS.some((p) => p.test(t))) return ParaKind.META;
  if (H2_PATTERNS.some((p) => p.test(t))) return ParaKind.H2;
  if (H3_PATTERNS.some((p) => p.test(t))) return ParaKind.H3;
  if (H4_PATTERNS.some((p) => p.test(t))) return ParaKind.H4;
  if (SIGNATURE_PATTERNS.some((p) => p.test(bare))) return ParaKind.SIGNATURE;
  return ParaKind.BODY;
}

function isMostlyCJK(s) {
  let cjk = 0;
  let total = 0;
  for (const ch of s) {
    if (/\s/.test(ch)) continue;
    total++;
    const code = ch.codePointAt(0);
    if ((code >= 0x4e00 && code <= 0x9fff) || (code >= 0x3400 && code <= 0x4dbf)) cjk++;
    if (total > 200) break;
  }
  return total > 0 && cjk * 2 > total;
}

function mergeUnfinished(blocks) {
  const out = [];
  const finalPunct = new Set(['。', '！', '？', '；', '!', '?', ';']);
  for (const b of blocks) {
    if (!out.length) {
      out.push({ ...b });
      continue;
    }
    const prev = out[out.length - 1];
    if (
      isHeadingKind(prev.kind) ||
      isHeadingKind(b.kind) ||
      prev.kind === ParaKind.SIGNATURE ||
      b.kind === ParaKind.SIGNATURE ||
      b.kind === ParaKind.META ||
      isStarter(b.text)
    ) {
      out.push({ ...b });
      continue;
    }
    const p = prev.text.trim();
    const last = p[p.length - 1];
    let looksFinal = finalPunct.has(last);
    if (last === '.' && !/[0-9]\.$/.test(p)) {
      looksFinal = true;
    }
    if (!looksFinal) {
      prev.text += b.text;
    } else {
      out.push({ ...b });
    }
  }
  return out;
}

function demoteFalseHeadings(blocks) {
  return blocks.map((b) => {
    if (b.kind !== ParaKind.H2 && b.kind !== ParaKind.H3 && b.kind !== ParaKind.H4) return b;
    const t = b.text;
    let kind = b.kind;
    if (t.length > 42) kind = ParaKind.BODY;
    const tail = t[t.length - 1];
    if (kind !== ParaKind.BODY && ['。', '；', '，', '、', ',', ';'].includes(tail)) {
      kind = ParaKind.BODY;
    }
    if (kind === ParaKind.H2 && t.includes('第') && t.includes('条') && t.length > 24) {
      kind = ParaKind.BODY;
    }
    return kind === b.kind ? b : { kind, text: t };
  });
}

function splitLongText(s) {
  const out = [];
  let buf = '';
  for (const ch of s) {
    buf += ch;
    if ((ch === '。' || ch === '；' || ch === '\n') && buf.length > 260) {
      const t = buf.trim();
      if (t) out.push({ kind: classifyLine(t), text: t });
      buf = '';
    }
  }
  const rest = buf.trim();
  if (rest) out.push({ kind: classifyLine(rest), text: rest });
  return out;
}

function splitParagraphBlocks(text, mergeContinues = true) {
  const lines = text.split('\n');
  let blocks = [];
  let current = '';
  let currentIsHeading = false;
  const cjk = isMostlyCJK(text);

  function flush() {
    const t = current.replace(/^[ \u3000\n]+|[ \u3000\n]+$/g, '');
    if (t) {
      blocks.push({ kind: classifyLine(t), text: t });
    }
    current = '';
  }

  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed) {
      flush();
      continue;
    }
    const indented = line.startsWith('\u3000') || line.startsWith('  ');
    const kind = classifyLine(trimmed);

    if (kind !== ParaKind.BODY || indented || isStarter(trimmed) || currentIsHeading) {
      flush();
      current = trimmed;
      currentIsHeading = isHeadingKind(kind);
    } else if (!current) {
      current = trimmed;
    } else if (cjk) {
      current = current.endsWith('-') ? current.slice(0, -1) + trimmed : current + trimmed;
    } else {
      current = current.endsWith('-') ? current.slice(0, -1) + trimmed : `${current} ${trimmed}`;
    }
  }
  flush();

  if (mergeContinues) blocks = mergeUnfinished(blocks);
  blocks = demoteFalseHeadings(blocks);

  if (blocks.length <= 2) {
    const joined = blocks.map((b) => b.text).join('\n');
    if (joined.length > 600) {
      blocks = splitLongText(joined);
    }
  }
  return blocks;
}

function extractJudgeDateFromBlocks(blocks) {
  const p1 = /[二〇零一二三四五六七八九十]{2,6}年[〇零一二三四五六七八九十]{1,3}月[〇零一二三四五六七八九十]{1,3}日/;
  let last = '';
  const tail = blocks.slice(-20);
  for (const b of tail) {
    const m = b.text.match(p1);
    if (m) last = m[0];
  }
  if (last) return last;
  const p2 = /[0-9]{4}[-年.][0-9]{1,2}[-月.][0-9]{1,2}日?/;
  for (const b of tail) {
    const m = b.text.match(p2);
    if (m) return m[0];
  }
  return '';
}

function consumeHeader(blocks, fileName) {
  const info = { court: '', docType: '', caseNo: '', cause: '', date: '', title: '' };
  const typeRegex = /^([\u4e00-\u9fa5]{0,16}?(人民法院)?)?(民事|刑事|行政|执行|赔偿)(判决书|裁定书|调解书)$/;
  const typeAnywhere = /(民事|刑事|行政|执行|赔偿)(判决书|裁定书|调解书)/;
  const caseNoRegex = /[（(]\s*[0-9〇零一二三四五六七八九十]{4}\s*[）)][^\s，。；]{1,26}?号/;
  const courtRegex = /^[\u4e00-\u9fa5]{2,14}(人民法院|法院)$/;

  const removeIdx = new Set();
  const scanLimit = Math.min(blocks.length, 10);

  for (let i = 0; i < scanLimit; i++) {
    const t = blocks[i].text.trim();
    const bare = t.replace(/\s+/g, '');

    if (!info.caseNo) {
      const m = bare.match(caseNoRegex);
      if (m) {
        info.caseNo = m[0];
        if (!info.docType) {
          const tm = bare.match(typeAnywhere);
          if (tm) info.docType = tm[0];
        }
        if (bare.length <= info.caseNo.length + info.docType.length + 4) {
          removeIdx.add(i);
          continue;
        }
      }
    }
    if (!info.docType && typeRegex.test(bare)) {
      info.docType = bare;
      removeIdx.add(i);
      continue;
    }
    if (!info.court && t.length <= 22 && courtRegex.test(bare)) {
      info.court = bare;
      removeIdx.add(i);
      continue;
    }
    if (!info.docType && bare.length <= 14) {
      const tm = bare.match(typeAnywhere);
      if (tm) {
        info.docType = tm[0];
        removeIdx.add(i);
        continue;
      }
    }
    if (!info.cause && t.startsWith('案由')) {
      info.cause = t.slice(2).replace(/^[：:\s]+/, '').trim();
      removeIdx.add(i);
    }
  }

  let remaining = blocks.filter((_, idx) => !removeIdx.has(idx));

  if (info.caseNo || info.docType) {
    for (let i = 0; i < Math.min(remaining.length, 3); i++) {
      let t = remaining[i].text.trim();
      let changed = false;
      if (info.caseNo && t.startsWith(info.caseNo)) {
        t = t.slice(info.caseNo.length);
        changed = true;
      }
      if (info.docType && t.startsWith(info.docType)) {
        t = t.slice(info.docType.length);
        changed = true;
      }
      if (changed && t.length > 4) {
        remaining[i] = { ...remaining[i], text: t.trim() };
      }
    }
    remaining = remaining.filter((b) => b.text.trim().length > 0);
  }

  let title = '';
  if (info.court && info.docType) title = info.court + info.docType;
  else if (info.docType) title = info.caseNo ? info.docType + info.caseNo : info.docType;
  else if (info.court) title = info.court;

  if (remaining.length) {
    const first = remaining[0].text.trim();
    if (first.length <= 46 && /^(?!.*。).{4,44}(判决书|裁定书|调解书|决定书)$/.test(first)) {
      remaining = remaining.slice(1);
    }
  }

  info.title = title || fileName;
  info.date = extractJudgeDateFromBlocks(remaining);
  return { info, blocks: remaining };
}

function fallbackTitle(blocks, fileName) {
  const h1 = blocks.find((b) => b.kind === ParaKind.H1);
  if (h1) {
    const t = h1.text.replace(/\s+/g, '');
    if (t.length >= 3) return t;
  }
  for (const b of blocks.slice(0, 6)) {
    if (b.kind !== ParaKind.META) {
      const t = b.text.trim();
      if (t.length >= 4 && t.length <= 60 && !t.includes('：')) return t;
    }
  }
  return fileName;
}

function fallbackCourt(blocks) {
  for (const b of blocks.slice(0, 30)) {
    const m =
      b.text.match(/[\u4e00-\u9fa5]{0,12}(高级|中级|基层)?人民法院/) ||
      b.text.match(/最高人民法院/);
    if (m) return m[0];
  }
  return '';
}

function fallbackCaseNo(blocks) {
  const pat = /[（(]\s*[0-9〇零一二三四五六七八九十]{4}\s*[）)][^\s，。；]{1,24}?号/;
  for (const b of blocks.slice(0, 40)) {
    const m = b.text.match(pat);
    if (m) return m[0];
  }
  return '';
}

function fallbackCause(blocks) {
  for (const b of blocks.slice(0, 20)) {
    if (b.text.startsWith('案由')) {
      return b.text.replace(/^案由[：:]?/, '').trim();
    }
  }
  const h1 = blocks.find((b) => b.kind === ParaKind.H1);
  if (h1) {
    const m = h1.text.match(/[\u4e00-\u9fa5]{2,14}纠纷/);
    if (m) return m[0];
  }
  return '';
}

// MARK: - 单篇文书加载入口
async function loadDocumentFile(filePath) {
  const ext = path.extname(filePath).replace(/^\./, '').toLowerCase();
  if (!SUPPORTED_EXTENSIONS.has(ext)) {
    throw new Error(`暂不支持的格式：.${ext}（支持 PDF / DOCX / TXT / MD / RTF）`);
  }

  const parentDirName = path.basename(path.dirname(filePath));
  if (ext === 'pdf' && parentDirName.endsWith('_pdf')) {
    throw new Error('案例库配套样张 PDF 已自动关联至对应案例，无需单独导入');
  }

  const fileName = path.basename(filePath);
  const baseName = path.basename(filePath, path.extname(filePath));
  let raw = '';
  let pageCount = 0;

  switch (ext) {
    case 'pdf': {
      const res = await extractPDF(filePath);
      raw = res.text;
      pageCount = res.pageCount;
      break;
    }
    case 'docx':
      raw = await extractDOCX(filePath);
      break;
    case 'rtf':
      raw = extractRTF(filePath);
      break;
    case 'md':
    case 'markdown':
      raw = markdownToPlain(fs.readFileSync(filePath, 'utf8'));
      break;
    case 'doc': {
      // 尝试纯文本兼容读取，若为旧版二进制 OLE 则提示转换
      const buf = fs.readFileSync(filePath);
      if (buf.length >= 4 && buf[0] === 0xd0 && buf[1] === 0xcf) {
        throw new Error(`《${fileName}》为旧版二进制 .doc 格式，请另存为 .docx 或 .txt 后导入`);
      }
      raw = buf.toString('utf8');
      break;
    }
    default:
      raw = fs.readFileSync(filePath, 'utf8').trim();
      break;
  }

  const cleaned = normalizeText(raw);
  if (cleaned.length <= 40) {
    throw new Error(`《${fileName}》没有抽取到足够正文，可能是扫描件（图片型 PDF）`);
  }

  // 若是人民法院案例库导出 TXT，走结构化解析保留全部字段与要旨
  if (CaseLibraryParser.looksLikeCaseLibrary(raw)) {
    const parsed = CaseLibraryParser.parse(raw);
    if (parsed.title) {
      const seed = parsed.refNo ? `ref:${parsed.refNo}` : `title:${parsed.title}`;
      const docID = stableCaseID(seed);
      let num = 0;
      const paras = parsed.paragraphs.map((item, idx) => {
        if (item.kind === ParaKind.BODY) num += 1;
        return {
          docID,
          idx,
          kind: item.kind,
          text: item.text,
          number: item.kind === ParaKind.BODY ? num : 0,
        };
      });
      const charCount = paras.reduce((acc, p) => acc + (p.kind === ParaKind.BODY ? p.text.length : 0), 0);
      const dir = path.dirname(filePath);
      const pdfCandidate = path.join(path.dirname(dir), `${path.basename(dir)}_pdf`, `${baseName}.pdf`);
      const pdfPath = fs.existsSync(pdfCandidate) ? pdfCandidate : '';

      const doc = {
        id: docID,
        title: parsed.title,
        filePath,
        fileName,
        kind: detectDocKind(parsed.title, true, parsed.isGuiding),
        court: parsed.court,
        caseNo: parsed.caseNo,
        cause: parsed.subCategory,
        judgeDate: parsed.judgeDate,
        importedAt: Date.now() / 1000,
        charCount,
        pageCount: 0,
        fingerprint: `${seed}#${charCount}`,
        refNo: parsed.refNo,
        category: parsed.category,
        subCategory: parsed.subCategory,
        region: parsed.region,
        instance: parsed.instance,
        holding: parsed.holding,
        keywords: parsed.keywords,
        relatedIndex: parsed.relatedIndex,
        pdfPath,
        isGuiding: parsed.isGuiding,
        entryDate: parsed.entryDate,
      };
      return { doc, paras, toc: HTMLBuilder.buildTOC(paras) };
    }
  }

  const fp = fingerprintText(cleaned);
  const docID = stableFileDocID(filePath, fp);
  const rawBlocks = splitParagraphBlocks(cleaned);
  if (!rawBlocks.length) {
    throw new Error(`《${fileName}》未能识别出有效段落`);
  }

  const { info: header, blocks } = consumeHeader(rawBlocks, baseName);
  let num = 0;
  const paras = blocks.map((b, idx) => {
    if (b.kind === ParaKind.BODY) num += 1;
    return {
      docID,
      idx,
      kind: b.kind,
      text: b.text,
      number: b.kind === ParaKind.BODY ? num : 0,
    };
  });

  const title = header.title || fallbackTitle(blocks, baseName);
  const court = header.court || fallbackCourt(blocks);
  const caseNo = header.caseNo || fallbackCaseNo(blocks);
  const cause = header.cause || fallbackCause(blocks);
  const judgeDate = header.date || extractJudgeDateFromBlocks(blocks);
  const kind = detectDocKind(`${title} ${header.docType} ${cleaned.slice(0, 400)}`);
  const inferredCat = resolveCategory({
    rawCategory: '',
    caseNo,
    title: `${title} ${header.docType}`,
    subCategory: cause,
  });

  const doc = {
    id: docID,
    title,
    filePath,
    fileName,
    kind,
    court,
    caseNo,
    cause,
    judgeDate,
    importedAt: Date.now() / 1000,
    charCount: cleaned.length,
    pageCount,
    fingerprint: fp,
    refNo: '',
    category: inferredCat === CaseCategory.OTHER ? '' : inferredCat,
    subCategory: cause,
    region: '',
    instance: '',
    holding: '',
    keywords: '',
    relatedIndex: '',
    pdfPath: '',
    isGuiding: false,
    entryDate: '',
  };

  return { doc, paras, toc: HTMLBuilder.buildTOC(paras) };
}

// MARK: - 案例库目录导入与同步（兼容 law2.db 与分类文件夹 + _pdf 样张）
function normalizeTitleKey(s) {
  return String(s || '')
    .replace(/:/g, '：')
    .replace(/\//g, '')
    .replace(/\s+/g, '')
    .trim();
}

function isCaseLibraryDirectory(rootDir) {
  try {
    if (fs.existsSync(path.join(rootDir, 'law2.db'))) return true;
    const entries = fs.readdirSync(rootDir, { withFileTypes: true });
    for (const e of entries) {
      if (e.name.startsWith('.')) continue;
      if (e.isDirectory()) {
        if (e.name.endsWith('_pdf')) return true;
        if (fs.existsSync(path.join(rootDir, e.name, 'law2.db'))) return true;
        if (['刑事', '民事', '行政', '执行', '国家赔偿', '调解'].includes(e.name)) return true;
      }
    }
  } catch (_) {
    return false;
  }
  return false;
}

function walkFiles(dir, out = []) {
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch (_) {
    return out;
  }
  for (const e of entries) {
    if (e.name.startsWith('.')) continue;
    const full = path.join(dir, e.name);
    if (e.isDirectory()) {
      walkFiles(full, out);
    } else if (e.isFile()) {
      out.push(full);
    }
  }
  return out;
}

function readCasesFromLawDB(lawDbPath) {
  const out = [];
  let extDB;
  try {
    extDB = new Database(lawDbPath, { fileMustExist: true });
    const rows = extDB.all(`
      SELECT COALESCE(l.cpws_al_no,'') AS refNo,
             COALESCE(l.cpws_al_case_sort_name,'') AS category,
             COALESCE(l.cpws_al_sort_name,'') AS subCategory,
             COALESCE(l.cpws_al_title,'') AS title,
             COALESCE(l.cpws_al_slfy_name,'') AS court,
             COALESCE(l.cpws_al_zs_date,'') AS judgeDateRaw,
             COALESCE(l.cpws_al_ajzh,'') AS caseNo,
             COALESCE(l.cpws_al_slcx_name,'') AS instance,
             COALESCE(l.cpws_al_rk_time,'') AS entryDateRaw,
             COALESCE(l.cpws_al_sf,'') AS region,
             COALESCE(l.cpws_al_new_zdxal,'') AS guidingRaw,
             COALESCE(d.cpws_al_keyword,'') AS keywordsRaw,
             COALESCE(d.cpws_al_cpyz, l.cpws_al_cpyz, '') AS holdingHTML,
             COALESCE(d.cpws_al_jbaq,'') AS factsHTML,
             COALESCE(d.cpws_al_cpjg,'') AS resultHTML,
             COALESCE(d.cpws_al_cply,'') AS reasoningHTML,
             COALESCE(d.cpws_al_glsy,'') AS relatedHTML
      FROM law l
      LEFT JOIN lawdetail d ON l.source_id = d.source_id
    `);
    for (const r of rows) {
      const parsed = CaseLibraryParser.parseFromDB(r);
      if (parsed.title) out.push(parsed);
    }
  } catch (_) {
    // ignore invalid external db
  } finally {
    if (extDB) {
      try {
        extDB.close();
      } catch (_) {}
    }
  }
  return out;
}

function importCaseLibraryTree(library, rootDir, { cleanDuplicates = false, onProgress = null } = {}) {
  const stats = {
    total: 0,
    imported: 0,
    deduplicated: 0,
    withPdf: 0,
    lawRefs: 0,
    caseRefs: 0,
  };

  const db = library.db;
  if (!db) return stats;

  // 备份现有批注，便于去重升级后按原文偏移无损恢复
  const savedAnnotations = db.all(`
    SELECT a.id, a.doc_id AS docID, a.para_idx AS paraIdx, a.loc, a.len, a.text, a.note, a.kind, a.color, a.created_at AS createdAt,
           COALESCE(d.ref_no,'') AS refNo, COALESCE(d.title,'') AS docTitle
    FROM annotations a
    LEFT JOIN docs d ON a.doc_id = d.id
  `);

  if (cleanDuplicates) {
    db.exec(`
      BEGIN IMMEDIATE;
      DELETE FROM paras WHERE doc_id IN (SELECT id FROM docs WHERE COALESCE(ref_no,'') != '');
      DELETE FROM para_fts WHERE doc_id IN (SELECT id FROM docs WHERE COALESCE(ref_no,'') != '');
      DELETE FROM case_fts WHERE doc_id IN (SELECT id FROM docs WHERE COALESCE(ref_no,'') != '');
      DELETE FROM docs WHERE COALESCE(ref_no,'') != '';
      COMMIT;
    `);
  }

  const allFiles = walkFiles(rootDir);
  const pdfIndex = new Map();
  const txtIndex = new Map();
  const lawDBFiles = [];
  const looseTxtFiles = [];

  for (const f of allFiles) {
    const name = path.basename(f);
    const ext = path.extname(f).replace(/^\./, '').toLowerCase();
    if (name === 'law2.db') {
      lawDBFiles.push(f);
    } else if (ext === 'pdf' && path.basename(path.dirname(f)).endsWith('_pdf')) {
      pdfIndex.set(normalizeTitleKey(path.basename(f, path.extname(f))), f);
    } else if (ext === 'txt') {
      txtIndex.set(normalizeTitleKey(path.basename(f, path.extname(f))), f);
      looseTxtFiles.push(f);
    }
  }

  lawDBFiles.sort((a, b) => b.localeCompare(a));

  const seenRefNos = new Set();
  const casesToWrite = [];

  for (const dbFile of lawDBFiles) {
    for (const item of readCasesFromLawDB(dbFile)) {
      const key = item.refNo || `title:${item.title}`;
      if (seenRefNos.has(key)) {
        stats.deduplicated += 1;
        continue;
      }
      seenRefNos.add(key);
      const tKey = normalizeTitleKey(item.title);
      const pdfPath = pdfIndex.get(tKey) || '';
      const filePath = txtIndex.get(tKey) || dbFile;
      casesToWrite.push({ parsed: item, filePath, pdfPath });
    }
  }

  for (const txtFile of looseTxtFiles) {
    let text = '';
    try {
      text = fs.readFileSync(txtFile, 'utf8');
    } catch (_) {
      continue;
    }
    if (!CaseLibraryParser.looksLikeCaseLibrary(text)) continue;
    const parsed = CaseLibraryParser.parse(text);
    if (!parsed.title) continue;
    const key = parsed.refNo || `title:${parsed.title}`;
    if (seenRefNos.has(key)) {
      stats.deduplicated += 1;
      continue;
    }
    seenRefNos.add(key);
    const dir = path.dirname(txtFile);
    const sibling = path.join(
      path.dirname(dir),
      `${path.basename(dir)}_pdf`,
      `${path.basename(txtFile, path.extname(txtFile))}.pdf`
    );
    const tKey = normalizeTitleKey(parsed.title);
    const pdfPath = fs.existsSync(sibling) ? sibling : pdfIndex.get(tKey) || '';
    casesToWrite.push({ parsed, filePath: txtFile, pdfPath });
  }

  stats.total = casesToWrite.length;
  if (!casesToWrite.length) {
    library.reload();
    return stats;
  }

  const now = Date.now() / 1000;
  const batchSize = 250;

  const docStmt = db.prepare(`
    INSERT OR REPLACE INTO docs(
      id,title,file_path,file_name,kind,court,case_no,cause,
      judge_date,imported_at,char_count,page_count,fingerprint,open_count,
      ref_no,category,sub_category,region,instance,holding,keywords,related_index,pdf_path,
      is_guiding,entry_date
    ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?,?,?,?,?,?,?,?,?,?)
  `);
  const delParas = db.prepare('DELETE FROM paras WHERE doc_id=?');
  const delParaFts = db.prepare('DELETE FROM para_fts WHERE doc_id=?');
  const delCaseFts = db.prepare('DELETE FROM case_fts WHERE doc_id=?');
  const insPara = db.prepare('INSERT INTO paras(doc_id,idx,kind,text,number) VALUES(?,?,?,?,?)');
  const insParaFts = db.prepare('INSERT INTO para_fts(text,doc_id,idx,number) VALUES(?,?,?,?)');
  const insCaseFts = db.prepare(`
    INSERT INTO case_fts(title,category_cause,keywords,meta_info,holding,related_index,body_text,doc_id)
    VALUES(?,?,?,?,?,?,?,?)
  `);

  try {
    for (let i = 0; i < casesToWrite.length; i += batchSize) {
      const slice = casesToWrite.slice(i, i + batchSize);
      db.exec('BEGIN IMMEDIATE;');
      try {
        for (const { parsed, filePath, pdfPath } of slice) {
          const idSeed = parsed.refNo ? `ref:${parsed.refNo}` : `title:${parsed.title}`;
          const docID = stableCaseID(idSeed);
          if (pdfPath) stats.withPdf += 1;
          const charCount = parsed.paragraphs.reduce(
            (acc, p) => acc + (p.kind === ParaKind.BODY ? p.text.length : 0),
            0
          );
          const fp = `${idSeed}#${charCount}`;
          const kind = detectDocKind(parsed.title, true, parsed.isGuiding);
          const fileName = path.basename(filePath);

          docStmt.run([
            docID,
            parsed.title,
            filePath,
            fileName,
            kind,
            parsed.court,
            parsed.caseNo,
            parsed.subCategory,
            parsed.judgeDate,
            now,
            charCount,
            0,
            fp,
            parsed.refNo,
            parsed.category,
            parsed.subCategory,
            parsed.region,
            parsed.instance,
            parsed.holding,
            parsed.keywords,
            parsed.relatedIndex,
            pdfPath,
            parsed.isGuiding ? 1 : 0,
            parsed.entryDate,
          ]);

          delParas.run([docID]);
          delParaFts.run([docID]);
          delCaseFts.run([docID]);

          let bodyNum = 0;
          parsed.paragraphs.forEach((p, idx) => {
            if (p.kind === ParaKind.BODY) bodyNum += 1;
            const num = p.kind === ParaKind.BODY ? bodyNum : 0;
            insPara.run([docID, idx, p.kind, p.text, num]);
            insParaFts.run([p.text, docID, idx, num]);
          });

          const catCause = `${parsed.category} ${parsed.subCategory} ${parsed.isGuiding ? '指导性案例' : '参考案例'}`;
          const metaInfo = `${parsed.refNo} ${parsed.caseNo} ${parsed.court} ${parsed.region} ${parsed.instance}`;
          const expandedLaws = CitationEngine.expandedStatuteSearchIndex(
            `${parsed.relatedIndex}\n${parsed.reasoning}`
          );
          const indexedRelated = expandedLaws
            ? `${parsed.relatedIndex}\n${expandedLaws}`
            : parsed.relatedIndex;

          insCaseFts.run([
            parsed.title,
            catCause,
            parsed.keywords,
            metaInfo,
            parsed.holding,
            indexedRelated,
            parsed.fullBodyText,
            docID,
          ]);

          stats.lawRefs += parsed.lawRefs.length;
          stats.caseRefs += parsed.caseRefs.length;
          stats.imported += 1;
        }
        db.exec('COMMIT;');
      } catch (err) {
        db.exec('ROLLBACK;');
        throw err;
      }
      if (onProgress) onProgress(Math.min(i + batchSize, casesToWrite.length), casesToWrite.length);
    }
  } finally {
    docStmt.finalize();
    delParas.finalize();
    delParaFts.finalize();
    delCaseFts.finalize();
    insPara.finalize();
    insParaFts.finalize();
    insCaseFts.finalize();
  }

  // 重锚定批注
  if (savedAnnotations.length) {
    for (const item of savedAnnotations) {
      if (!item.refNo && !item.docTitle) continue;
      let row = null;
      if (item.refNo) {
        row = db.get('SELECT id FROM docs WHERE ref_no=? LIMIT 1', [item.refNo]);
      }
      if (!row && item.docTitle) {
        row = db.get('SELECT id FROM docs WHERE title=? LIMIT 1', [item.docTitle]);
      }
      if (!row) continue;
      const targetDocID = row.id;
      const needle = String(item.text || '').trim();
      let matchedParaIdx = item.paraIdx;
      let matchedLoc = item.loc;
      let matchedLen = item.len;

      if (needle) {
        const paras = db.all('SELECT idx, text FROM paras WHERE doc_id=? ORDER BY idx', [targetDocID]);
        const shortProbe = needle.slice(-Math.min(needle.length, 24));
        for (const p of paras) {
          const exactIdx = p.text.indexOf(needle);
          if (exactIdx >= 0) {
            matchedParaIdx = p.idx;
            matchedLoc = exactIdx;
            matchedLen = needle.length;
            break;
          }
          const probeIdx = p.text.indexOf(shortProbe);
          if (probeIdx >= 0) {
            matchedParaIdx = p.idx;
            matchedLoc = Math.max(0, probeIdx - Math.max(0, needle.length - shortProbe.length));
            matchedLen = Math.min(needle.length, p.text.length - matchedLoc);
            break;
          }
        }
      }

      db.run(
        `INSERT OR REPLACE INTO annotations(id,doc_id,para_idx,loc,len,text,note,kind,color,created_at)
         VALUES(?,?,?,?,?,?,?,?,?,?)`,
        [
          item.id,
          targetDocID,
          matchedParaIdx,
          matchedLoc,
          matchedLen,
          item.text,
          item.note,
          item.kind,
          item.color,
          item.createdAt,
        ]
      );
    }
  }

  library.clearCache();
  library.reload();
  return stats;
}

module.exports = {
  SUPPORTED_EXTENSIONS,
  stableCaseID,
  extractDocxXMLText,
  extractDOCX,
  extractPDF,
  extractRTF,
  markdownToPlain,
  normalizeText,
  splitParagraphBlocks,
  loadDocumentFile,
  isCaseLibraryDirectory,
  walkFiles,
  importCaseLibraryTree,
};
