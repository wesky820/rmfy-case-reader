/* global caseReaderAPI */
'use strict';

(function () {
  const CATS = ['全部', '刑事', '民事', '行政', '执行', '国家赔偿', '指导性'];

  const qsState = {
    query: '',
    category: '全部',
    docs: [],
    resultsByDocId: new Map(),
    selectedDocId: null,
    copiedFeedback: false,
    readerSettings: { theme: 'system' },
    systemIsDark: false,
  };

  const $ = (id) => document.getElementById(id);

  function escapeHtml(s) {
    return String(s == null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function pillClass(cat) {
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

  function applyTheme() {
    const t = qsState.readerSettings.theme === 'system'
      ? (qsState.systemIsDark ? 'dark' : 'light')
      : (qsState.readerSettings.theme || 'light');
    document.documentElement.dataset.theme = t;
  }

  function renderCats() {
    const wrap = $('qs-cats');
    const searching = qsState.query.trim().length > 0;
    wrap.innerHTML =
      CATS.map(
        (c) =>
          `<button class="cat-chip${qsState.category === c ? ' selected' : ''}" data-cat="${c}">${c}</button>`
      ).join('') +
      `<span class="hit-count-label">${
        searching ? `${qsState.docs.length} 案命中` : '精选与最近案例'
      }</span>`;

    wrap.querySelectorAll('[data-cat]').forEach((btn) => {
      btn.onclick = () => {
        qsState.category = btn.dataset.cat;
        runSearch();
      };
    });
  }

  async function runSearch() {
    const q = qsState.query.trim();
    $('qs-clear').classList.toggle('hidden', !q);
    qsState.resultsByDocId.clear();

    if (q) {
      const res = await caseReaderAPI.searchCases({
        query: q,
        categoryFilter: qsState.category,
        scope: 'all',
        sort: 'relevance',
        limit: 60,
      });
      const results = res.results || [];
      qsState.docs = results.map((r) => {
        qsState.resultsByDocId.set(r.doc.id, r);
        return r.doc;
      });
    } else {
      const res = await caseReaderAPI.browseCases({
        categoryFilter: qsState.category,
        offset: 0,
        limit: 40,
      });
      qsState.docs = res.items || [];
    }

    if (!qsState.docs.some((d) => d.id === qsState.selectedDocId)) {
      qsState.selectedDocId = qsState.docs[0] ? qsState.docs[0].id : null;
    }
    renderCats();
    renderBody();
  }

  function renderBody() {
    const listEl = $('qs-list');
    const prevEl = $('qs-preview');

    if (!qsState.docs.length) {
      listEl.innerHTML = `<div class="empty-state"><div>未找到匹配案例</div></div>`;
      prevEl.innerHTML = `<div class="empty-state"><div>试试输入空格组合多词，如「诈骗 从犯」或「民法典第465条」</div></div>`;
      return;
    }

    listEl.innerHTML = qsState.docs
      .map((doc) => {
        const sel = doc.id === qsState.selectedDocId;
        return `
          <div class="case-card${sel ? ' selected' : ''}" data-id="${escapeHtml(doc.id)}">
            <div class="card-top-row">
              <span class="pill ${pillClass(doc.resolvedCategory)}">${escapeHtml(doc.categoryBadge)}</span>
              ${doc.isGuiding ? '<span class="pill pill-guiding">指导</span>' : ''}
              ${doc.displayCause ? `<span class="card-cause">${escapeHtml(doc.displayCause)}</span>` : ''}
            </div>
            <div class="card-title">${escapeHtml(doc.title)}</div>
            <div class="card-meta">${escapeHtml(
              doc.court ? `${doc.court} · ${doc.caseNo || doc.refNo}` : doc.refNo
            )}</div>
          </div>
        `;
      })
      .join('');

    listEl.querySelectorAll('[data-id]').forEach((el) => {
      el.onclick = () => {
        qsState.selectedDocId = el.dataset.id;
        renderBody();
      };
      el.ondblclick = () => {
        qsState.selectedDocId = el.dataset.id;
        openSelectedInMain();
      };
    });

    const activeEl = listEl.querySelector('.case-card.selected');
    if (activeEl) activeEl.scrollIntoView({ block: 'nearest' });

    const doc = qsState.docs.find((d) => d.id === qsState.selectedDocId) || qsState.docs[0];
    const meta = [doc.court, doc.caseNo, doc.instance, doc.judgeDate].filter(Boolean).join(' · ');

    prevEl.innerHTML = `
      <div class="qs-preview-scroll">
        <div style="display:flex;align-items:center;gap:6px;margin-bottom:8px;">
          <span class="pill ${pillClass(doc.resolvedCategory)}">${escapeHtml(doc.categoryBadge)}</span>
          ${doc.isGuiding ? '<span class="pill pill-guiding">指导性案例</span>' : ''}
          ${doc.displayCause ? `<span style="font-size:11px;font-weight:600;color:var(--text-secondary);">${escapeHtml(doc.displayCause)}</span>` : ''}
          <span style="margin-left:auto;font-family:var(--font-mono);font-size:10.5px;color:var(--text-tertiary);">${escapeHtml(doc.refNo || '')}</span>
        </div>
        <div style="font-size:14.5px;font-weight:700;line-height:1.45;margin-bottom:6px;">${escapeHtml(doc.title)}</div>
        ${meta ? `<div style="font-size:11px;color:var(--text-secondary);margin-bottom:10px;">${escapeHtml(meta)}</div>` : ''}
        <div style="font-size:11px;font-weight:700;color:var(--accent);margin-top:8px;">【裁判要旨】</div>
        <div class="qs-holding-box">${escapeHtml(doc.holding || '（点击下方按钮进入主阅读器查看完整基本案情与裁判理由）')}</div>
      </div>
      <div style="display:flex;align-items:center;justify-content:flex-end;gap:8px;padding:9px 14px;border-top:1px solid var(--border);">
        <button id="btn-qs-copy-holding" class="secondary-btn">${
          qsState.copiedFeedback ? '✓ 已复制裁判要旨引注' : '复制【裁判要旨】引注'
        }</button>
        <button id="btn-qs-open-doc" class="primary-btn">在主阅读器中精读 ↵</button>
      </div>
    `;

    prevEl.querySelector('#btn-qs-copy-holding').onclick = async () => {
      await caseReaderAPI.copyHoldingCitation(doc.id);
      qsState.copiedFeedback = true;
      renderBody();
      setTimeout(() => {
        qsState.copiedFeedback = false;
        renderBody();
      }, 1500);
    };
    prevEl.querySelector('#btn-qs-open-doc').onclick = openSelectedInMain;
  }

  function openSelectedInMain() {
    const doc = qsState.docs.find((d) => d.id === qsState.selectedDocId) || qsState.docs[0];
    if (!doc) return;
    const hit = qsState.resultsByDocId.get(doc.id);
    caseReaderAPI.openDocFromQuickSearch({
      docID: doc.id,
      targetParaIdx: hit ? hit.targetParaIdx : null,
      highlightQuery: qsState.query.trim(),
    });
  }

  function moveSelection(delta) {
    if (!qsState.docs.length) return;
    const idx = qsState.docs.findIndex((d) => d.id === qsState.selectedDocId);
    const next = Math.max(0, Math.min(qsState.docs.length - 1, (idx < 0 ? 0 : idx) + delta));
    qsState.selectedDocId = qsState.docs[next].id;
    renderBody();
  }

  let debounceTimer = null;
  $('qs-input').addEventListener('input', (e) => {
    qsState.query = e.target.value;
    if (debounceTimer) clearTimeout(debounceTimer);
    debounceTimer = setTimeout(runSearch, 90);
  });

  $('qs-clear').onclick = () => {
    qsState.query = '';
    $('qs-input').value = '';
    runSearch();
    $('qs-input').focus();
  };

  $('qs-open-main').onclick = () => {
    const doc = qsState.docs.find((d) => d.id === qsState.selectedDocId);
    if (doc) openSelectedInMain();
    else caseReaderAPI.hideQuickSearchWindow();
  };

  $('qs-quit').onclick = () => caseReaderAPI.quitApp();

  window.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      moveSelection(1);
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      moveSelection(-1);
    } else if (e.key === 'Enter') {
      e.preventDefault();
      openSelectedInMain();
    } else if (e.key === 'Escape') {
      e.preventDefault();
      caseReaderAPI.hideQuickSearchWindow();
    }
  });

  caseReaderAPI.onQuickSearchInit((data) => {
    if (data.readerSettings) qsState.readerSettings = data.readerSettings;
    qsState.systemIsDark = Boolean(data.systemIsDark);
    applyTheme();
    const sc = data.shortcut && data.shortcut !== 'none'
      ? data.shortcut.replace('CommandOrControl', caseReaderAPI.platform === 'darwin' ? '⌘' : 'Ctrl')
      : '';
    $('qs-shortcut').textContent = sc;
    $('qs-shortcut').classList.toggle('hidden', !sc);
    if (typeof data.query === 'string' && data.query) {
      qsState.query = data.query;
      $('qs-input').value = data.query;
    }
    runSearch();
    setTimeout(() => {
      $('qs-input').focus();
      $('qs-input').select();
    }, 30);
  });

  caseReaderAPI.onSystemThemeChanged(({ systemIsDark }) => {
    qsState.systemIsDark = Boolean(systemIsDark);
    applyTheme();
  });

  runSearch();
  $('qs-input').focus();
})();
