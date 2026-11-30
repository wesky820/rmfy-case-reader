'use strict';

/**
 * 核心数据模型与枚举（1:1 对应 Sources/CaseReaderCN/Models.swift & LawTarget.swift）
 */

const CaseCategory = Object.freeze({
  CRIMINAL: '刑事',
  CIVIL: '民事',
  ADMINISTRATIVE: '行政',
  EXECUTION: '执行',
  EXECUTION_IMPL: '执行实施',
  STATE_COMPENSATION: '国家赔偿',
  MEDIATION: '调解',
  OTHER: '其他',
});

const VALID_EXACT_CATEGORIES = new Set([
  CaseCategory.CRIMINAL,
  CaseCategory.CIVIL,
  CaseCategory.ADMINISTRATIVE,
  CaseCategory.EXECUTION,
  CaseCategory.EXECUTION_IMPL,
  CaseCategory.STATE_COMPENSATION,
  CaseCategory.MEDIATION,
]);

function resolveCategory({
  rawCategory = '',
  caseNo = '',
  title = '',
  subCategory = '',
  keywords = '',
} = {}) {
  const cat = String(rawCategory || '').trim();
  if (VALID_EXACT_CATEGORIES.has(cat)) {
    return cat;
  }
  if (cat.includes('刑事')) return CaseCategory.CRIMINAL;
  if (
    cat.includes('民事') ||
    cat.includes('商事') ||
    cat.includes('知产') ||
    cat.includes('知识产权') ||
    cat.includes('海事')
  ) {
    return CaseCategory.CIVIL;
  }
  if (cat.includes('行政')) return CaseCategory.ADMINISTRATIVE;
  if (cat.includes('国家赔偿') || cat.includes('赔偿')) return CaseCategory.STATE_COMPENSATION;
  if (cat.includes('执行实施')) return CaseCategory.EXECUTION_IMPL;
  if (cat.includes('执行')) return CaseCategory.EXECUTION;
  if (cat.includes('调解')) return CaseCategory.MEDIATION;

  // 从案号字号推断
  const no = String(caseNo || '').replace(/\s+/g, '');
  if (no) {
    if (/刑(初|终|申|再|更|核|抗|复)/.test(no)) return CaseCategory.CRIMINAL;
    if (
      /(民|商|知民|破|海|特)(初|终|申|再|撤|辖|督|算|特)/.test(no) ||
      no.includes('民初') ||
      no.includes('民终') ||
      no.includes('民申') ||
      no.includes('民再')
    ) {
      return CaseCategory.CIVIL;
    }
    if (/(行|知行)(初|终|申|再|赔|审)/.test(no)) return CaseCategory.ADMINISTRATIVE;
    if (no.includes('赔')) return CaseCategory.STATE_COMPENSATION;
    if (no.includes('执')) return CaseCategory.EXECUTION;
    if (no.includes('调')) return CaseCategory.MEDIATION;
  }

  // 从二级案由/标题/关键词推断
  const sub = String(subCategory || '').trim();
  const combined = `${sub} ${title || ''} ${keywords || ''}`;
  if (combined.includes('国家赔偿') || combined.includes('刑事赔偿') || combined.includes('行政赔偿')) {
    return CaseCategory.STATE_COMPENSATION;
  }
  if (combined.includes('执行异议') && !combined.includes('之诉')) {
    return CaseCategory.EXECUTION;
  }
  if (combined.includes('刑事') || /罪(案|$|\s|，|,)/.test(combined) || sub.endsWith('罪')) {
    return CaseCategory.CRIMINAL;
  }
  if (combined.includes('行政')) return CaseCategory.ADMINISTRATIVE;
  if (combined.includes('调解') && !combined.includes('纠纷')) return CaseCategory.MEDIATION;
  if (
    combined.includes('纠纷') ||
    combined.includes('民事') ||
    combined.includes('重整案') ||
    combined.includes('破产') ||
    combined.includes('诉')
  ) {
    return CaseCategory.CIVIL;
  }
  if (combined.includes('执行')) return CaseCategory.EXECUTION;
  return CaseCategory.OTHER;
}

