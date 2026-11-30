'use strict';

/**
 * 中文法律引注引擎（1:1 对应 Sources/CaseReaderCN/Citations.swift）
 * 完整支持：
 *  - 并列多条文独立可点并继承母法全称（如《民法典》第7条、第465条）
 *  - 修正年份/文号括号（如《最高人民法院关于……的解释》（法释〔2015〕1号，2020年修正）第20条、第23条）
 *  - 条之X、款项后缀（如 第291条之二第1款）
 *  - 中阿数字双向转换与全文检索展开索引
 */

const CiteKind = Object.freeze({
  STATUTE: 'statute',
  LAW_REF: 'lawRef',
  CASE_REF: 'caseRef',
  DOC_NO: 'docNo',
  GUIDING: 'guiding',
});

const LAW_ALIASES = Object.freeze({
  民法典: '中华人民共和国民法典',
  民法通则: '中华人民共和国民法通则',
  刑法: '中华人民共和国刑法',
  刑事诉讼法: '中华人民共和国刑事诉讼法',
  刑诉法: '中华人民共和国刑事诉讼法',
  民事诉讼法: '中华人民共和国民事诉讼法',
  民诉法: '中华人民共和国民事诉讼法',
  行政诉讼法: '中华人民共和国行政诉讼法',
  行诉法: '中华人民共和国行政诉讼法',
  行政处罚法: '中华人民共和国行政处罚法',
  行政许可法: '中华人民共和国行政许可法',
  行政强制法: '中华人民共和国行政强制法',
  行政复议法: '中华人民共和国行政复议法',
  劳动法: '中华人民共和国劳动法',
  劳动合同法: '中华人民共和国劳动合同法',
  劳动争议调解仲裁法: '中华人民共和国劳动争议调解仲裁法',
  公司法: '中华人民共和国公司法',
  合伙企业法: '中华人民共和国合伙企业法',
  企业破产法: '中华人民共和国企业破产法',
  破产法: '中华人民共和国企业破产法',
  合同法: '中华人民共和国合同法',
  物权法: '中华人民共和国物权法',
  担保法: '中华人民共和国担保法',
  担保制度解释: '最高人民法院关于适用《中华人民共和国民法典》有关担保制度的解释',
  侵权责任法: '中华人民共和国侵权责任法',
  婚姻法: '中华人民共和国婚姻法',
  继承法: '中华人民共和国继承法',
  保险法: '中华人民共和国保险法',
  票据法: '中华人民共和国票据法',
  海商法: '中华人民共和国海商法',
  证券法: '中华人民共和国证券法',
  信托法: '中华人民共和国信托法',
  消费者权益保护法: '中华人民共和国消费者权益保护法',
  产品质量法: '中华人民共和国产品质量法',
  食品安全法: '中华人民共和国食品安全法',
  著作权法: '中华人民共和国著作权法',
  商标法: '中华人民共和国商标法',
  专利法: '中华人民共和国专利法',
  反不正当竞争法: '中华人民共和国反不正当竞争法',
  反垄断法: '中华人民共和国反垄断法',
  土地管理法: '中华人民共和国土地管理法',
  城市房地产管理法: '中华人民共和国城市房地产管理法',
  农村土地承包法: '中华人民共和国农村土地承包法',
  建筑法: '中华人民共和国建筑法',
  招标投标法: '中华人民共和国招标投标法',
  个人信息保护法: '中华人民共和国个人信息保护法',
  数据安全法: '中华人民共和国数据安全法',
  网络安全法: '中华人民共和国网络安全法',
  国家赔偿法: '中华人民共和国国家赔偿法',
  人民调解法: '中华人民共和国人民调解法',
  仲裁法: '中华人民共和国仲裁法',
  道路交通安全法: '中华人民共和国道路交通安全法',
});

function fullName(raw) {
  const t = String(raw || '')
    .trim()
    .replace(/〈/g, '《')
    .replace(/〉/g, '》');
  return LAW_ALIASES[t] || t;
}

function shortAlias(fullLawName) {
  const s = String(fullLawName || '');
  if (s.startsWith('中华人民共和国')) {
    const stripped = s.slice('中华人民共和国'.length);
    if (stripped.length >= 2) return stripped;
  }
  return null;
}

function looksLikeLawName(name) {
  const n = String(name || '').trim();
  if (!n) return false;
  if (Object.prototype.hasOwnProperty.call(LAW_ALIASES, n)) return true;
  if (n.startsWith('中华人民共和国')) return true;
  if (n.includes('最高人民法院') || n.includes('最高人民检察院')) return true;
  if (n.endsWith('法') || n.endsWith('法典')) return true;
  if (
    n.includes('条例') ||
    n.includes('实施细则') ||
    n.includes('解释') ||
    n.includes('规定') ||
    n.includes('办法')
  ) {
    return true;
  }
  return false;
}

