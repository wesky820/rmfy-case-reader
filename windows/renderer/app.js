/* global caseReaderAPI */
'use strict';

(function () {
  const CATEGORY_FILTERS = ['全部', '刑事', '民事', '行政', '执行', '国家赔偿', '调解', '指导性'];
  const CATEGORY_DOTS = {
    刑事: '#c83038',
    民事: '#246bce',
    行政: '#17857d',
    执行: '#c2731a',
    国家赔偿: '#7d47b8',
    调解: '#288f56',
    指导性: '#cc851a',
  };

  const CROSS_PLATFORM_FONTS = {
    songti: '"Songti SC", "STSong", "SimSun", "NSimSun", "Source Han Serif SC", "Noto Serif CJK SC", Georgia, serif',
    pingfang: '"Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI", -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", sans-serif',
    kaiti: '"Kaiti SC", "STKaiti", "KaiTi", "KaiTi_GB2312", "SimSun", serif',
    fangsong: '"STFangsong", "Fangsong SC", "FangSong", "FangSong_GB2312", "SimSun", serif',
    heiti: '"SimHei", "Microsoft YaHei", "Heiti SC", "PingFang SC", "Noto Sans CJK SC", sans-serif',
  };

  const AI_SUGGESTIONS = [
    '提炼本案核心裁判规则与适用要件',
    '梳理本案争议焦点与法院说理逻辑',
    '本案的举证责任是如何分配的',
    '分析本案关联法条的解释边界',
  ];

  const state = {
    readyForTest: false,
    platform: caseReaderAPI.platform,
    totalDocs: 0,
    categoryCounts: {},
    subCategories: [],
    readerHtmlUrl: '../app-web/reader.html',

    // 侧边栏检索/浏览状态
    showSidebar: true,
    showInspector: true,
    inspectorTab: 'guide', // guide | notes | ai
    caseQuery: '',
    categoryFilter: '全部',
    subCategoryFilter: '',
    searchScope: 'all',
    sortOrder: 'relevance',
    browseItems: [],
    browseTotal: 0,
    browseLoadingMore: false,
    searchResults: [],
    searchTokens: [],

    // 当前打开文书状态
    currentBundle: null, // { doc, paras, html, toc, citeCount, annotations, savedPosition, hasPdf, pdfUrl }
    currentDocTitle: '',
    activeParaIdx: 0,
    activeParaNumber: 0,
    selectedAnnotationId: null,
    editingAnnotationId: null,
    viewMode: 'html', // html | pdf

    // 阅读器与帧就绪状态
    readerSettings: {
      font: 'songti',
      size: 17,
      leading: 1.92,
      width: 38,
      theme: 'system',
      numbers: true,
      indent: 2,
    },
    traySettings: {
      showInTray: true,
      minimizeToTrayOnClose: true,
      shortcutPreset: 'Alt+CommandOrControl+K',
    },
    systemIsDark: false,
    mainFrameReady: false,
    compareFrameReady: false,
    pendingOpenOpts: null,

    // 文内查找状态
    showFindBar: false,
    findText: '',
    findCount: 0,
    findCurrent: 0,

    // 双栏对照状态
    showCompare: false,
    compareLinked: true,
    compareBundle: null,
    suppressScrollSyncUntil: 0,

    // 批注弹窗草稿
    noteDraft: null,

    // AI 状态
    aiConfig: null,
    aiMessages: [],
    aiStreaming: false,
    activeAIReqId: 0,
    settingsDraftByPreset: {},
    settingsSelectedPreset: 'openai',
    settingsFetchedModels: [],

    // 北大法宝 MCP 工作台状态
    pkuConfig: null,
    pkuQuery: '',
    pkuLoading: false,
    pkuResult: null,
    pkuSelectedItem: null,
    pkuFullTextLoading: false,
    pkuFullTextSource: '',
    pkuFullTextNote: '',
  };

  window.__CR_APP_STATE__ = state;

  // ---------- DOM 辅助 ----------
  const $ = (id) => document.getElementById(id);

  function escapeHtml(s) {
    return String(s == null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  let toastTimer = null;
  function showToast(msg) {
    if (!msg) return;
    const el = $('toast');
    el.textContent = msg;
    el.classList.remove('hidden');
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.add('hidden'), 2400);
  }

  function effectiveTheme() {
    if (state.readerSettings.theme === 'system') {
      return state.systemIsDark ? 'dark' : 'light';
    }
    return state.readerSettings.theme || 'light';
  }

  function readerSettingsPayload() {
    return {
      ...state.readerSettings,
      effectiveTheme: effectiveTheme(),
    };
  }

  function pillClassForCategory(cat) {
    switch (cat) {
      case '刑事': return 'pill-criminal';
      case '民事': return 'pill-civil';
      case '行政': return 'pill-admin';
      case '执行':
      case '执行实施': return 'pill-exec';
      case '国家赔偿': return 'pill-comp';
      case '调解': return 'pill-med';
      default: return 'pill-other';
    }
  }

  function renderHighlightedBrackets(rawText) {
    const s = String(rawText || '');
    let html = '';
    let rest = s;
    while (true) {
      const open = rest.indexOf('【');
      if (open < 0) break;
      html += escapeHtml(rest.slice(0, open));
      const after = rest.slice(open + 1);
      const close = after.indexOf('】');
      if (close < 0) {
        html += escapeHtml(rest.slice(open));
        return html;
      }
      html += `<span class="hit-kw">${escapeHtml(after.slice(0, close))}</span>`;
      rest = after.slice(close + 1);
    }
    html += escapeHtml(rest);
    return html;
  }

  function markQueryTermsInTitle(title, tokens) {
    let s = String(title || '');
    const sorted = [...(tokens || [])].filter(Boolean).sort((a, b) => b.length - a.length);
    for (const t of sorted) {
      const esc = t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      s = s.replace(new RegExp(`【${esc}】`, 'gi'), (m) => m.slice(1, -1));
      s = s.replace(new RegExp(esc, 'gi'), (m) => `【${m}】`);
    }
    return s;
  }

  // ---------- 阅读器子 Frame 交互与 Windows/macOS 字体注入 ----------
  function applyCrossPlatformFontToFrame(frameEl) {
    try {
      const docEl = frameEl && frameEl.contentDocument && frameEl.contentDocument.documentElement;
      if (!docEl) return;
      const fontStack = CROSS_PLATFORM_FONTS[state.readerSettings.font] || CROSS_PLATFORM_FONTS.songti;
      docEl.style.setProperty('--reader-font', fontStack);
      docEl.style.setProperty('--font-serif', CROSS_PLATFORM_FONTS.songti);
      docEl.style.setProperty('--font-sans', CROSS_PLATFORM_FONTS.pingfang);
    } catch (_) {}
  }

  function bindFrameShortcuts(frameEl) {
    try {
      const win = frameEl && frameEl.contentWindow;
      if (!win || win.__crShortcutsBound) return;
      win.__crShortcutsBound = true;
      win.addEventListener('keydown', handleGlobalKeydown);
    } catch (_) {}
  }

  function callMainReaderCR(fnName, ...args) {
    const frame = $('reader-frame');
    const cr = frame && frame.contentWindow && frame.contentWindow.CR;
    if (!cr || typeof cr[fnName] !== 'function') return undefined;
    const res = cr[fnName](...args);
    if (fnName === 'setDoc' || fnName === 'setSettings') {
      applyCrossPlatformFontToFrame(frame);
      bindFrameShortcuts(frame);
    }
    return res;
  }

  function callCompareReaderCR(fnName, ...args) {
    const frame = $('compare-frame');
    const cr = frame && frame.contentWindow && frame.contentWindow.CR;
    if (!cr || typeof cr[fnName] !== 'function') return undefined;
    const res = cr[fnName](...args);
    if (fnName === 'setDoc' || fnName === 'setSettings') {
      applyCrossPlatformFontToFrame(frame);
      bindFrameShortcuts(frame);
    }
    return res;
  }

  function applyThemeAndSettingsEverywhere() {
    document.documentElement.dataset.theme = effectiveTheme();
    syncTypographyPopoverControls();
    if (state.mainFrameReady) {
      callMainReaderCR('setSettings', readerSettingsPayload());
    }
    if (state.compareFrameReady && state.showCompare) {
      callCompareReaderCR('setSettings', readerSettingsPayload());
    }
  }

  function pushBundleToFrame(bundle, targetFrame = 'main', opts = {}) {
    if (!bundle || !bundle.doc) return;
    const doc = bundle.doc;
    const payload = {
      docID: doc.id,
      meta: {
        id: doc.id,
        title: doc.title,
        caseNo: doc.caseNo,
        court: doc.court,
        cause: doc.displayCause,
        kind: doc.kind,
        refNo: doc.refNo,
        category: doc.categoryBadge,
        subCategory: doc.subCategory,
        region: doc.region,
        instance: doc.instance,
        keywords: doc.keywords,
        holding: doc.holding,
        relatedIndex: doc.relatedIndex,
        pdfPath: doc.pdfPath,
        judgeDate: doc.judgeDate,
        charCount: doc.charCount,
        pageCount: doc.pageCount,
      },
      html: bundle.html,
      toc: (bundle.toc || []).map((t) => ({ idx: t.idx, level: t.level, title: t.title })),
      settings: readerSettingsPayload(),
      annotations: (bundle.annotations || []).map((a) => ({
        id: a.id,
        paraIdx: a.paraIdx,
        loc: a.loc,
        len: a.len,
        text: a.text,
        note: a.note,
        color: a.color,
        kind: a.kind === '批注' ? 'note' : 'highlight',
      })),
    };

    if (targetFrame === 'compare') {
      if (state.compareFrameReady) {
        callCompareReaderCR('setDoc', payload);
      }
      return;
    }

    if (!state.mainFrameReady) {
      state.pendingOpenOpts = opts;
      return;
    }

    callMainReaderCR('setDoc', payload);
    state.readyForTest = true;

    const highlightQuery =
      opts.highlightQuery || (state.showFindBar && state.findText ? state.findText : '');
    if (highlightQuery) {
      setTimeout(() => {
        callMainReaderCR('findInDoc', highlightQuery);
        if (opts.targetParaIdx != null) {
          callMainReaderCR('gotoParaIdx', opts.targetParaIdx, true);
        }
      }, 90);
    } else if (opts.targetParaIdx != null) {
      setTimeout(() => callMainReaderCR('gotoParaIdx', opts.targetParaIdx, true), 90);
    } else if (bundle.savedPosition > 0) {
      setTimeout(() => callMainReaderCR('gotoParaIdx', bundle.savedPosition, false), 140);
    }
  }

  // ---------- 左侧栏渲染 ----------
  function renderCategoryChips() {
    const wrap = $('category-chips');
    wrap.innerHTML = '';
    for (const f of CATEGORY_FILTERS) {
      const btn = document.createElement('button');
      const selected = state.categoryFilter === f;
      btn.className = `cat-chip${selected ? ' selected' : ''}`;
      const dotColor = CATEGORY_DOTS[f];
      const count = state.categoryCounts[f] || 0;
      btn.innerHTML =
        (dotColor
          ? `<span class="cat-dot" style="background:${selected ? 'currentColor' : dotColor};"></span>`
          : '') +
        `<span>${escapeHtml(f)}</span>` +
        (selected && count > 0 ? `<span style="opacity:0.86;font-size:10px;">${count}</span>` : '');
      btn.onclick = () => {
        state.categoryFilter = f;
        state.subCategoryFilter = '';
        refreshCaseList();
      };
      wrap.appendChild(btn);
    }
    $('total-docs-pill').textContent = `${(state.totalDocs || 0).toLocaleString()} 篇`;
  }

  function renderSubCategoryOptions() {
    const sel = $('subcat-select');
    const cur = state.subCategoryFilter;
    let html = '<option value="">案由/罪名</option>';
    for (const item of state.subCategories || []) {
      const isSel = item.name === cur ? ' selected' : '';
      html += `<option value="${escapeHtml(item.name)}"${isSel}>${escapeHtml(item.name)} (${item.count})</option>`;
    }
    sel.innerHTML = html;
    sel.classList.toggle('active-filter', Boolean(cur));
    $('scope-select').classList.toggle('active-filter', state.searchScope !== 'all');
    $('sort-select').classList.toggle('active-filter', state.sortOrder !== 'relevance');
  }

  function isSearchActive() {
    return state.caseQuery.trim().length > 0;
  }

  function renderCaseList() {
    const container = $('case-list');
    container.innerHTML = '';
    const searching = isSearchActive();
    $('btn-clear-search').classList.toggle('hidden', !searching);

    if (searching) {
      $('hit-count-label').textContent = `${state.searchResults.length} 案`;
      if (!state.searchResults.length) {
        const empty = document.createElement('div');
        empty.className = 'empty-state';
        empty.innerHTML = `
          <div style="font-size:26px;opacity:0.45;">⌕</div>
          <div style="font-weight:600;color:var(--text-primary);">未检索到匹配的本地案例</div>
          <div style="font-size:11px;">支持多词组合（如「诈骗 从犯」）或连写法条（如「民法典第465条」）</div>
          <button id="btn-empty-pku" class="primary-btn" style="margin-top:6px;">在北大法宝 MCP 检索全文案例</button>
        `;
        container.appendChild(empty);
        const btnPku = empty.querySelector('#btn-empty-pku');
        if (btnPku) btnPku.onclick = () => openPKUModal(state.caseQuery);
        return;
      }

      const frag = document.createDocumentFragment();
      for (const res of state.searchResults) {
        const doc = res.doc;
        const selected = state.currentBundle?.doc?.id === doc.id;
        const card = document.createElement('div');
        card.className = `case-card search-card${selected ? ' selected' : ''}`;
        card.dataset.docId = doc.id;

        const markedTitle = markQueryTermsInTitle(doc.title, state.searchTokens);
        card.innerHTML = `
          <div class="card-top-row">
            <span class="pill ${pillClassForCategory(doc.resolvedCategory)}">${escapeHtml(doc.categoryBadge)}</span>
            ${doc.isGuiding ? '<span class="pill pill-guiding">指导</span>' : ''}
            ${doc.displayCause ? `<span class="card-cause">${escapeHtml(doc.displayCause)}</span>` : ''}
            <span class="matched-field-badge">${escapeHtml(res.matchedField)}</span>
          </div>
          <div class="card-title">${renderHighlightedBrackets(markedTitle)}</div>
          ${res.snippet ? `<div class="card-snippet">${renderHighlightedBrackets(res.snippet)}</div>` : ''}
          <div class="card-meta">${escapeHtml([doc.refNo, doc.court].filter(Boolean).join(' · '))}</div>
        `;
        card.onclick = () =>
          openDocument(doc.id, {
            targetParaIdx: res.targetParaIdx,
            highlightQuery: state.caseQuery.trim(),
          });
        card.oncontextmenu = (e) => showDocContextMenu(e, doc);
        frag.appendChild(card);
      }
      container.appendChild(frag);
    } else {
      $('hit-count-label').textContent =
        state.browseTotal > 0 ? `${state.browseTotal.toLocaleString()} 篇` : '';
      const frag = document.createDocumentFragment();
      for (const doc of state.browseItems) {
        frag.appendChild(buildBrowseCardElement(doc));
      }
      container.appendChild(frag);
    }
  }

  function buildBrowseCardElement(doc) {
    const selected = state.currentBundle?.doc?.id === doc.id;
    const card = document.createElement('div');
    card.className = `case-card${selected ? ' selected' : ''}`;
    card.dataset.docId = doc.id;
    const metaRight = doc.caseNo || doc.refNo;
    card.innerHTML = `
      <div class="card-top-row">
        <span class="pill ${pillClassForCategory(doc.resolvedCategory)}">${escapeHtml(doc.categoryBadge)}</span>
        ${doc.isGuiding ? '<span class="pill pill-guiding">指导</span>' : ''}
        ${doc.displayCause ? `<span class="card-cause">${escapeHtml(doc.displayCause)}</span>` : ''}
      </div>
      <div class="card-title">${escapeHtml(doc.title)}</div>
      <div class="card-meta">${escapeHtml([doc.court, metaRight].filter(Boolean).join(' · '))}</div>
    `;
    card.onclick = () => openDocument(doc.id);
    card.oncontextmenu = (e) => showDocContextMenu(e, doc);
    return card;
  }

  function highlightSelectedCardInList() {
    const curId = state.currentBundle?.doc?.id;
    document.querySelectorAll('#case-list .case-card').forEach((el) => {
      el.classList.toggle('selected', el.dataset.docId === curId);
    });
  }

  async function refreshCaseList() {
    renderCategoryChips();
    if (isSearchActive()) {
      const res = await caseReaderAPI.searchCases({
        query: state.caseQuery,
        categoryFilter: state.categoryFilter,
        subCategoryFilter: state.subCategoryFilter,
        scope: state.searchScope,
        sort: state.sortOrder,
        limit: 300,
      });
      state.searchResults = res.results || [];
      state.searchTokens = res.tokens || [];
      state.subCategories = res.subCategories || state.subCategories;
      renderSubCategoryOptions();
      renderCaseList();
    } else {
      const res = await caseReaderAPI.browseCases({
        categoryFilter: state.categoryFilter,
        subCategoryFilter: state.subCategoryFilter,
        sortOrder: state.sortOrder,
        offset: 0,
        limit: 250,
      });
      state.browseItems = res.items || [];
      state.browseTotal = res.total || 0;
      if (res.categoryCounts) state.categoryCounts = res.categoryCounts;
      if (res.subCategories) state.subCategories = res.subCategories;
      renderCategoryChips();
      renderSubCategoryOptions();
      renderCaseList();
    }
  }

  async function loadMoreBrowseItemsIfNeeded() {
    if (isSearchActive() || state.browseLoadingMore) return;
    if (state.browseItems.length >= state.browseTotal) return;
    state.browseLoadingMore = true;
    try {
      const res = await caseReaderAPI.browseCases({
        categoryFilter: state.categoryFilter,
        subCategoryFilter: state.subCategoryFilter,
        sortOrder: state.sortOrder,
        offset: state.browseItems.length,
        limit: 200,
      });
      const items = res.items || [];
      state.browseItems.push(...items);
      const container = $('case-list');
      const frag = document.createDocumentFragment();
      for (const doc of items) frag.appendChild(buildBrowseCardElement(doc));
      container.appendChild(frag);
    } finally {
      state.browseLoadingMore = false;
    }
  }

  // ---------- 打开案例与更新顶栏/右栏 ----------
  async function openDocument(docID, opts = {}) {
    if (!docID) return;
    const bundle = await caseReaderAPI.openDoc({ docID, markTouched: true });
    if (!bundle) return;
    applyOpenedBundle(bundle, opts);
  }

  function applyOpenedBundle(bundle, opts = {}) {
    state.currentBundle = bundle;
    state.currentDocTitle = bundle.doc.title;
    state.activeParaIdx = 0;
    if (state.viewMode === 'pdf' && !bundle.hasPdf) {
      state.viewMode = 'html';
    }
    updateToolbarForCurrentDoc();
    syncViewModeSurface();
    pushBundleToFrame(bundle, 'main', opts);
    highlightSelectedCardInList();
    renderInspector();

    if (state.showCompare && !state.compareBundle) {
      autoPickCompareDoc();
    }
  }

  function updateToolbarForCurrentDoc() {
    const bundle = state.currentBundle;
    if (!bundle || !bundle.doc) {
      $('toolbar-title').textContent = '人民法院案例库阅读器';
      $('toolbar-subtitle').textContent = '从左侧选择或检索入库案例';
      $('source-toggle').classList.add('disabled');
      return;
    }
    const doc = bundle.doc;
    $('toolbar-title').textContent = doc.title;
    const parts = [doc.categoryBadge];
    if (doc.displayCause) parts.push(doc.displayCause);
    if (doc.caseNo) parts.push(doc.caseNo);
    else if (doc.refNo) parts.push(doc.refNo);
    $('toolbar-subtitle').textContent = parts.join(' · ');
    $('source-toggle').classList.toggle('disabled', !bundle.hasPdf);
  }

  function syncViewModeSurface() {
    const isPdf = state.viewMode === 'pdf' && state.currentBundle?.hasPdf;
    $('reader-frame').classList.toggle('hidden', Boolean(isPdf));
    $('pdf-frame').classList.toggle('hidden', !isPdf);
    if (isPdf && state.currentBundle.pdfUrl) {
      if ($('pdf-frame').src !== state.currentBundle.pdfUrl) {
        $('pdf-frame').src = state.currentBundle.pdfUrl;
      }
    }
    document.querySelectorAll('#source-toggle button').forEach((b) => {
      b.classList.toggle('active', b.dataset.mode === (isPdf ? 'pdf' : 'html'));
    });
  }

  // ---------- 右侧检查器三栏（导读 / 批注 / AI 研读） ----------
  function switchInspectorTab(tab) {
    state.inspectorTab = tab;
    if (!state.showInspector) {
      state.showInspector = true;
      $('inspector').classList.remove('hidden');
      $('btn-toggle-inspector').classList.add('active');
    }
    document.querySelectorAll('#inspector-tab-btns button').forEach((b) => {
      b.classList.toggle('active', b.dataset.tab === tab);
    });
    $('guide-tab-view').classList.toggle('hidden', tab !== 'guide');
    $('notes-tab-view').classList.toggle('hidden', tab !== 'notes');
    $('ai-tab-view').classList.toggle('hidden', tab !== 'ai');
    renderInspector();
  }

  function renderInspector() {
    if (state.inspectorTab === 'guide') renderGuidePanel();
    else if (state.inspectorTab === 'notes') renderNotesPanel();
    else if (state.inspectorTab === 'ai') renderAIPanel();
  }

  function renderGuidePanel() {
    const container = $('guide-tab-view');
    const bundle = state.currentBundle;
    if (!bundle || !bundle.doc) {
      container.innerHTML = `<div class="empty-state"><div>选择案例后查看结构化导读</div></div>`;
      return;
    }
    const doc = bundle.doc;
    const toc = bundle.toc || [];
    const laws = doc.lawRefs || [];
    const history = doc.historyLines || [];

    let activeTocIdx = -1;
    for (const n of toc) {
      if (n.idx <= state.activeParaIdx) activeTocIdx = n.idx;
    }

    const procRegion = [doc.instance, doc.region].filter(Boolean).join(' · ');

    let html = `
      <div class="ins-section">
        <div class="ins-section-title">案例档案</div>
        <div class="ins-card">
          <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;margin-bottom:8px;padding-bottom:8px;border-bottom:1px solid var(--border);">
            <span class="pill ${pillClassForCategory(doc.resolvedCategory)}">${escapeHtml(doc.categoryBadge)}</span>
            ${doc.isGuiding ? '<span class="pill pill-guiding">指导</span>' : ''}
            ${
              doc.displayCause
                ? `<button class="mini-action-btn" data-filter-cause="${escapeHtml(doc.displayCause)}" title="筛选同案由/罪名案例">${escapeHtml(doc.displayCause)} ⌕</button>`
                : ''
            }
          </div>
          ${
            doc.refNo
              ? `<div class="meta-row"><span class="meta-label">入库编号</span><span class="meta-val mono">${escapeHtml(doc.refNo)}</span><button class="mini-action-btn" data-copy-val="${escapeHtml(doc.refNo)}" data-copy-lbl="已复制入库编号">复制</button></div>`
              : ''
          }
          ${
            doc.caseNo
              ? `<div class="meta-row"><span class="meta-label">审理案号</span><span class="meta-val">${escapeHtml(doc.caseNo)}</span><button class="mini-action-btn" data-copy-val="${escapeHtml(doc.caseNo)}" data-copy-lbl="已复制案号">复制</button><button class="mini-action-btn" data-pku-case="${escapeHtml(doc.caseNo)}">法宝查原文</button></div>`
              : ''
          }
          ${doc.court ? `<div class="meta-row"><span class="meta-label">审理法院</span><span class="meta-val">${escapeHtml(doc.court)}</span></div>` : ''}
          ${procRegion ? `<div class="meta-row"><span class="meta-label">程序地域</span><span class="meta-val">${escapeHtml(procRegion)}</span></div>` : ''}
          ${doc.judgeDate ? `<div class="meta-row"><span class="meta-label">裁判日期</span><span class="meta-val mono">${escapeHtml(doc.judgeDate)}</span></div>` : ''}
          ${doc.entryDate ? `<div class="meta-row"><span class="meta-label">入库日期</span><span class="meta-val mono">${escapeHtml(doc.entryDate)}</span></div>` : ''}
          <div class="meta-row"><span class="meta-label">正文字数</span><span class="meta-val">${Number(doc.charCount || 0).toLocaleString()} 字</span></div>
        </div>
      </div>
    `;

    if (toc.length) {
      html += `<div class="ins-section"><div class="ins-section-title">篇章目录</div><div class="ins-card" style="padding:6px;">`;
      for (const n of toc) {
        const isActive = n.idx === activeTocIdx;
        const indentPx = Math.max(0, (n.level || 2) - 2) * 10;
        html += `
          <button class="toc-item${isActive ? ' active' : ''}" data-toc-idx="${n.idx}" style="padding-left:${7 + indentPx}px;">
            <span class="toc-bar"></span>
            <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${escapeHtml(n.title)}</span>
          </button>
        `;
      }
      html += `</div></div>`;
    }

    if (laws.length) {
      html += `<div class="ins-section"><div class="ins-section-title">关联法条 (${laws.length})</div><div class="ins-card">`;
      for (const law of laws) {
        html += `
          <div class="law-ref-row">
            <button class="law-ref-btn" data-flash-law="${escapeHtml(law)}" title="在正文中闪烁定位">${escapeHtml(law)}</button>
            <button class="mini-action-btn" data-search-law="${escapeHtml(law)}" title="在本库检索适用该法条的全部案例">搜同法条</button>
          </div>
        `;
      }
      html += `</div></div>`;
    }

    if (history.length) {
      html += `<div class="ins-section"><div class="ins-section-title">历审裁判</div><div class="ins-card">`;
      history.forEach((line, idx) => {
        const caseNoMatch = line.match(/[（(]\d{4}[）)][^号，,。；;）)\s]{2,30}号/);
        const cno = caseNoMatch ? caseNoMatch[0].replace(/\(/g, '（').replace(/\)/g, '）') : '';
        html += `
          <div style="${idx > 0 ? 'padding-top:7px;margin-top:7px;border-top:1px solid var(--border);' : ''}">
            <div style="font-size:11.5px;color:var(--text-secondary);line-height:1.5;user-select:text;">${escapeHtml(line)}</div>
            ${
              cno
                ? `<button class="mini-action-btn" style="margin-top:4px;" data-pku-case="${escapeHtml(cno)}">在北大法宝核查 ${escapeHtml(cno)} 原文</button>`
                : ''
            }
          </div>
        `;
      });
      html += `</div></div>`;
    }

    container.innerHTML = html;

    container.querySelectorAll('[data-copy-val]').forEach((btn) => {
      btn.onclick = async () => {
        await caseReaderAPI.copyText(btn.dataset.copyVal);
        showToast(btn.dataset.copyLbl || '已复制');
      };
    });
    container.querySelectorAll('[data-filter-cause]').forEach((btn) => {
      btn.onclick = () => {
        state.showSidebar = true;
        $('sidebar').classList.remove('hidden');
        state.subCategoryFilter =
          state.subCategoryFilter === btn.dataset.filterCause ? '' : btn.dataset.filterCause;
        refreshCaseList();
      };
    });
    container.querySelectorAll('[data-pku-case]').forEach((btn) => {
      btn.onclick = () => openPKUModal(btn.dataset.pkuCase);
    });
    container.querySelectorAll('[data-toc-idx]').forEach((btn) => {
      btn.onclick = () => {
        if (state.viewMode === 'pdf') {
          state.viewMode = 'html';
          syncViewModeSurface();
        }
        callMainReaderCR('gotoParaIdx', Number(btn.dataset.tocIdx), true);
      };
    });
    container.querySelectorAll('[data-flash-law]').forEach((btn) => {
      btn.onclick = () => {
        if (state.viewMode === 'pdf') {
          state.viewMode = 'html';
          syncViewModeSurface();
        }
        const hits = callMainReaderCR('flashCite', btn.dataset.flashLaw);
        if (!hits) showToast('该法条位于关联索引或标题元数据中');
      };
    });
    container.querySelectorAll('[data-search-law]').forEach((btn) => {
      btn.onclick = () => {
        const q = btn.dataset.searchLaw.replace(/《/g, '').replace(/》/g, ' ');
        triggerLibrarySearch(q, 'statute');
      };
    });
  }

  function updateActiveTocHighlight() {
    if (state.inspectorTab !== 'guide' || !state.currentBundle) return;
    const toc = state.currentBundle.toc || [];
    let activeTocIdx = -1;
    for (const n of toc) {
      if (n.idx <= state.activeParaIdx) activeTocIdx = n.idx;
    }
    document.querySelectorAll('#guide-tab-view .toc-item').forEach((el) => {
      el.classList.toggle('active', Number(el.dataset.tocIdx) === activeTocIdx);
    });
  }

  function colorDotHex(c) {
    switch (c) {
      case '绿色': return '#34c759';
      case '蓝色': return '#3b82f6';
      case '粉色': return '#ec4899';
      default: return '#f59e0b';
    }
  }

  function renderNotesPanel() {
    const listEl = $('notes-list');
    const anns = [...(state.currentBundle?.annotations || [])].sort((a, b) => a.paraIdx - b.paraIdx);
    $('notes-count-label').textContent = `共 ${anns.length} 条批注`;

    if (!anns.length) {
      listEl.innerHTML = `
        <div class="empty-state">
          <div style="font-size:24px;opacity:0.5;">✎</div>
          <div>在正文中划词即可四色高亮或撰写批注</div>
          <div style="font-size:11px;color:var(--text-tertiary);">批注将实时同步对齐在纸面右侧边注栏</div>
        </div>
      `;
      return;
    }

    const paras = state.currentBundle?.paras || [];
    let html = '';
    for (const a of anns) {
      const p = paras.find((x) => x.idx === a.paraIdx);
      const pNum = p ? p.number : '?';
      const isEditing = state.editingAnnotationId === a.id;
      const isSel = state.selectedAnnotationId === a.id;
      const quote = a.text.length > 74 ? `${a.text.slice(0, 74)}…` : a.text;
      html += `
        <div class="ann-card${isSel ? ' selected' : ''}" data-ann-card="${escapeHtml(a.id)}" data-para-idx="${a.paraIdx}">
          <div style="display:flex;align-items:center;gap:6px;">
            <span style="width:8px;height:8px;border-radius:50%;background:${colorDotHex(a.color)};"></span>
            <span style="font-size:10.5px;font-weight:600;color:var(--text-secondary);">第 ${pNum} 段</span>
            <span style="margin-left:auto;display:flex;gap:6px;">
              <button class="mini-action-btn" data-edit-ann="${escapeHtml(a.id)}">${isEditing ? '保存' : '编辑'}</button>
              <button class="mini-action-btn" style="color:var(--danger);" data-del-ann="${escapeHtml(a.id)}">删除</button>
            </span>
          </div>
          <div class="ann-quote">「${escapeHtml(quote)}」</div>
          ${
            isEditing
              ? `<textarea class="form-input" data-edit-textarea="${escapeHtml(a.id)}" style="width:100%;height:64px;margin-top:4px;">${escapeHtml(a.note || '')}</textarea>`
              : a.note
              ? `<div class="ann-note-body">${escapeHtml(a.note)}</div>`
              : ''
          }
        </div>
      `;
    }
    listEl.innerHTML = html;

    listEl.querySelectorAll('[data-ann-card]').forEach((card) => {
      card.onclick = (e) => {
        if (e.target.closest('button') || e.target.closest('textarea')) return;
        callMainReaderCR('gotoParaIdx', Number(card.dataset.paraIdx), true);
      };
    });
    listEl.querySelectorAll('[data-edit-ann]').forEach((btn) => {
      btn.onclick = async (e) => {
        e.stopPropagation();
        const id = btn.dataset.editAnn;
        if (state.editingAnnotationId === id) {
          const ta = listEl.querySelector(`[data-edit-textarea="${id}"]`);
          const newNote = ta ? ta.value : '';
          const res = await caseReaderAPI.updateAnnotation({
            id,
            docID: state.currentBundle.doc.id,
            note: newNote,
          });
          state.editingAnnotationId = null;
          syncUpdatedAnnotations(res.annotations);
        } else {
          state.editingAnnotationId = id;
          renderNotesPanel();
        }
      };
    });
    listEl.querySelectorAll('[data-del-ann]').forEach((btn) => {
      btn.onclick = async (e) => {
        e.stopPropagation();
        await deleteAnnotationById(btn.dataset.delAnn);
      };
    });
  }

  function syncUpdatedAnnotations(annotations) {
    if (!state.currentBundle) return;
    state.currentBundle.annotations = annotations || [];
    callMainReaderCR(
      'setAnnotations',
      state.currentBundle.annotations.map((a) => ({
        id: a.id,
        paraIdx: a.paraIdx,
        loc: a.loc,
        len: a.len,
        text: a.text,
        note: a.note,
        color: a.color,
        kind: a.kind === '批注' ? 'note' : 'highlight',
      }))
    );
    if (state.inspectorTab === 'notes') renderNotesPanel();
  }

  async function deleteAnnotationById(id) {
    if (!state.currentBundle?.doc) return;
    const res = await caseReaderAPI.deleteAnnotation({
      id,
      docID: state.currentBundle.doc.id,
    });
    syncUpdatedAnnotations(res.annotations);
    showToast('已删除批注');
  }

  // ---------- AI 研读面板与实时 SSE 流式渲染 ----------
  function extractParaRefNumbers(content) {
    const out = [];
    const seen = new Set();
    const re = /第\s*([0-9]{1,5})\s*段/g;
    let m;
    while ((m = re.exec(String(content || ''))) !== null) {
      const n = parseInt(m[1], 10);
      if (n > 0 && !seen.has(n)) {
        seen.add(n);
        out.push(n);
      }
    }
    return out;
  }

  function renderAIPanel() {
    const cfg = state.aiConfig;
    if (!cfg) return;
    const active = cfg.activeProvider;
    $('ai-ready-dot').classList.toggle('ready', Boolean(active && active.isReady));

    const quickSel = $('ai-quick-provider');
    quickSel.innerHTML = cfg.presets
      .map(
        (p) =>
          `<option value="${escapeHtml(p.id)}"${p.id === cfg.activeProviderId ? ' selected' : ''}>${escapeHtml(
            p.shortName
          )}${p.isReady ? '' : ' (待填Key)'}</option>`
      )
      .join('');
    $('ai-model-badge').textContent = active ? active.model : '';

    $('btn-ai-send').classList.toggle('hidden', state.aiStreaming);
    $('btn-ai-stop').classList.toggle('hidden', !state.aiStreaming);

    const msgWrap = $('ai-messages');
    if (!active.isReady) {
      msgWrap.innerHTML = `
        <div class="empty-state">
          <div style="font-size:24px;">✦</div>
          <div style="font-weight:650;color:var(--text-primary);">配置 AI 接口启用原文精读问答</div>
          <div style="font-size:11.5px;line-height:1.55;">内置 OpenAI 兼容中转、Claude、Gemini、DeepSeek、Kimi、通义千问、智谱 GLM、SiliconFlow、豆包及免 Key 本地 Ollama。</div>
          <div style="display:flex;gap:8px;margin-top:8px;">
            <button id="btn-ai-open-cfg" class="primary-btn">配置 AI 接口</button>
            <button id="btn-ai-switch-ollama" class="secondary-btn">切至本地 Ollama</button>
          </div>
        </div>
      `;
      msgWrap.querySelector('#btn-ai-open-cfg').onclick = () => openSettingsModal();
      msgWrap.querySelector('#btn-ai-switch-ollama').onclick = async () => {
        state.aiConfig = await caseReaderAPI.setActiveAIProvider('ollama');
        renderAIPanel();
      };
      return;
    }

    if (!state.aiMessages.length) {
      msgWrap.innerHTML = `
        <div class="ins-section">
          <div class="ins-section-title">研读提问建议</div>
          <div class="ins-card" style="padding:6px 10px;">
            ${AI_SUGGESTIONS.map(
              (s) => `<button class="ai-suggest-btn" data-ai-sug="${escapeHtml(s)}"><span>${escapeHtml(s)}</span><span>↗</span></button>`
            ).join('')}
          </div>
        </div>
      `;
      msgWrap.querySelectorAll('[data-ai-sug]').forEach((btn) => {
        btn.onclick = () => sendAIQuestion(btn.dataset.aiSug);
      });
      return;
    }

    let html = '';
    for (const m of state.aiMessages) {
      if (m.role === 'user') {
        html += `<div class="chat-user">${escapeHtml(m.content)}</div>`;
      } else {
        const refs = extractParaRefNumbers(m.content);
        html += `
          <div class="chat-assistant" data-msg-id="${m.id}">
            <div class="chat-badge">
              <span>✦ ${escapeHtml(m.providerLabel || '案例研读助手')}</span>
              ${m.pending ? '<span style="color:var(--accent);">生成中…</span>' : ''}
            </div>
            ${
              m.reasoning
                ? `<details class="chat-reasoning"${m.pending && !m.content ? ' open' : ''}>
                     <summary>${m.pending && !m.content ? '正在深度推理…' : '查看推理思考过程'}</summary>
                     <div style="margin-top:5px;white-space:pre-wrap;">${escapeHtml(m.reasoning)}</div>
                   </details>`
                : ''
            }
            <div class="chat-content">${escapeHtml(m.content || (m.pending ? '正在生成…' : '…'))}</div>
            ${
              refs.length
                ? `<div class="para-pills-row">
                     <span style="font-size:10px;color:var(--text-tertiary);">依据定位</span>
                     ${refs
                       .map(
                         (n) => `<button class="para-jump-pill" data-jump-num="${n}">第${n}段</button>`
                       )
                       .join('')}
                   </div>`
                : ''
            }
          </div>
        `;
      }
    }
    msgWrap.innerHTML = html;
    msgWrap.querySelectorAll('[data-jump-num]').forEach((btn) => {
      btn.onclick = () => {
        if (state.viewMode === 'pdf') {
          state.viewMode = 'html';
          syncViewModeSurface();
        }
        callMainReaderCR('gotoParaNumber', Number(btn.dataset.jumpNum));
      };
    });
    msgWrap.scrollTop = msgWrap.scrollHeight;
  }

  async function sendAIQuestion(questionText, selection = '', paraIdx = null) {
    const q = String(questionText || '').trim();
    if (!q) return;
    switchInspectorTab('ai');

    const active = state.aiConfig?.activeProvider;
    if (!active || !active.isReady) {
      showToast('请先配置当前 AI 服务商 API Key 或切换至本地 Ollama');
      return;
    }

    const priorTurns = state.aiMessages
      .filter((m) => !m.pending && m.content)
      .slice(-6)
      .map((m) => ({ role: m.role, content: m.content }));

    const reqId = ++state.activeAIReqId;
    state.aiMessages.push({ id: `u_${reqId}`, role: 'user', content: q });
    state.aiMessages.push({
      id: `a_${reqId}`,
      reqId,
      role: 'assistant',
      content: '',
      reasoning: '',
      providerLabel: `${active.shortName} · ${active.model}`,
      pending: true,
    });
    state.aiStreaming = true;
    $('ai-input').value = '';
    renderAIPanel();

    await caseReaderAPI.askAIStream({
      reqId,
      docID: state.currentBundle?.doc?.id || null,
      question: q,
      priorTurns,
      focusedPara: paraIdx != null ? paraIdx : state.activeParaIdx,
      selection,
    });
  }

  // ---------- 批注撰写弹窗 ----------
  function openNoteModal(draft) {
    state.noteDraft = { ...draft };
    const paras = state.currentBundle?.paras || [];
    const p = paras.find((x) => x.idx === draft.paraIdx);
    const pNum = p ? p.number : '?';
    $('note-modal-title').textContent = `${draft.existingID ? '编辑批注' : '添加批注'} · 第 ${pNum} 段`;
    $('note-quote-preview').textContent = `「${draft.text || ''}」`;
    $('note-textarea').value = draft.note || '';
    renderNoteSwatches();
    $('note-modal').classList.remove('hidden');
    setTimeout(() => $('note-textarea').focus(), 30);
  }

  function renderNoteSwatches() {
    const colors = ['黄色', '绿色', '蓝色', '粉色'];
    const wrap = $('note-color-swatches');
    wrap.innerHTML = '';
    for (const c of colors) {
      const b = document.createElement('button');
      const active = (state.noteDraft?.color || '黄色') === c;
      b.style.cssText = `width:20px;height:20px;border-radius:50%;border:${
        active ? '2px solid var(--text-primary)' : '1px solid var(--border-strong)'
      };background:${colorDotHex(c)};cursor:pointer;`;
      b.title = c;
      b.onclick = () => {
        state.noteDraft.color = c;
        renderNoteSwatches();
      };
      wrap.appendChild(b);
    }
  }

  async function saveNoteModal() {
    const d = state.noteDraft;
    if (!d || !state.currentBundle?.doc) return;
    const note = $('note-textarea').value.trim();
    const color = d.color || '黄色';
    let res;
    if (d.existingID) {
      res = await caseReaderAPI.updateAnnotation({
        id: d.existingID,
        docID: state.currentBundle.doc.id,
        note,
        color,
      });
    } else {
      res = await caseReaderAPI.addAnnotation({
        docID: state.currentBundle.doc.id,
        paraIdx: d.paraIdx,
        loc: d.loc,
        len: d.len,
        text: d.text,
        note,
        color,
        kind: note ? '批注' : '高亮',
      });
    }
    $('note-modal').classList.add('hidden');
    state.noteDraft = null;
    syncUpdatedAnnotations(res.annotations);
    showToast('批注已保存');
  }

  // ---------- 偏好设置弹窗 ----------
  async function openSettingsModal() {
    state.aiConfig = await caseReaderAPI.getAIConfig();
    state.pkuConfig = await caseReaderAPI.getPKUConfig();
    state.settingsDraftByPreset = {};
    for (const p of state.aiConfig.presets) {
      state.settingsDraftByPreset[p.id] = {
        baseURL: p.baseURL,
        apiKey: p.apiKey || '',
        model: p.model,
        defaultBaseURL: p.defaultBaseURL,
        defaultModel: p.defaultModel,
        suggestedModels: p.suggestedModels || [],
        keyPlaceholder: p.keyPlaceholder,
      };
    }
    state.settingsSelectedPreset = state.aiConfig.activeProviderId;
    state.settingsFetchedModels = [];

    const sel = $('set-ai-preset');
    sel.innerHTML = state.aiConfig.presets
      .map((p) => `<option value="${escapeHtml(p.id)}">${escapeHtml(p.displayName)}</option>`)
      .join('');
    sel.value = state.settingsSelectedPreset;
    loadPresetDraftIntoInputs(state.settingsSelectedPreset);

    $('set-pku-token').value = state.pkuConfig.token || '';
    $('set-pku-agg').value = state.pkuConfig.aggURL || '';
    $('set-pku-case').value = state.pkuConfig.caseURL || '';
    $('set-pku-sem').value = state.pkuConfig.semanticCaseURL || '';
    $('set-pku-law').value = state.pkuConfig.lawURL || '';
    $('set-pku-status').textContent = state.pkuConfig.isConfigured
      ? '已配置北大法宝 MCP 凭证（加密存储在系统安全凭据库）'
      : '未配置凭证（可选：填入在 mcp.pkulaw.com 获取的 Token 启用法宝检索）';

    $('set-tray-enable').checked = Boolean(state.traySettings.showInTray);
    $('set-tray-close').checked = Boolean(state.traySettings.minimizeToTrayOnClose);
    $('set-tray-shortcut').value = state.traySettings.shortcutPreset || 'Alt+CommandOrControl+K';
    $('set-lib-count').textContent = `当前已入库案例：${(state.totalDocs || 0).toLocaleString()} 篇`;

    $('settings-modal').classList.remove('hidden');
  }

  function stashCurrentPresetDraft(presetId) {
    if (!presetId || !state.settingsDraftByPreset[presetId]) return;
    state.settingsDraftByPreset[presetId].baseURL = $('set-ai-baseurl').value.trim();
    state.settingsDraftByPreset[presetId].apiKey = $('set-ai-key').value.trim();
    state.settingsDraftByPreset[presetId].model = $('set-ai-model').value.trim();
  }

  function loadPresetDraftIntoInputs(presetId) {
    const d = state.settingsDraftByPreset[presetId];
    if (!d) return;
    $('set-ai-baseurl').value = d.baseURL;
    $('set-ai-baseurl').placeholder = d.defaultBaseURL;
    $('set-ai-key').value = d.apiKey;
    $('set-ai-key').placeholder = d.keyPlaceholder;
    $('set-ai-model').value = d.model;
    $('set-ai-model').placeholder = d.defaultModel;
    state.settingsFetchedModels = [];
    populateModelPickerDropdown(presetId);
  }

  function populateModelPickerDropdown(presetId) {
    const d = state.settingsDraftByPreset[presetId];
    const all = Array.from(new Set([...(d?.suggestedModels || []), ...state.settingsFetchedModels]));
    $('set-ai-model-pick').innerHTML =
      '<option value="">选模型…</option>' +
      all.map((m) => `<option value="${escapeHtml(m)}">${escapeHtml(m)}</option>`).join('');
  }

  async function saveSettingsFromModal() {
    stashCurrentPresetDraft(state.settingsSelectedPreset);
    for (const [presetId, draft] of Object.entries(state.settingsDraftByPreset)) {
      await caseReaderAPI.saveAIProviderConfig({
        presetId,
        baseURL: draft.baseURL,
        apiKey: draft.apiKey,
        model: draft.model,
      });
    }
    state.aiConfig = await caseReaderAPI.setActiveAIProvider(state.settingsSelectedPreset);
    state.pkuConfig = await caseReaderAPI.savePKUConfig({
      token: $('set-pku-token').value.trim(),
      aggURL: $('set-pku-agg').value.trim(),
      caseURL: $('set-pku-case').value.trim(),
      semanticCaseURL: $('set-pku-sem').value.trim(),
      lawURL: $('set-pku-law').value.trim(),
    });
    const trayRes = await caseReaderAPI.setTraySettings({
      showInTray: $('set-tray-enable').checked,
      minimizeToTrayOnClose: $('set-tray-close').checked,
      shortcutPreset: $('set-tray-shortcut').value,
    });
    state.traySettings = trayRes.traySettings;
    $('settings-modal').classList.add('hidden');
    renderAIPanel();
    showToast(`设置已保存（当前 AI：${state.aiConfig.activeProvider.shortName}）`);
  }

  // ---------- 北大法宝 MCP 双栏全文检索与精读弹窗 ----------
  function openPKUModal(initialQuery = '', preferredGid = '') {
    const clean = String(initialQuery || '').trim();
    $('pku-modal').classList.remove('hidden');
    if (clean) {
      $('pku-search-input').value = clean;
      runPKUSearch(clean, preferredGid);
    } else {
      renderPKUModalContent();
      setTimeout(() => $('pku-search-input').focus(), 40);
    }
  }

  async function runPKUSearch(query, preferredGid = '') {
    const clean = String(query || '').trim();
    if (!clean) return;
    state.pkuQuery = clean;
    state.pkuLoading = true;
    state.pkuResult = null;
    state.pkuSelectedItem = null;
    state.pkuFullTextSource = '';
    state.pkuFullTextNote = '';
    renderPKUModalContent();

    const resp = await caseReaderAPI.searchPKUUniversal({ query: clean });
    if (state.pkuQuery !== clean) return;
    state.pkuResult = resp;
    state.pkuLoading = false;
    const target =
      (preferredGid && resp.items?.find((x) => x.gid === preferredGid)) ||
      (resp.items && resp.items[0]) ||
      null;
    if (target) {
      await selectPKUCaseItem(target);
    } else {
      renderPKUModalContent();
    }
  }

  async function selectPKUCaseItem(item) {
    state.pkuSelectedItem = item;
    state.pkuFullTextLoading = true;
    state.pkuFullTextSource = '';
    state.pkuFullTextNote = '';
    renderPKUModalContent();

    const full = await caseReaderAPI.fetchPKUFullText({ item });
    if (state.pkuSelectedItem?.id !== item.id) return;
    state.pkuSelectedItem = full.item;
    state.pkuFullTextSource = full.sourceLabel || '';
    state.pkuFullTextNote = full.note || full.errorMessage || '';
    state.pkuFullTextLoading = false;
    renderPKUModalContent();
  }

  function renderPKUModalContent() {
    const wrap = $('pku-modal-content');
    if (state.pkuLoading) {
      wrap.innerHTML = `<div class="empty-state"><div>正在通过北大法宝 MCP 检索并装配文书全文…</div></div>`;
      return;
    }
    if (state.pkuResult?.errorMessage) {
      wrap.innerHTML = `
        <div class="empty-state">
          <div style="font-size:24px;color:var(--warning);">⚠</div>
          <div>${escapeHtml(state.pkuResult.errorMessage)}</div>
          <button id="btn-pku-goto-settings" class="secondary-btn" style="margin-top:8px;">打开法宝 MCP 设置</button>
        </div>
      `;
      wrap.querySelector('#btn-pku-goto-settings').onclick = () => {
        $('pku-modal').classList.add('hidden');
        openSettingsModal();
      };
      return;
    }

    const items = state.pkuResult?.items || [];
    if (!items.length) {
      wrap.innerHTML = `
        <div class="empty-state">
          <div style="font-size:26px;opacity:0.45;">⚖</div>
          <div style="font-weight:600;color:var(--text-primary);">${
            state.pkuQuery
              ? `北大法宝暂未检索到「${escapeHtml(state.pkuQuery)}」对应全文`
              : '输入案号或争议焦点关键词，直接拉取北大法宝文书全文'
          }</div>
          <div style="font-size:11.5px;max-width:460px;line-height:1.6;">支持三级全文联查（get_document_content 全文接口 → 案例 8 大结构段 → 语义类案全文），并可一键导入本机案例库进行高亮批注与 AI 研读。</div>
        </div>
      `;
      return;
    }

    const current = state.pkuSelectedItem || items[0];
    const metaLine = [
      current.caseNumber,
      current.court,
      current.date,
      current.docType,
      current.resultType,
      ...(current.grades || []),
    ]
      .filter(Boolean)
      .join(' · ');

    wrap.innerHTML = `
      <div class="pku-left">
        <div style="padding:8px 12px;font-size:11px;font-weight:600;color:var(--text-secondary);border-bottom:1px solid var(--border);">
          法宝命中 ${items.length} 篇
        </div>
        <div style="flex:1;overflow-y:auto;padding:8px;display:flex;flex-direction:column;gap:6px;">
          ${items
            .map((it, i) => {
              const sel = current && it.id === current.id;
              const sub = [it.caseNumber, it.court, it.date].filter(Boolean).join(' · ');
              return `
                <div class="case-card search-card${sel ? ' selected' : ''}" data-pku-idx="${i}">
                  <div class="card-top-row">
                    ${(it.grades || [])
                      .slice(0, 2)
                      .map((g) => `<span class="pill pill-guiding">${escapeHtml(g)}</span>`)
                      .join('')}
                    ${it.docType ? `<span class="card-cause">${escapeHtml(it.docType)}</span>` : ''}
                  </div>
                  <div class="card-title">${escapeHtml(it.title)}</div>
                  <div class="card-meta">${escapeHtml(sub)}</div>
                </div>
              `;
            })
            .join('')}
        </div>
      </div>
      <div class="pku-right">
        <div style="display:flex;align-items:center;gap:8px;padding:9px 16px;border-bottom:1px solid var(--border);background:var(--bg-toolbar);">
          <span style="font-size:11px;color:var(--text-secondary);flex:1;">
            ${
              state.pkuFullTextLoading
                ? '正在通过三级全文引擎补全结构段…'
                : escapeHtml(state.pkuFullTextSource || '北大法宝文书预览')
            }
          </span>
          <button id="btn-pku-import-cur" class="primary-btn" style="padding:5px 11px;font-size:11.5px;">导入本库精读（高亮·批注·AI）</button>
          <button id="btn-pku-copy-cur" class="secondary-btn" style="padding:4.5px 9px;font-size:11.5px;">复制全文</button>
          ${
            current.url
              ? `<button id="btn-pku-open-web" class="secondary-btn" style="padding:4.5px 9px;font-size:11.5px;">法宝网页 ↗</button>`
              : ''
          }
        </div>
        <div class="pku-reader-scroll">
          <h2 class="pku-doc-title">${escapeHtml(current.title)}</h2>
          ${metaLine ? `<div style="font-size:11.5px;color:var(--text-secondary);margin-bottom:8px;">${escapeHtml(metaLine)}</div>` : ''}
          ${
            current.parties
              ? `<div style="font-size:11.5px;color:var(--text-secondary);margin-bottom:4px;">当事人：${escapeHtml(current.parties)}</div>`
              : ''
          }
          ${
            current.judges?.length
              ? `<div style="font-size:11.5px;color:var(--text-secondary);margin-bottom:10px;">审理法官：${escapeHtml(current.judges.join('、'))}</div>`
              : ''
          }
          <hr style="border:none;border-top:1px solid var(--border);margin:12px 0;">
          ${
            current.gist && !current.gist.includes('库里没有')
              ? `<div style="padding:12px 14px;border-radius:8px;background:var(--accent-soft);margin-bottom:14px;">
                   <div style="font-size:12px;font-weight:700;color:var(--accent);margin-bottom:5px;">【裁判要旨】</div>
                   <div class="pku-sec-body" style="font-size:13.5px;">${escapeHtml(current.gist)}</div>
                 </div>`
              : ''
          }
          ${
            current.sections?.length
              ? current.sections
                  .map(
                    (sec) => `
                      <div class="pku-sec-title">${escapeHtml(sec.title)}</div>
                      <div class="pku-sec-body">${escapeHtml(sec.content)}</div>
                    `
                  )
                  .join('')
              : current.rawFullText
              ? `<div class="pku-sec-body">${escapeHtml(current.rawFullText)}</div>`
              : `<div style="color:var(--text-secondary);padding:20px 0;">${escapeHtml(
                  state.pkuFullTextNote || '该文书暂无公开全文段落，可点击右上角「法宝网页」核阅。'
                )}</div>`
          }
        </div>
      </div>
    `;

    wrap.querySelectorAll('[data-pku-idx]').forEach((el) => {
      el.onclick = () => selectPKUCaseItem(items[Number(el.dataset.pkuIdx)]);
    });
    wrap.querySelector('#btn-pku-import-cur').onclick = async () => {
      try {
        showToast('正在导入本机案例库…');
        const res = await caseReaderAPI.importPKUCase({ item: current });
        state.totalDocs = res.totalDocs;
        state.categoryCounts = res.categoryCounts;
        $('pku-modal').classList.add('hidden');
        await refreshCaseList();
        await openDocument(res.doc.id);
        showToast(`已导入本库精读：${res.doc.title}`);
      } catch (err) {
        showToast(`导入失败：${err.message}`);
      }
    };
    wrap.querySelector('#btn-pku-copy-cur').onclick = async () => {
      await caseReaderAPI.copyText(`${current.title}\n${current.caseNumber || ''}\n\n${current.assembledFullText || ''}`);
      showToast('已复制法宝全文');
    };
    const webBtn = wrap.querySelector('#btn-pku-open-web');
    if (webBtn) {
      webBtn.onclick = () => caseReaderAPI.openExternal(current.url);
    }
  }

  // ---------- 双栏对照阅读 ----------
  async function toggleCompareMode() {
    state.showCompare = !state.showCompare;
    $('compare-pane').classList.toggle('hidden', !state.showCompare);
    $('btn-compare').classList.toggle('active', state.showCompare);
    if (state.showCompare) {
      const cf = $('compare-frame');
      if (!cf.src) cf.src = state.readerHtmlUrl;
      if (!state.compareBundle) await autoPickCompareDoc();
      else pushBundleToFrame(state.compareBundle, 'compare');
    } else {
      state.compareBundle = null;
      $('compare-picker-popover').classList.add('hidden');
    }
  }

  async function autoPickCompareDoc() {
    const cur = state.currentBundle?.doc;
    const pool = state.browseItems.filter((d) => d.id !== cur?.id);
    const pick =
      pool.find((d) => cur?.displayCause && d.displayCause === cur.displayCause) ||
      pool.find((d) => cur?.court && d.court === cur.court) ||
      pool[0];
    if (pick) {
      await openCompareDoc(pick.id);
    }
  }

  async function openCompareDoc(docID) {
    const bundle = await caseReaderAPI.openDoc({ docID, markTouched: false });
    if (!bundle) return;
    state.compareBundle = bundle;
    $('compare-doc-title').textContent = `${bundle.doc.categoryBadge} · ${bundle.doc.title}`;
    pushBundleToFrame(bundle, 'compare');
  }

  function renderComparePickerList() {
    const q = $('compare-search-input').value.trim().toLowerCase();
    const curId = state.currentBundle?.doc?.id;
    const candidates = state.browseItems
      .filter((d) => d.id !== curId)
      .filter(
        (d) =>
          !q ||
          d.title.toLowerCase().includes(q) ||
          (d.displayCause || '').toLowerCase().includes(q) ||
          (d.caseNo || '').toLowerCase().includes(q) ||
          (d.refNo || '').toLowerCase().includes(q)
      )
      .slice(0, 100);

    const listEl = $('compare-picker-list');
    listEl.innerHTML = candidates
      .map(
        (d) => `
        <div class="case-card" data-cmp-id="${escapeHtml(d.id)}">
          <div class="card-top-row">
            <span class="pill ${pillClassForCategory(d.resolvedCategory)}">${escapeHtml(d.categoryBadge)}</span>
            <span class="card-cause">${escapeHtml(d.displayCause || '')}</span>
          </div>
          <div class="card-title">${escapeHtml(d.title)}</div>
        </div>
      `
      )
      .join('');
    listEl.querySelectorAll('[data-cmp-id]').forEach((el) => {
      el.onclick = async () => {
        $('compare-picker-popover').classList.add('hidden');
        await openCompareDoc(el.dataset.cmpId);
      };
    });
  }

  // ---------- 文内查找 ----------
  function openFindBar() {
    state.showFindBar = true;
    $('find-bar').classList.remove('hidden');
    $('btn-find').classList.add('active');
    if (!state.findText && isSearchActive()) {
      state.findText = state.caseQuery.trim();
      $('find-input').value = state.findText;
    }
    $('find-input').focus();
    $('find-input').select();
    if (state.findText) {
      callMainReaderCR('findInDoc', state.findText);
    }
  }

  function closeFindBar() {
    state.showFindBar = false;
    $('find-bar').classList.add('hidden');
    $('btn-find').classList.remove('active');
    state.findCount = 0;
    state.findCurrent = 0;
    $('find-count').textContent = '0/0';
    callMainReaderCR('clearFind');
  }

  // ---------- 排版 Popover 同步 ----------
  function syncTypographyPopoverControls() {
    const s = state.readerSettings;
    document.querySelectorAll('#theme-btns .theme-btn').forEach((b) => {
      b.classList.toggle('active', b.dataset.theme === s.theme);
    });
    document.querySelectorAll('#font-btns .font-btn').forEach((b) => {
      b.classList.toggle('active', b.dataset.font === s.font);
    });
    $('slider-size').value = s.size;
    $('val-size').textContent = s.size;
    $('slider-leading').value = s.leading;
    $('val-leading').textContent = Number(s.leading).toFixed(2);
    $('slider-width').value = s.width;
    $('val-width').textContent = s.width;
    $('chk-numbers').checked = s.numbers !== false;
    document.querySelectorAll('#indent-btns button').forEach((b) => {
      b.classList.toggle('active', Number(b.dataset.indent) === Number(s.indent));
    });
  }

  async function updateReaderSettings(partial) {
    const res = await caseReaderAPI.setReaderSettings(partial);
    state.readerSettings = res.readerSettings;
    state.systemIsDark = res.systemIsDark;
    applyThemeAndSettingsEverywhere();
  }

  // ---------- 下拉与右键菜单 ----------
  function openDropdownMenu(x, y, items) {
    const menu = $('context-menu');
    menu.innerHTML = '';
    for (const item of items) {
      if (item.separator) {
        const sep = document.createElement('div');
        sep.className = 'dropdown-sep';
        menu.appendChild(sep);
        continue;
      }
      const btn = document.createElement('button');
      btn.className = `dropdown-item${item.danger ? ' danger' : ''}`;
      btn.innerHTML = `<span>${escapeHtml(item.label)}</span>${
        item.kbd ? `<span class="kbd-hint">${escapeHtml(item.kbd)}</span>` : ''
      }`;
      btn.onclick = () => {
        menu.classList.add('hidden');
        item.onClick();
      };
      menu.appendChild(btn);
    }
    menu.classList.remove('hidden');
    const mw = menu.offsetWidth || 220;
    const mh = menu.offsetHeight || 200;
    menu.style.left = `${Math.max(8, Math.min(x, window.innerWidth - mw - 8))}px`;
    menu.style.top = `${Math.max(8, Math.min(y, window.innerHeight - mh - 8))}px`;
  }

  function showDocContextMenu(e, doc) {
    e.preventDefault();
    const items = [];
    if (doc.refNo) {
      items.push({
        label: `复制入库编号（${doc.refNo}）`,
        onClick: async () => {
          await caseReaderAPI.copyText(doc.refNo);
          showToast('已复制入库编号');
        },
      });
    }
    if (doc.caseNo) {
      items.push({
        label: `复制案号（${doc.caseNo}）`,
        onClick: async () => {
          await caseReaderAPI.copyText(doc.caseNo);
          showToast('已复制案号');
        },
      });
    }
    items.push({
      label: '复制【裁判要旨】标准引注',
      onClick: async () => {
        await caseReaderAPI.copyHoldingCitation(doc.id);
        showToast('已复制裁判要旨引注');
      },
    });
    if (doc.displayCause) {
      items.push({
        label: `筛选同案由/罪名：${doc.displayCause}`,
        onClick: () => {
          state.subCategoryFilter = doc.displayCause;
          refreshCaseList();
        },
      });
    }
    if (doc.filePath && !doc.filePath.startsWith('builtin://')) {
      items.push({
        label: '在文件夹中显示源文件',
        onClick: () => caseReaderAPI.showItemInFolder(doc.filePath),
      });
    }
    items.push({ separator: true });
    items.push({
      label: '从资料库移除',
      danger: true,
      onClick: async () => {
        const res = await caseReaderAPI.removeDoc(doc.id);
        state.totalDocs = res.totalDocs;
        state.categoryCounts = res.categoryCounts;
        if (state.currentBundle?.doc?.id === doc.id) {
          state.currentBundle = null;
          updateToolbarForCurrentDoc();
        }
        await refreshCaseList();
        showToast('已从资料库移除');
      },
    });
    openDropdownMenu(e.clientX, e.clientY, items);
  }

  // ---------- 导入与导出动作 ----------
  async function handleImportFiles() {
    const res = await caseReaderAPI.pickAndImportFiles();
    if (res.canceled) return;
    state.totalDocs = res.totalDocs || state.totalDocs;
    if (res.categoryCounts) state.categoryCounts = res.categoryCounts;
    await refreshCaseList();
    if (res.lastDocID) await openDocument(res.lastDocID);
    if (res.errors?.length) showToast(`部分文件导入失败：${res.errors[0]}`);
    else showToast(`成功导入 ${res.imported} 篇法律文书`);
  }

  async function handleImportFolder() {
    const res = await caseReaderAPI.pickAndImportFolder();
    if (res.canceled) return;
    state.totalDocs = res.totalDocs || state.totalDocs;
    if (res.categoryCounts) state.categoryCounts = res.categoryCounts;
    await refreshCaseList();
    if (res.mode === 'caseLibrary') {
      showToast(`案例库同步完成：新增/更新 ${res.imported} 篇（自动去重 ${res.deduplicated} 篇）`);
    } else {
      showToast(`已导入文件夹内 ${res.imported} 篇文书`);
    }
  }

  async function handleExportMarkdown() {
    if (!state.currentBundle?.doc) return;
    try {
      const res = await caseReaderAPI.exportMarkdown({
        docID: state.currentBundle.doc.id,
        saveDialog: true,
      });
      if (res.saved) {
        showToast(`已导出 Markdown：${res.fileName || ''}`);
      }
    } catch (err) {
      showToast(`导出失败：${err.message}`);
    }
  }

  function handlePrintDoc() {
    const frame = $('reader-frame');
    if (frame && frame.contentWindow) {
      frame.contentWindow.focus();
      frame.contentWindow.print();
    }
  }

  function triggerLibrarySearch(query, scope = 'all') {
    state.showSidebar = true;
    $('sidebar').classList.remove('hidden');
    $('btn-toggle-sidebar').classList.add('active');
    state.categoryFilter = '全部';
    state.subCategoryFilter = '';
    state.searchScope = scope || 'all';
    $('scope-select').value = state.searchScope;
    state.caseQuery = query;
    $('case-search-input').value = query;
    refreshCaseList();
  }

  // ---------- 接收 reader.js (WebKit Bridge) 事件 ----------
  function setupBridgeListeners() {
    caseReaderAPI.onReaderBridge(async ({ frameName, payload }) => {
      if (!payload || !payload.type) return;
      const type = payload.type;

      // 对照窗格消息处理
      if (frameName === 'compare') {
        if (type === 'ready') {
          state.compareFrameReady = true;
          if (state.compareBundle) pushBundleToFrame(state.compareBundle, 'compare');
        } else if (type === 'scroll' && state.compareLinked && Date.now() > state.suppressScrollSyncUntil) {
          state.suppressScrollSyncUntil = Date.now() + 180;
          if (typeof payload.progress === 'number') {
            const mf = $('reader-frame').contentDocument?.documentElement;
            if (mf) {
              mf.scrollTop = payload.progress * Math.max(1, mf.scrollHeight - mf.clientHeight);
            }
          }
        }
        return;
      }

      // 主阅读器消息处理
      switch (type) {
        case 'ready': {
          state.mainFrameReady = true;
          if (state.currentBundle) {
            const opts = state.pendingOpenOpts || {};
            state.pendingOpenOpts = null;
            pushBundleToFrame(state.currentBundle, 'main', opts);
          }
          break;
        }
        case 'copy': {
          if (payload.text) {
            await caseReaderAPI.copyText(payload.text);
            showToast('已复制');
          }
          break;
        }
        case 'copyWithCite': {
          if (state.currentBundle?.doc) {
            await caseReaderAPI.copyWithCitation({
              docID: state.currentBundle.doc.id,
              quote: payload.text || '',
              paraIdx: payload.paraIdx || 0,
            });
            showToast('已复制（带标准引注）');
          }
          break;
        }
        case 'annotate': {
          if (!state.currentBundle?.doc) break;
          const res = await caseReaderAPI.addAnnotation({
            docID: state.currentBundle.doc.id,
            paraIdx: payload.paraIdx,
            loc: payload.loc,
            len: payload.len,
            text: payload.text,
            note: '',
            color: payload.color || '黄色',
            kind: '高亮',
          });
          syncUpdatedAnnotations(res.annotations);
          showToast('已添加高亮');
          break;
        }
        case 'requestNote': {
          if (!state.currentBundle?.doc) break;
          openNoteModal({
            paraIdx: payload.paraIdx,
            loc: payload.loc,
            len: payload.len,
            text: payload.text,
            note: '',
            color: payload.color || '黄色',
            existingID: null,
          });
          break;
        }
        case 'openNote': {
          state.selectedAnnotationId = payload.id;
          switchInspectorTab('notes');
          break;
        }
        case 'editNote': {
          const ann = state.currentBundle?.annotations?.find((a) => a.id === payload.id);
          if (ann) {
            openNoteModal({
              paraIdx: ann.paraIdx,
              loc: ann.loc,
              len: ann.len,
              text: ann.text,
              note: ann.note,
              color: ann.color,
              existingID: ann.id,
            });
          }
          break;
        }
        case 'deleteNote': {
          if (payload.id) await deleteAnnotationById(payload.id);
          break;
        }
        case 'askAI': {
          const sel = payload.text || '';
          if (!sel) {
            switchInspectorTab('ai');
          } else {
            await sendAIQuestion(
              `请解释这段内容的法律含义，并结合本案裁判要旨说明其在论证中的作用：「${sel}」`,
              sel,
              payload.paraIdx
            );
          }
          break;
        }
        case 'focusAI': {
          switchInspectorTab('ai');
          $('ai-input').focus();
          break;
        }
        case 'searchLibrary': {
          if (payload.query) {
            triggerLibrarySearch(payload.query, payload.scope || 'all');
          }
          break;
        }
        case 'findStatus': {
          state.findCount = payload.count || 0;
          state.findCurrent = payload.current || 0;
          $('find-count').textContent = `${state.findCurrent}/${state.findCount}`;
          break;
        }
        case 'webSearch': {
          await caseReaderAPI.webSearch(payload);
          break;
        }
        case 'openURL': {
          if (payload.url) await caseReaderAPI.openExternal(payload.url);
          break;
        }
        case 'savePosition': {
          if (state.currentBundle?.doc && typeof payload.paraIdx === 'number') {
            caseReaderAPI.savePosition(state.currentBundle.doc.id, payload.paraIdx);
          }
          break;
        }
        case 'active':
        case 'scroll': {
          if (typeof payload.paraIdx === 'number') {
            state.activeParaIdx = payload.paraIdx;
            updateActiveTocHighlight();
          }
          if (typeof payload.paraNumber === 'number') {
            state.activeParaNumber = payload.paraNumber;
          }
          if (
            type === 'scroll' &&
            state.showCompare &&
            state.compareLinked &&
            typeof payload.progress === 'number' &&
            Date.now() > state.suppressScrollSyncUntil
          ) {
            state.suppressScrollSyncUntil = Date.now() + 180;
            const cf = $('compare-frame').contentDocument?.documentElement;
            if (cf) {
              cf.scrollTop = payload.progress * Math.max(1, cf.scrollHeight - cf.clientHeight);
            }
          }
          break;
        }
        case 'pkulawCaseLookup': {
          const resp = await caseReaderAPI.lookupPKUCase({ caseNo: payload.caseNo || '' });
          callMainReaderCR('onPKULawCaseResult', {
            reqId: payload.reqId,
            caseNo: payload.caseNo,
            totalCount: resp.totalCount,
            items: resp.items || [],
            error: resp.errorMessage || '',
          });
          break;
        }
        case 'pkulawLawLookup': {
          const resp = await caseReaderAPI.lookupPKULawArticle({
            law: payload.law || '',
            article: payload.article || '',
          });
          callMainReaderCR('onPKULawArticleResult', {
            ...resp,
            reqId: payload.reqId,
          });
          break;
        }
        case 'pkulawOpenFullText': {
          openPKUModal(payload.caseNo || '', payload.gid || '');
          break;
        }
        case 'pkulawImportCase': {
          try {
            showToast(`正在从北大法宝获取 ${payload.caseNo || ''} 全文…`);
            const res = await caseReaderAPI.importPKUCase({
              caseNo: payload.caseNo || '',
              gid: payload.gid || '',
            });
            state.totalDocs = res.totalDocs;
            state.categoryCounts = res.categoryCounts;
            await refreshCaseList();
            await openDocument(res.doc.id);
            showToast(`已导入本库精读：${res.doc.title}`);
          } catch (err) {
            showToast(`导入失败：${err.message}`);
          }
          break;
        }
        default:
          break;
      }
    });

    // AI 流式 token 增量回调
    caseReaderAPI.onAIStreamChunk((chunk) => {
      const msg = state.aiMessages.find((m) => m.reqId === chunk.reqId);
      if (!msg) return;
      if (chunk.error) {
        msg.pending = false;
        if (!msg.content) msg.content = `（请求失败：${chunk.error}）`;
        state.aiStreaming = false;
        renderAIPanel();
        return;
      }
      if (typeof chunk.content === 'string') msg.content = chunk.content;
      if (typeof chunk.reasoning === 'string') msg.reasoning = chunk.reasoning;
      if (chunk.providerLabel) msg.providerLabel = chunk.providerLabel;
      msg.pending = Boolean(chunk.pending);
      if (!chunk.pending) state.aiStreaming = false;
      if (state.inspectorTab === 'ai') renderAIPanel();
    });

    // 原生菜单与全局速查打开命令
    caseReaderAPI.onMenuCommand(async (cmd) => {
      if (!cmd || !cmd.action) return;
      switch (cmd.action) {
        case 'openDoc':
          await openDocument(cmd.docID, {
            targetParaIdx: cmd.targetParaIdx,
            highlightQuery: cmd.highlightQuery || '',
          });
          break;
        case 'importFiles':
          await handleImportFiles();
          break;
        case 'importFolder':
          await handleImportFolder();
          break;
        case 'importPaths':
          if (cmd.paths?.length) {
            const res = await caseReaderAPI.importPaths(cmd.paths);
            state.totalDocs = res.totalDocs || state.totalDocs;
            if (res.categoryCounts) state.categoryCounts = res.categoryCounts;
            await refreshCaseList();
            if (res.lastDocID) await openDocument(res.lastDocID);
          }
          break;
        case 'exportMarkdown':
          await handleExportMarkdown();
          break;
        case 'printDoc':
          handlePrintDoc();
          break;
        case 'openSettings':
          await openSettingsModal();
          break;
        case 'openPKU':
          openPKUModal(state.caseQuery);
          break;
        case 'focusLibrarySearch':
          state.showSidebar = true;
          $('sidebar').classList.remove('hidden');
          $('case-search-input').focus();
          $('case-search-input').select();
          break;
        case 'openFindBar':
          openFindBar();
          break;
        case 'findNext':
          callMainReaderCR('findStep', 1);
          break;
        case 'findPrev':
          callMainReaderCR('findStep', -1);
          break;
        case 'toggleSidebar':
          $('btn-toggle-sidebar').click();
          break;
        case 'toggleInspector':
          $('btn-toggle-inspector').click();
          break;
        case 'toggleCompare':
          await toggleCompareMode();
          break;
        case 'fontSizeDelta':
          await updateReaderSettings({
            size: Math.max(13, Math.min(28, Number(state.readerSettings.size) + Number(cmd.delta || 0))),
          });
          break;
        default:
          break;
      }
    });

    caseReaderAPI.onSystemThemeChanged(({ systemIsDark }) => {
      state.systemIsDark = Boolean(systemIsDark);
      if (state.readerSettings.theme === 'system') {
        applyThemeAndSettingsEverywhere();
      }
    });

    caseReaderAPI.onImportProgress(({ status }) => {
      const bar = $('import-progress-bar');
      if (status) {
        $('import-progress-text').textContent = status;
        bar.classList.remove('hidden');
      } else {
        bar.classList.add('hidden');
      }
    });
  }

  // ---------- 全局键盘与拖拽事件 ----------
  function handleGlobalKeydown(e) {
    const mod = state.platform === 'darwin' ? e.metaKey : e.ctrlKey;
    if (e.key === 'Escape') {
      $('typography-popover').classList.add('hidden');
      $('compare-picker-popover').classList.add('hidden');
      $('context-menu').classList.add('hidden');
      if (!$('note-modal').classList.contains('hidden')) $('note-modal').classList.add('hidden');
      else if (!$('settings-modal').classList.contains('hidden')) $('settings-modal').classList.add('hidden');
      else if (!$('pku-modal').classList.contains('hidden')) $('pku-modal').classList.add('hidden');
      else if (state.showFindBar) closeFindBar();
      return;
    }

    if (mod && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'f') {
      e.preventDefault();
      openFindBar();
    } else if (mod && e.shiftKey && e.key.toLowerCase() === 'f') {
      e.preventDefault();
      state.showSidebar = true;
      $('sidebar').classList.remove('hidden');
      $('case-search-input').focus();
    } else if (mod && e.shiftKey && e.key.toLowerCase() === 'p') {
      e.preventDefault();
      openPKUModal(state.caseQuery);
    } else if (mod && e.shiftKey && e.key.toLowerCase() === 'e') {
      e.preventDefault();
      handleExportMarkdown();
    } else if (mod && !e.shiftKey && e.key.toLowerCase() === 'p') {
      e.preventDefault();
      handlePrintDoc();
    } else if (mod && e.key === ',') {
      e.preventDefault();
      openSettingsModal();
    }
  }

  function bindUIEvents() {
    window.addEventListener('keydown', handleGlobalKeydown);

    document.addEventListener('click', (e) => {
      if (!e.target.closest('#typography-popover') && !e.target.closest('#btn-typography')) {
        $('typography-popover').classList.add('hidden');
      }
      if (!e.target.closest('#compare-picker-popover') && !e.target.closest('#btn-pick-compare')) {
        $('compare-picker-popover').classList.add('hidden');
      }
      if (!e.target.closest('#context-menu') && !e.target.closest('#btn-import-menu') && !e.target.closest('#btn-more-menu')) {
        $('context-menu').classList.add('hidden');
      }
    });

    // 侧边栏搜索防抖
    let searchTimer = null;
    $('case-search-input').addEventListener('input', (e) => {
      state.caseQuery = e.target.value;
      if (searchTimer) clearTimeout(searchTimer);
      searchTimer = setTimeout(() => refreshCaseList(), 120);
    });
    $('case-search-input').addEventListener('keydown', (e) => {
      if (e.key === 'Enter') {
        if (searchTimer) clearTimeout(searchTimer);
        refreshCaseList();
      }
    });
    $('btn-clear-search').onclick = () => {
      state.caseQuery = '';
      $('case-search-input').value = '';
      refreshCaseList();
    };

    $('scope-select').onchange = (e) => {
      state.searchScope = e.target.value;
      refreshCaseList();
    };
    $('subcat-select').onchange = (e) => {
      state.subCategoryFilter = e.target.value;
      refreshCaseList();
    };
    $('sort-select').onchange = (e) => {
      state.sortOrder = e.target.value;
      refreshCaseList();
    };

    $('case-list').addEventListener('scroll', (e) => {
      const el = e.target;
      if (el.scrollTop + el.clientHeight >= el.scrollHeight - 160) {
        loadMoreBrowseItemsIfNeeded();
      }
    });

    // 导入菜单与更多菜单
    $('btn-import-menu').onclick = (e) => {
      const r = e.currentTarget.getBoundingClientRect();
      openDropdownMenu(r.left, r.bottom + 4, [
        { label: '导入案例库目录（含 law2.db / 分类目录）…', onClick: handleImportFolder },
        { label: '导入单篇裁判文书（PDF/DOCX/TXT/MD）…', onClick: handleImportFiles },
        { separator: true },
        { label: '从北大法宝 MCP 检索全文并导入…', onClick: () => openPKUModal(state.caseQuery) },
      ]);
    };

    const modLabel = state.platform === 'darwin' ? '⌘' : 'Ctrl+';
    $('btn-more-menu').onclick = (e) => {
      const r = e.currentTarget.getBoundingClientRect();
      openDropdownMenu(r.right - 230, r.bottom + 4, [
        {
          label: '跨应用全局案例速查浮窗',
          kbd: state.platform === 'darwin' ? '⌥⌘K' : 'Alt+Ctrl+K',
          onClick: () => caseReaderAPI.openQuickSearchWindow(state.caseQuery),
        },
        {
          label: '在北大法宝检索案例全文…',
          kbd: `${modLabel}Shift+P`,
          onClick: () => openPKUModal(state.caseQuery),
        },
        {
          label: '在当前案例内查找',
          kbd: `${modLabel}F`,
          onClick: openFindBar,
        },
        { separator: true },
        { label: '导入案例库目录…', onClick: handleImportFolder },
        { label: '导入单篇法律文书…', kbd: `${modLabel}O`, onClick: handleImportFiles },
        { separator: true },
        { label: '导出为 Markdown（含批注）…', kbd: `${modLabel}Shift+E`, onClick: handleExportMarkdown },
        { label: '打印当前文书…', kbd: `${modLabel}P`, onClick: handlePrintDoc },
        { separator: true },
        { label: '偏好设置（AI / 法宝 MCP / 托盘）…', kbd: `${modLabel},`, onClick: openSettingsModal },
      ]);
    };

    // 顶栏按钮
    $('btn-toggle-sidebar').onclick = () => {
      state.showSidebar = !state.showSidebar;
      $('sidebar').classList.toggle('hidden', !state.showSidebar);
      $('btn-toggle-sidebar').classList.toggle('active', state.showSidebar);
    };
    $('btn-toggle-inspector').onclick = () => {
      state.showInspector = !state.showInspector;
      $('inspector').classList.toggle('hidden', !state.showInspector);
      $('btn-toggle-inspector').classList.toggle('active', state.showInspector);
    };
    $('btn-find').onclick = () => {
      if (state.showFindBar) closeFindBar();
      else openFindBar();
    };
    $('btn-typography').onclick = () => {
      syncTypographyPopoverControls();
      $('typography-popover').classList.toggle('hidden');
    };
    $('btn-compare').onclick = toggleCompareMode;

    document.querySelectorAll('#source-toggle button').forEach((btn) => {
      btn.onclick = () => {
        if (btn.dataset.mode === 'pdf' && !state.currentBundle?.hasPdf) {
          showToast('本篇未附官方样张 PDF');
          return;
        }
        state.viewMode = btn.dataset.mode;
        syncViewModeSurface();
      };
    });

    // 查找条
    $('find-input').addEventListener('input', (e) => {
      state.findText = e.target.value;
      if (!state.findText.trim()) {
        state.findCount = 0;
        state.findCurrent = 0;
        $('find-count').textContent = '0/0';
        callMainReaderCR('clearFind');
      } else {
        callMainReaderCR('findInDoc', state.findText.trim());
      }
    });
    $('find-input').addEventListener('keydown', (e) => {
      if (e.key === 'Enter') {
        e.preventDefault();
        callMainReaderCR('findStep', e.shiftKey ? -1 : 1);
      } else if (e.key === 'Escape') {
        closeFindBar();
      }
    });
    $('btn-find-prev').onclick = () => callMainReaderCR('findStep', -1);
    $('btn-find-next').onclick = () => callMainReaderCR('findStep', 1);
    $('btn-find-close').onclick = closeFindBar;

    // 对照栏控件
    $('btn-pick-compare').onclick = () => {
      renderComparePickerList();
      $('compare-picker-popover').classList.toggle('hidden');
      if (!$('compare-picker-popover').classList.contains('hidden')) {
        $('compare-search-input').focus();
      }
    };
    $('compare-search-input').addEventListener('input', renderComparePickerList);
    $('btn-link-scroll').onclick = () => {
      state.compareLinked = !state.compareLinked;
      $('btn-link-scroll').classList.toggle('active', state.compareLinked);
      showToast(state.compareLinked ? '已开启双栏联动滚动' : '已关闭联动滚动');
    };
    $('btn-close-compare').onclick = toggleCompareMode;

    // 排版设置控件
    document.querySelectorAll('#theme-btns .theme-btn').forEach((b) => {
      b.onclick = () => updateReaderSettings({ theme: b.dataset.theme });
    });
    document.querySelectorAll('#font-btns .font-btn').forEach((b) => {
      b.onclick = () => updateReaderSettings({ font: b.dataset.font });
    });
    $('slider-size').oninput = (e) => updateReaderSettings({ size: Number(e.target.value) });
    $('slider-leading').oninput = (e) => updateReaderSettings({ leading: Number(e.target.value) });
    $('slider-width').oninput = (e) => updateReaderSettings({ width: Number(e.target.value) });
    $('chk-numbers').onchange = (e) => updateReaderSettings({ numbers: e.target.checked });
    document.querySelectorAll('#indent-btns button').forEach((b) => {
      b.onclick = () => updateReaderSettings({ indent: Number(b.dataset.indent) });
    });
    $('btn-reset-typography').onclick = () =>
      updateReaderSettings({
        font: 'songti',
        size: 17,
        leading: 1.92,
        width: 38,
        theme: 'system',
        numbers: true,
        indent: 2,
      });

    // 右栏 Tab 切换
    document.querySelectorAll('#inspector-tab-btns button').forEach((b) => {
      b.onclick = () => switchInspectorTab(b.dataset.tab);
    });
    $('btn-export-notes').onclick = handleExportMarkdown;

    // AI 面板事件
    $('ai-quick-provider').onchange = async (e) => {
      state.aiConfig = await caseReaderAPI.setActiveAIProvider(e.target.value);
      renderAIPanel();
    };
    $('btn-ai-clear').onclick = async () => {
      await caseReaderAPI.stopAIStream();
      state.aiStreaming = false;
      state.aiMessages = [];
      renderAIPanel();
    };
    $('btn-ai-settings').onclick = openSettingsModal;
    $('btn-ai-send').onclick = () => sendAIQuestion($('ai-input').value);
    $('btn-ai-stop').onclick = async () => {
      await caseReaderAPI.stopAIStream();
      state.aiStreaming = false;
      renderAIPanel();
    };
    $('ai-input').addEventListener('keydown', (e) => {
      if (e.key === 'Enter' && !e.shiftKey) {
        e.preventDefault();
        if (!state.aiStreaming) sendAIQuestion($('ai-input').value);
      }
    });

    // 批注弹窗事件
    $('btn-close-note-modal').onclick = () => $('note-modal').classList.add('hidden');
    $('btn-cancel-note').onclick = () => $('note-modal').classList.add('hidden');
    $('btn-save-note').onclick = saveNoteModal;

    // 设置弹窗事件
    $('btn-close-settings').onclick = () => $('settings-modal').classList.add('hidden');
    $('btn-cancel-settings').onclick = () => $('settings-modal').classList.add('hidden');
    $('btn-save-settings').onclick = saveSettingsFromModal;

    $('set-ai-preset').onchange = (e) => {
      stashCurrentPresetDraft(state.settingsSelectedPreset);
      state.settingsSelectedPreset = e.target.value;
      loadPresetDraftIntoInputs(state.settingsSelectedPreset);
    };
    $('btn-ai-default-url').onclick = () => {
      const d = state.settingsDraftByPreset[state.settingsSelectedPreset];
      if (d) $('set-ai-baseurl').value = d.defaultBaseURL;
    };
    $('set-ai-model-pick').onchange = (e) => {
      if (e.target.value) $('set-ai-model').value = e.target.value;
    };
    $('btn-ai-fetch-models').onclick = async () => {
      const statusEl = $('set-ai-status');
      statusEl.style.color = 'var(--text-secondary)';
      statusEl.textContent = '正在拉取模型列表…';
      try {
        const res = await caseReaderAPI.fetchAIModels({
          presetId: state.settingsSelectedPreset,
          overrideBaseURL: $('set-ai-baseurl').value.trim(),
          overrideKey: $('set-ai-key').value.trim(),
        });
        state.settingsFetchedModels = res.models || [];
        populateModelPickerDropdown(state.settingsSelectedPreset);
        if (state.settingsFetchedModels.length && !$('set-ai-model').value.trim()) {
          $('set-ai-model').value = state.settingsFetchedModels[0];
        }
        statusEl.style.color = 'var(--success)';
        statusEl.textContent = `已拉取 ${state.settingsFetchedModels.length} 个模型，可在右侧下拉框选择`;
      } catch (err) {
        statusEl.style.color = 'var(--danger)';
        statusEl.textContent = `拉取模型失败：${err.message}`;
      }
    };
    $('btn-ai-test').onclick = async () => {
      const statusEl = $('set-ai-status');
      statusEl.style.color = 'var(--text-secondary)';
      statusEl.textContent = '正在测试连接…';
      const res = await caseReaderAPI.testAIConnection({
        presetId: state.settingsSelectedPreset,
        overrideBaseURL: $('set-ai-baseurl').value.trim(),
        overrideKey: $('set-ai-key').value.trim(),
        overrideModel: $('set-ai-model').value.trim(),
      });
      statusEl.style.color = res.ok ? 'var(--success)' : 'var(--danger)';
      statusEl.textContent = res.message;
    };
    $('btn-pku-check').onclick = async () => {
      const statusEl = $('set-pku-status');
      statusEl.textContent = '正在检测北大法宝 MCP 网关状态…';
      await caseReaderAPI.savePKUConfig({
        token: $('set-pku-token').value.trim(),
        aggURL: $('set-pku-agg').value.trim(),
        caseURL: $('set-pku-case').value.trim(),
        semanticCaseURL: $('set-pku-sem').value.trim(),
        lawURL: $('set-pku-law').value.trim(),
      });
      const res = await caseReaderAPI.checkPKUStatus();
      statusEl.style.color = res.status.includes('失败') ? 'var(--danger)' : 'var(--accent)';
      statusEl.textContent = res.status;
    };
    $('btn-set-sync-folder').onclick = async () => {
      $('settings-modal').classList.add('hidden');
      await handleImportFolder();
    };
    $('btn-set-open-datadir').onclick = () => caseReaderAPI.openDataFolder();

    // 北大法宝弹窗事件
    $('btn-close-pku').onclick = () => $('pku-modal').classList.add('hidden');
    $('btn-pku-search').onclick = () => runPKUSearch($('pku-search-input').value);
    $('pku-search-input').addEventListener('keydown', (e) => {
      if (e.key === 'Enter') runPKUSearch($('pku-search-input').value);
    });

    // 文件/目录拖拽导入
    let dragDepth = 0;
    window.addEventListener('dragenter', (e) => {
      if (e.dataTransfer?.types?.includes('Files')) {
        dragDepth += 1;
        $('drop-overlay').classList.remove('hidden');
      }
    });
    window.addEventListener('dragover', (e) => {
      e.preventDefault();
    });
    window.addEventListener('dragleave', () => {
      dragDepth = Math.max(0, dragDepth - 1);
      if (dragDepth === 0) $('drop-overlay').classList.add('hidden');
    });
    window.addEventListener('drop', async (e) => {
      e.preventDefault();
      dragDepth = 0;
      $('drop-overlay').classList.add('hidden');
      const files = Array.from(e.dataTransfer?.files || []);
      const paths = files.map((f) => caseReaderAPI.getPathForFile(f)).filter(Boolean);
      if (!paths.length) return;
      const res = await caseReaderAPI.importPaths(paths);
      state.totalDocs = res.totalDocs || state.totalDocs;
      if (res.categoryCounts) state.categoryCounts = res.categoryCounts;
      await refreshCaseList();
      if (res.lastDocID) await openDocument(res.lastDocID);
      showToast(`已导入 ${res.imported} 项文书`);
    });
  }

  // ---------- 启动入口 ----------
  async function init() {
    setupBridgeListeners();
    bindUIEvents();

    const boot = await caseReaderAPI.bootstrap();
    state.totalDocs = boot.totalDocs || 0;
    state.categoryCounts = boot.categoryCounts || {};
    state.subCategories = boot.subCategories || [];
    state.browseItems = boot.browsed?.items || [];
    state.browseTotal = boot.browsed?.total || 0;
    state.readerSettings = boot.readerSettings || state.readerSettings;
    state.traySettings = boot.traySettings || state.traySettings;
    state.aiConfig = boot.aiConfig;
    state.pkuConfig = boot.pkuConfig;
    state.systemIsDark = Boolean(boot.systemIsDark);
    if (boot.readerHtmlUrl) state.readerHtmlUrl = boot.readerHtmlUrl;

    applyThemeAndSettingsEverywhere();
    renderCategoryChips();
    renderSubCategoryOptions();
    renderCaseList();

    // 挂载未修改的 ../Web/reader.html
    $('reader-frame').src = state.readerHtmlUrl;

    if (boot.initialDocPayload) {
      applyOpenedBundle(boot.initialDocPayload);
    } else {
      updateToolbarForCurrentDoc();
      renderInspector();
      state.readyForTest = true;
    }
  }

  init().catch((err) => {
    console.error('[CaseReaderRenderer] init failed:', err);
  });
})();