function categoryCssClass(cat) {
  switch (cat) {
    case CaseCategory.CRIMINAL:
      return 'cat-criminal';
    case CaseCategory.CIVIL:
      return 'cat-civil';
    case CaseCategory.ADMINISTRATIVE:
      return 'cat-admin';
    case CaseCategory.EXECUTION:
    case CaseCategory.EXECUTION_IMPL:
      return 'cat-exec';
    case CaseCategory.STATE_COMPENSATION:
      return 'cat-comp';
    case CaseCategory.MEDIATION:
      return 'cat-med';
    default:
      return 'cat-other';
  }
}

const CaseCategoryFilters = Object.freeze([
  '全部',
  '刑事',
  '民事',
  '行政',
  '执行',
  '国家赔偿',
  '调解',
  '指导性',
]);

function matchesCategoryFilter(filter, doc) {
  if (!filter || filter === '全部') return true;
  if (filter === '指导性') return Boolean(doc.isGuiding);
  const rc = doc.resolvedCategory || resolveDocCategory(doc);
  if (filter === '执行') {
    return rc === CaseCategory.EXECUTION || rc === CaseCategory.EXECUTION_IMPL;
  }
  return rc === filter;
}

const CaseSearchScopes = Object.freeze([
  { id: 'all', label: '全部字段' },
  { id: 'holding', label: '裁判要旨' },
  { id: 'causeAndKeywords', label: '罪名·案由·关键词' },
  { id: 'statute', label: '关联法条' },
  { id: 'titleAndMeta', label: '标题·案号·法院' },
]);

function normalizeSearchScope(scope) {
  if (!scope) return 'all';
  const byId = CaseSearchScopes.find((s) => s.id === scope || s.label === scope);
  return byId ? byId.id : 'all';
}

const CaseSortOrders = Object.freeze([
  { id: 'relevance', label: '默认排序' },
  { id: 'entryDateDesc', label: '最新入库' },
  { id: 'judgeDateDesc', label: '最新裁判' },
]);

function normalizeSortOrder(sort) {
  if (!sort) return 'relevance';
  const byId = CaseSortOrders.find((s) => s.id === sort || s.label === sort);
  return byId ? byId.id : 'relevance';
}

const DocKind = Object.freeze({
  JUDGMENT: '判决书',
  RULING: '裁定书',
  MEDIATION: '调解书',
  DECISION: '决定书',
  REFERENCE_CASE: '参考案例',
  GUIDING_CASE: '指导性案例',
  OTHER: '其他',
});

function detectDocKind(raw = '', isCaseLibrary = false, isGuiding = false) {
  const s = String(raw || '');
  if (isGuiding || s.includes('指导性案例')) return DocKind.GUIDING_CASE;
  if (isCaseLibrary) return DocKind.REFERENCE_CASE;
  if (
    s.includes('民事判决书') ||
    s.includes('刑事判决书') ||
    s.includes('行政判决书') ||
    s.includes('判决书') ||
    s.includes('民事判决') ||
    s.includes('刑事判决') ||
    s.includes('行政判决')
  ) {
    return DocKind.JUDGMENT;
  }
  if (
    s.includes('裁定书') ||
    s.includes('民事裁定') ||
    s.includes('刑事裁定') ||
    s.includes('执行裁定')
  ) {
    return DocKind.RULING;
  }
  if (s.includes('调解书')) return DocKind.MEDIATION;
  if (s.includes('决定书') || s.includes('赔偿决定')) return DocKind.DECISION;
  return DocKind.OTHER;
}

const ParaKind = Object.freeze({
  H1: 'h1',
  H2: 'h2',
  H3: 'h3',
  H4: 'h4',
  BODY: 'body',
  META: 'meta',
  SIGNATURE: 'signature',
});

function isHeadingKind(kind) {
  return kind === 'h1' || kind === 'h2' || kind === 'h3' || kind === 'h4';
}