// 中文数字 ↔ 阿拉伯数字双向转换
const CN_DIGITS = Object.freeze({
  '〇': 0,
  零: 0,
  一: 1,
  二: 2,
  两: 2,
  三: 3,
  四: 4,
  五: 5,
  六: 6,
  七: 7,
  八: 8,
  九: 9,
});

const CN_UNITS = Object.freeze({
  十: 10,
  百: 100,
  千: 1000,
});

function chineseToInt(s) {
  const t = String(s || '').trim();
  if (!t) return null;
  if (/^\d+$/.test(t)) {
    const n = parseInt(t, 10);
    return Number.isFinite(n) ? n : null;
  }
  let section = 0;
  let current = 0;
  let sawAny = false;
  for (const ch of t) {
    if (Object.prototype.hasOwnProperty.call(CN_DIGITS, ch)) {
      current = CN_DIGITS[ch];
      sawAny = true;
    } else if (Object.prototype.hasOwnProperty.call(CN_UNITS, ch)) {
      sawAny = true;
      if (current === 0) current = 1;
      section += current * CN_UNITS[ch];
      current = 0;
    } else {
      return null;
    }
  }
  return sawAny ? section + current : null;
}

function intToChinese(n) {
  if (!Number.isInteger(n) || n <= 0 || n >= 10000) return null;
  const cnDigits = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
  let out = '';
  const q = Math.floor(n / 1000);
  const b = Math.floor((n % 1000) / 100);
  const s = Math.floor((n % 100) / 10);
  const g = n % 10;

  if (q > 0) out += cnDigits[q] + '千';
  if (b > 0) {
    out += cnDigits[b] + '百';
  } else if (q > 0 && (s > 0 || g > 0)) {
    out += '零';
  }
  if (s > 0) {
    if (s === 1 && q === 0 && b === 0) {
      out += '十';
    } else {
      out += cnDigits[s] + '十';
    }
  } else if (b > 0 && g > 0) {
    out += '零';
  }
  if (g > 0) out += cnDigits[g];
  return out;
}

const SINGLE_ART_CORE =
  '([0-9〇零一二三四五六七八九十百千]{1,12})\\s*条(?:\\s*之([一二三四五六七八九十0-9]{1,4}))?((?:\\s*第\\s*[0-9〇零一二三四五六七八九十]{1,6}\\s*[款项])*)';
const FIRST_CLAUSE = '第\\s*' + SINGLE_ART_CORE;
const NEXT_CLAUSE = '(?:[、，,]|和|及|与|以及)\\s*第?\\s*' + SINGLE_ART_CORE;
const STATUTE_CHAIN_PATTERN =
  '《([^》\\n]{2,90})》(?:\\s*[（(][^）)\\n]{1,48}[）)])?\\s*(' +
  FIRST_CLAUSE +
  '(?:\\s*' +
  NEXT_CLAUSE +
  ')*)';

const ITEM_CLAUSE_PATTERN = '第?\\s*' + SINGLE_ART_CORE;
const GUIDING_PATTERN = '指导性案例\\s*第?\\s*([0-9]{1,4})\\s*号';
const DOC_NO_PATTERN = '(?:法(?:释|发|办|委)|高检发)〔\\s*([0-9]{4})\\s*〕\\s*([0-9]{1,4})\\s*号';
const CASE_REF_PATTERN =
  '[（(]\\s*[0-9〇零一二三四五六七八九十]{4}\\s*[）)]\\s*[\\u4e00-\\u9fa5A-Za-z0-9（()）\\-]{1,26}?号(?:之[一二三四五六七八九十0-9]{1,3})?';
const LAW_ONLY_PATTERN = '《([^》\\n]{2,80})》';

function formatArticlePart(articleRaw, article) {
  if (!articleRaw) {
    if (article != null) return `第${article}条`;
    return '';
  }
  if (articleRaw.startsWith('第')) return articleRaw;
  if (articleRaw.includes('条')) return `第${articleRaw}`;
  return `第${articleRaw}条`;
}

