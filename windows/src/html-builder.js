'use strict';

/**
 * 案例纸面排版构建器（1:1 对应 Sources/CaseReaderCN/HTMLBuilder.swift）
 * 生成的 DOM 结构与类名同 Web/reader.css & Web/reader.js 完全对齐
 */

const { headingLevel, isHeadingKind, enrichDoc } = require('./models');
const { CiteRenderer } = require('./citations');

function splitTitle(raw) {
  const s = String(raw || '');
  for (const sep of ['——', '──']) {
    const idx = s.indexOf(sep);
    if (idx > 0) {
      const main = s.slice(0, idx).trim();
      const sub = s.slice(idx + sep.length).trim();
      if (main && sub) return [main, sub];
    }
  }
  return [s, null];
}

function formatRelatedLine(renderedHTML, raw) {
  const labels = ['一审：', '二审：', '再审：', '重审：', '复核：', '执行：', '原审：', '提审：'];
  for (const label of labels) {
    if (raw.startsWith(label) && renderedHTML.startsWith(label)) {
      const tag = label.slice(0, -1);
      const rest = renderedHTML.slice(label.length);
      return `<span class="inst-tag">${tag}</span>${rest}`;
    }
  }
  if (raw.startsWith('《')) {
    return `<span class="inst-tag statute-tag">法条</span>${renderedHTML}`;
  }
  return renderedHTML;
}

function isCenteredOrListLine(t) {
  const s = String(t || '');
  if (s.startsWith('判决如下') || s.startsWith('裁定如下')) return true;
  if (/^[（(]?[0-9一二三四五六七八九十]{1,3}[）)、.．]/.test(s)) return true;
  return false;
}