function headingLevel(kind) {
  switch (kind) {
    case 'h1':
      return 1;
    case 'h2':
      return 2;
    case 'h3':
      return 3;
    case 'h4':
      return 4;
    default:
      return 0;
  }
}

function resolveDocCategory(doc) {
  return resolveCategory({
    rawCategory: doc.category || '',
    caseNo: doc.caseNo || '',
    title: doc.title || '',
    subCategory: doc.subCategory || doc.cause || '',
    keywords: doc.keywords || '',
  });
}

function getCategoryBadge(doc) {
  const rc = doc.resolvedCategory || resolveDocCategory(doc);
  if (rc !== CaseCategory.OTHER) return rc;
  if (doc.kind && doc.kind !== DocKind.OTHER && doc.kind !== DocKind.REFERENCE_CASE) {
    return doc.kind;
  }
  return '文书';
}

function getDisplayCause(doc) {
  if (doc.subCategory && doc.subCategory.trim()) return doc.subCategory.trim();
  if (doc.cause && doc.cause.trim()) return doc.cause.trim();
  return '';
}

function getKeywordList(doc) {
  const kw = String(doc.keywords || '').trim();
  if (!kw) return [];
  const raw = kw
    .split(/[,，、；;]+/)
    .map((s) => s.trim())
    .filter((s) => s && s !== doc.category && s !== doc.subCategory);
  const seen = new Set();
  const out = [];
  for (const k of raw) {
    if (!seen.has(k)) {
      seen.add(k);
      out.push(k);
    }
  }
  return out;
}

function getDocSubtitle(doc) {
  const parts = [];
  if (doc.refNo) parts.push(doc.refNo);
  if (doc.caseNo) parts.push(doc.caseNo);
  if (doc.court) parts.push(doc.court);
  if (doc.judgeDate) parts.push(doc.judgeDate);
  return parts.join(' · ');
}

function enrichDoc(doc) {
  const resolvedCategory = resolveDocCategory(doc);
  const categoryBadge =
    resolvedCategory !== CaseCategory.OTHER
      ? resolvedCategory
      : doc.kind && doc.kind !== DocKind.OTHER && doc.kind !== DocKind.REFERENCE_CASE
      ? doc.kind
      : '文书';
  const displayCause = getDisplayCause(doc);
  const keywordList = getKeywordList(doc);
  const subtitle = getDocSubtitle(doc);
  const categoryCss = categoryCssClass(resolvedCategory);
  return {
    ...doc,
    resolvedCategory,
    categoryBadge,
    categoryCss,
    displayCause,
    keywordList,
    subtitle,
  };
}

// 外部官方检索链接（对应 LawTarget.swift）
const LawTarget = {
  wenshu(caseNo) {
    const u = new URL('https://wenshu.court.gov.cn/website/wenshu/181217BMTKHNT2W0/index.html');
    u.searchParams.set('pageId', '1');
    u.searchParams.set('s', '1');
    u.searchParams.set('c', '1');
    u.searchParams.set('sorttype', '1');
    u.searchParams.set('searchValue', String(caseNo || ''));
    return u.toString();
  },
  flkSearch(lawName) {
    const u = new URL('https://flk.npc.gov.cn/index');
    u.searchParams.set('type', '');
    u.searchParams.set('searchType', 'title;vague');
    u.searchParams.set('keyword', String(lawName || '').replace(/[《》]/g, '').trim());
    return u.toString();
  },
};

module.exports = {
  CaseCategory,
  CaseCategoryFilters,
  CaseSearchScopes,
  CaseSortOrders,
  DocKind,
  ParaKind,
  LawTarget,
  resolveCategory,
  categoryCssClass,
  matchesCategoryFilter,
  normalizeSearchScope,
  normalizeSortOrder,
  detectDocKind,
  isHeadingKind,
  headingLevel,
  resolveDocCategory,
  getCategoryBadge,
  getDisplayCause,
  getKeywordList,
  getDocSubtitle,
  enrichDoc,
};