function buildCitation(props) {
  const {
    start,
    end,
    kind,
    display,
    lawFullName = null,
    article = null,
    articleRaw = null,
    subClause = null,
    caseNo = null,
    extra = null,
  } = props;

  const formattedArticlePart = formatArticlePart(articleRaw, article);
  let canonical;
  switch (kind) {
    case CiteKind.STATUTE:
      canonical = `《${lawFullName || display}》${formattedArticlePart}${subClause || ''}`;
      break;
    case CiteKind.LAW_REF:
      canonical = `《${lawFullName || display}》`;
      break;
    case CiteKind.CASE_REF:
      canonical = caseNo || display;
      break;
    case CiteKind.DOC_NO:
    case CiteKind.GUIDING:
      canonical = extra || display;
      break;
    default:
      canonical = display;
  }

  const canonicalArticleOnly = `《${lawFullName || display}》${formattedArticlePart}`;

  const attributes = [
    ['data-cite', kind],
    ['data-display', display],
  ];
  if (lawFullName) attributes.push(['data-law', lawFullName]);
  if (article != null) attributes.push(['data-article', String(article)]);
  if (articleRaw) attributes.push(['data-article-raw', articleRaw]);
  if (subClause) attributes.push(['data-extra', subClause]);
  else if (extra) attributes.push(['data-extra', extra]);
  if (caseNo) attributes.push(['data-case', caseNo]);

  return {
    start,
    end,
    length: end - start,
    kind,
    display,
    lawFullName,
    article,
    articleRaw,
    subClause,
    caseNo,
    extra,
    formattedArticlePart,
    canonical,
    canonicalArticleOnly,
    attributes,
  };
}

function hasOverlap(covered, start, end) {
  for (let i = start; i < end; i++) {
    if (covered[i]) return true;
  }
  return false;
}

function markCovered(covered, start, end) {
  for (let i = start; i < end; i++) {
    covered[i] = 1;
  }
}

function scan(rawText) {
  const text = String(rawText || '');
  if (!text) return [];

  const covered = new Uint8Array(text.length);
  const found = [];

  // 1. 优先识别《法律》（含修正/文号括号）+ 单条或多条并列条文链
  const chainRe = new RegExp(STATUTE_CHAIN_PATTERN, 'dg');
  let m;
  while ((m = chainRe.exec(text)) !== null) {
    const groupStart = m.index;
    const groupEnd = groupStart + m[0].length;
    if (hasOverlap(covered, groupStart, groupEnd)) continue;

    const lawRaw = m[1];
    const canonicalLaw = fullName(lawRaw);
    const chainStart = m.indices && m.indices[2] ? m.indices[2][0] : groupEnd - m[2].length;
    const chainText = m[2];

    const clauseRe = new RegExp(ITEM_CLAUSE_PATTERN, 'g');
    const clauseMatches = [];
    let cm;
    while ((cm = clauseRe.exec(chainText)) !== null) {
      clauseMatches.push(cm);
    }
    if (!clauseMatches.length) continue;

    clauseMatches.forEach((clauseMatch, idx) => {
      const numStr = (clauseMatch[1] || '').trim();
      const numInt = chineseToInt(numStr);
      const zhiPart = clauseMatch[2] ? `之${clauseMatch[2].trim()}` : '';
      const kuanPart = clauseMatch[3] ? clauseMatch[3].replace(/\s+/g, '') : '';

      const normBaseNum = numInt != null ? String(numInt) : numStr;
      const artRaw = zhiPart ? `${normBaseNum}条${zhiPart}` : normBaseNum;

      let spanStart;
      let spanEnd;
      if (idx === 0) {
        spanStart = groupStart;
        spanEnd = chainStart + clauseMatch.index + clauseMatch[0].length;
      } else {
        spanStart = chainStart + clauseMatch.index;
        spanEnd = spanStart + clauseMatch[0].length;
      }

      if (hasOverlap(covered, spanStart, spanEnd)) return;
      markCovered(covered, spanStart, spanEnd);

      found.push(
        buildCitation({
          start: spanStart,
          end: spanEnd,
          kind: CiteKind.STATUTE,
          display: text.slice(spanStart, spanEnd),
          lawFullName: canonicalLaw,
          article: numInt,
          articleRaw: artRaw,
          subClause: kuanPart || null,
        })
      );
    });
  }

  // 2. 指导性案例
  const guidingRe = new RegExp(GUIDING_PATTERN, 'g');
  while ((m = guidingRe.exec(text)) !== null) {
    const s = m.index;
    const e = s + m[0].length;
    if (hasOverlap(covered, s, e)) continue;
    markCovered(covered, s, e);
    found.push(
      buildCitation({
        start: s,
        end: e,
        kind: CiteKind.GUIDING,
        display: m[0],
        extra: `指导性案例第${m[1]}号`,
      })
    );
  }

  // 3. 司法解释文号
  const docNoRe = new RegExp(DOC_NO_PATTERN, 'g');
  while ((m = docNoRe.exec(text)) !== null) {
    const s = m.index;
    const e = s + m[0].length;
    if (hasOverlap(covered, s, e)) continue;
    markCovered(covered, s, e);
    found.push(
      buildCitation({
        start: s,
        end: e,
        kind: CiteKind.DOC_NO,
        display: m[0],
        extra: m[0].replace(/\s+/g, ''),
      })
    );
  }

  // 4. 裁判文书案号
  const caseRefRe = new RegExp(CASE_REF_PATTERN, 'g');
  while ((m = caseRefRe.exec(text)) !== null) {
    const s = m.index;
    const e = s + m[0].length;
    if (hasOverlap(covered, s, e)) continue;
    const raw = m[0];
    if (
      !(
        raw.includes('刑') ||
        raw.includes('民') ||
        raw.includes('行') ||
        raw.includes('执') ||
        raw.includes('赔') ||
        raw.includes('破') ||
        raw.includes('知') ||
        raw.includes('海') ||
        raw.includes('字第') ||
        raw.includes('最高法') ||
        raw.includes('特') ||
        raw.includes('调')
      )
    ) {
      continue;
    }
    markCovered(covered, s, e);
    const cleanCase = raw
      .replace(/\s+/g, '')
      .replace(/\(/g, '（')
      .replace(/\)/g, '）');
    found.push(
      buildCitation({
        start: s,
        end: e,
        kind: CiteKind.CASE_REF,
        display: raw,
        caseNo: cleanCase,
      })
    );
  }

  // 5. 单独出现的《法律名称》
  const lawOnlyRe = new RegExp(LAW_ONLY_PATTERN, 'g');
  while ((m = lawOnlyRe.exec(text)) !== null) {
    const s = m.index;
    const e = s + m[0].length;
    if (hasOverlap(covered, s, e)) continue;
    const name = m[1];
    if (!looksLikeLawName(name)) continue;
    markCovered(covered, s, e);
    found.push(
      buildCitation({
        start: s,
        end: e,
        kind: CiteKind.LAW_REF,
        display: m[0],
        lawFullName: fullName(name),
      })
    );
  }

  found.sort((a, b) => a.start - b.start);
  return found;
}