function structureOutline(paras) {
  const anchors = [
    { label: '裁判要旨', patterns: [/^裁判要旨/, /^关键词/, /^【裁判要旨】/] },
    { label: '当事人', patterns: [/^(上诉人|原审原告|原告|申请人)[（(]?/, /^当事人/] },
    { label: '上诉请求与理由', patterns: [/^(上诉人|申请人)[^。]{0,20}(上诉请求|请求)[：:]/, /^上诉请求/, /^再审请求/] },
    { label: '答辩意见', patterns: [/^(被上诉人|被申请人|原审被告|被告)[^。]{0,20}(答辩|辩称)[：:]/, /^答辩/] },
    { label: '一审认定事实', patterns: [/^一审(法院)?(经审理)?(查明|认定)/] },
    { label: '一审裁判理由', patterns: [/^一审法院认为/, /^一审(法院)?裁判理由/, /^原审法院认为/] },
    { label: '本院认为', patterns: [/^本院(经审理)?认为/, /^二审法院认为/, /^本院经审理认为/] },
    { label: '裁判主文', patterns: [/^(判决|裁定)如下[：:]?/, /^裁判结果/] },
    { label: '诉讼费用', patterns: [/^(一审|二审)?案件受理费/] },
    { label: '审判人员', patterns: [/^(审\s*判\s*长|审\s*判\s*员)/] },
    { label: '附录：相关法条', patterns: [/^附[：:]?(相关)?(法律|法条|条文)/] },
  ];

  const nodes = [];
  for (let i = 0; i < paras.length; i++) {
    const p = paras[i];
    if (!['body', 'signature', 'h1', 'meta'].includes(p.kind)) continue;
    for (const a of anchors) {
      for (const pat of a.patterns) {
        if (pat.test(p.text)) {
          if (!nodes.some((n) => n.title === a.label)) {
            nodes.push({
              idx: p.idx != null ? p.idx : i,
              level: 2,
              title: a.label,
              number: p.number > 0 ? p.number : null,
            });
          }
          break;
        }
      }
    }
    if (nodes.length >= 12) break;
  }
  return nodes;
}

function buildTOC(paras) {
  let nodes = [];
  for (const p of paras) {
    if (isHeadingKind(p.kind)) {
      const title = p.text.length > 60 ? `${p.text.slice(0, 58)}…` : p.text;
      nodes.push({
        idx: p.idx,
        level: headingLevel(p.kind),
        title,
        number: p.kind === 'body' ? p.number : null,
      });
    }
  }
  if (nodes.length <= 1) {
    nodes = structureOutline(paras);
  }
  return nodes;
}

function render(rawDoc, paras = []) {
  const doc = enrichDoc(rawDoc || {});
  let html = '';
  const toc = [];
  let citeCount = 0;

  const majorHeadings = paras.filter((p) => p.kind === 'h2');

  // 1. 判例汇编式庄重居中页眉
  html += '<header class="reporter-head">';

  html += '<div class="reporter-eyebrow">';
  if (doc.isGuiding) {
    html += '<span class="badge-guiding">最高人民法院指导性案例</span>';
  } else if (doc.refNo) {
    html += '<span class="badge-source">人民法院案例库 · 参考案例</span>';
  } else {
    html += '<span class="badge-source">司法裁判文书</span>';
  }
  if (doc.refNo) {
    html += `<span class="eyebrow-dot">·</span><span class="ref-code">入库编号 ${CiteRenderer.escape(doc.refNo)}</span>`;
  }
  html += '</div>';

  if (doc.refNo) {
    html += '<div class="reporter-banner">人 民 法 院 案 例 库</div>';
  } else if (doc.court) {
    html += `<div class="reporter-banner">${CiteRenderer.escape(doc.court)}</div>`;
  }

  html += '<div class="reporter-taxonomy">';
  html += `<span class="cat-badge ${doc.categoryCss}">${CiteRenderer.escape(doc.categoryBadge)}</span>`;
  if (doc.displayCause) {
    html += `<span class="cause-label">${CiteRenderer.escape(doc.displayCause)}</span>`;
  }
  if (doc.instance) {
    html += `<span class="tax-sep">·</span><span class="tax-meta">${CiteRenderer.escape(doc.instance)}</span>`;
  }
  if (doc.region) {
    html += `<span class="tax-sep">·</span><span class="tax-meta">${CiteRenderer.escape(doc.region)}</span>`;
  }
  html += '</div>';

  const [mainTitle, subTitle] = splitTitle(doc.title || '');
  html += `<h1 class="doc-title">${CiteRenderer.escape(mainTitle)}</h1>`;
  if (subTitle) {
    html += `<p class="doc-subtitle">——${CiteRenderer.escape(subTitle)}</p>`;
  }

  const docketItems = [];
  if (doc.court) {
    docketItems.push(`<span>${CiteRenderer.escape(doc.court)}</span>`);
  }
  if (doc.caseNo) {
    const r = CiteRenderer.render(doc.caseNo);
    citeCount += r.count;
    docketItems.push(`<span class="docket-no">${r.html}</span>`);
  }
  if (doc.judgeDate) {
    docketItems.push(`<span>裁判日期 ${CiteRenderer.escape(doc.judgeDate)}</span>`);
  } else if (doc.entryDate) {
    docketItems.push(`<span>入库日期 ${CiteRenderer.escape(doc.entryDate)}</span>`);
  }
  if (docketItems.length) {
    html += `<div class="docket-line">${docketItems.join('<span class="docket-sep">·</span>')}</div>`;
  }

  if (majorHeadings.length >= 2) {
    html += '<nav class="jump-bar" aria-label="章节跳转">';
    for (const h of majorHeadings) {
      html += `<button class="jump-btn" data-goto="${h.idx}">${CiteRenderer.escape(h.text)}</button>`;
    }
    html += '</nav>';
  }

  html += '</header>';

  // 2. 正文各节渲染
  let inBox = null; // 'syllabus' | 'related' | null

  function closeOpenBoxIfNeeded() {
    if (!inBox) return;
    if (inBox === 'syllabus') {
      const kws = doc.keywordList || [];
      if (kws.length) {
        html += '<div class="syllabus-keywords"><span class="kw-label">关键词</span>';
        for (const k of kws) {
          html += `<button class="kw-chip" data-kw="${CiteRenderer.escape(k)}">${CiteRenderer.escape(k)}</button>`;
        }
        html += '</div>';
      }
      html += '</section>';
    } else if (inBox === 'related') {
      html += '</section>';
    }
    inBox = null;
  }

  for (const p of paras) {
    switch (p.kind) {
      case 'h1': {
        closeOpenBoxIfNeeded();
        html += `<h1 class="doc-kind" data-idx="${p.idx}">${CiteRenderer.escape(p.text)}</h1>`;
        toc.push({ idx: p.idx, level: 2, title: p.text, number: null });
        break;
      }
      case 'h2': {
        closeOpenBoxIfNeeded();
        toc.push({ idx: p.idx, level: 2, title: p.text, number: null });
        if (p.text === '裁判要旨' || p.text === '裁决要旨') {
          inBox = 'syllabus';
          html += '<section class="syllabus-box">';
          html += `<h2 class="sec syllabus-head" data-idx="${p.idx}"><span class="syllabus-mark">裁判要旨</span></h2>`;
        } else if (p.text === '关联索引') {
          inBox = 'related';
          html += '<section class="related-box">';
          html += `<h2 class="sec related-head" data-idx="${p.idx}"><span>关联索引</span></h2>`;
        } else {
          const r = CiteRenderer.render(p.text);
          citeCount += r.count;
          html += `<h2 class="sec sec-1" data-idx="${p.idx}"><span>${r.html}</span></h2>`;
        }
        break;
      }
      case 'h3':
      case 'h4': {
        const r = CiteRenderer.render(p.text);
        citeCount += r.count;
        const tag = p.kind === 'h3' ? 'h3' : 'h4';
        const cls = p.kind === 'h3' ? 'sec sec-2' : 'sec sec-3';
        html += `<${tag} class="${cls}" data-idx="${p.idx}">${r.html}</${tag}>`;
        toc.push({ idx: p.idx, level: headingLevel(p.kind), title: p.text, number: null });
        break;
      }
      case 'meta': {
        const r = CiteRenderer.render(p.text);
        citeCount += r.count;
        html += `<p class="meta-line" data-idx="${p.idx}">${r.html}</p>`;
        break;
      }
      case 'signature': {
        const r = CiteRenderer.render(p.text);
        citeCount += r.count;
        html += `<p class="sig-line" data-idx="${p.idx}">${r.html}</p>`;
        break;
      }
      case 'body':
      default: {
        const r = CiteRenderer.render(p.text);
        citeCount += r.count;
        const isSyllabus = inBox === 'syllabus';
        const isRelated = inBox === 'related';
        const noIndent = isSyllabus || isRelated || isCenteredOrListLine(p.text);
        const classes = ['para'];
        if (noIndent) classes.push('no-indent');
        if (isSyllabus) classes.push('syllabus-para');
        if (isRelated) classes.push('related-para');
        html += `<p class="${classes.join(' ')}" data-idx="${p.idx}" data-number="${p.number}">`;
        html += `<span class="pnum">${p.number}</span>`;
        if (isRelated) {
          html += formatRelatedLine(r.html, p.text);
        } else {
          html += r.html;
        }
        html += '</p>';
        break;
      }
    }
  }
  closeOpenBoxIfNeeded();

  let finalToc = toc;
  if (finalToc.length <= 1) {
    finalToc = buildTOC(paras);
  }
  return { html, toc: finalToc, citeCount };
}

const HTMLBuilder = {
  render,
  buildTOC,
  isCenteredOrListLine,
};

module.exports = {
  HTMLBuilder,
};