function expandedStatuteSearchIndex(text) {
  const statutes = scan(text).filter((c) => c.kind === CiteKind.STATUTE);
  if (!statutes.length) return '';
  const tokens = [];
  for (const s of statutes) {
    if (!s.lawFullName) continue;
    const law = s.lawFullName;
    const artPart = s.formattedArticlePart;
    tokens.push(`《${law}》${artPart}`);
    tokens.push(`${law}${artPart}`);
    const short = shortAlias(law);
    if (short) {
      tokens.push(`${short}${artPart}`);
      tokens.push(`《${short}》${artPart}`);
    }
    if (s.article != null) {
      const cn = intToChinese(s.article);
      if (cn) {
        tokens.push(`第${cn}条`);
        if (short) tokens.push(`${short}第${cn}条`);
      }
    }
  }
  return tokens.join(' ');
}

function escapeHTML(str) {
  return String(str == null ? '' : str)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function renderTextWithCitations(rawText) {
  const text = String(rawText == null ? '' : rawText);
  const cits = scan(text);
  if (!cits.length) {
    return { html: escapeHTML(text), count: 0 };
  }
  let html = '';
  let cursor = 0;
  for (const c of cits) {
    if (c.start > cursor) {
      html += escapeHTML(text.slice(cursor, c.start));
    }
    const attrs = c.attributes.map(([k, v]) => `${k}="${escapeHTML(v)}"`).join(' ');
    html += `<span class="cite cite-${c.kind}" ${attrs} tabindex="0">${escapeHTML(text.slice(c.start, c.end))}</span>`;
    cursor = c.end;
  }
  if (cursor < text.length) {
    html += escapeHTML(text.slice(cursor));
  }
  return { html, count: cits.length };
}

function withCitation({ quote, doc, paraNumber = 0 }) {
  const clean = String(quote || '')
    .trim()
    .replace(/\n+/g, '');
  if (!doc) {
    return `“${clean}”`;
  }
  if (doc.refNo) {
    return `“${clean}”（见人民法院案例库：《${doc.title}》，入库编号：${doc.refNo}，第${paraNumber}段）`;
  }
  let ref = doc.caseNo || doc.title || '';
  if (doc.kind === '判决书' && !ref.endsWith('判决书')) {
    ref += '民事判决书';
  }
  const where = doc.court ? `${doc.court}${ref}，第${paraNumber}段` : `第${paraNumber}段`;
  return `“${clean}”（见${where}）`;
}

const CitationEngine = {
  lawAliases: LAW_ALIASES,
  fullName,
  shortAlias,
  looksLikeLawName,
  chineseToInt,
  intToChinese,
  scan,
  expandedStatuteSearchIndex,
};

const CiteRenderer = {
  escape: escapeHTML,
  render: renderTextWithCitations,
};

const Quoting = {
  withCitation,
};

module.exports = {
  CiteKind,
  CitationEngine,
  CiteRenderer,
  Quoting,
};
