/* CaseReaderCN —— 阅读器前端交互（并列多条文定位、北大法宝 MCP 案号核验与法条即看、免隐藏侧栏边注、文内查找） */

(function () {
  "use strict";

  const CR = (window.CR = {});
  const host = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.bridge;

  const state = {
    doc: null,
    toc: [],
    annotations: [],
    settings: {
      font: "songti",
      size: 17,
      leading: 1.92,
      width: 38,
      effectiveTheme: "light",
      numbers: true,
      indent: 2,
    },
    activeIdx: -1,
    lastSelection: null,
    findMarks: [],
    findIndex: -1,
    findQuery: "",
    pkuReqSeq: 0,
    activePkuReq: 0,
  };

  function post(type, payload) {
    if (host) host.postMessage(Object.assign({ type: type }, payload || {}));
  }

  // ---------- 排版参数 ----------
  function applySettings(s) {
    Object.assign(state.settings, s || {});
    const root = document.documentElement;
    root.dataset.theme = state.settings.effectiveTheme || state.settings.theme || "light";
    root.dataset.numbers = state.settings.numbers === false ? "off" : "on";
    const fonts = {
      songti: '"Songti SC", "Source Han Serif SC", "Noto Serif CJK SC", STSong, Georgia, serif',
      pingfang: '-apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", sans-serif',
      kaiti: '"Kaiti SC", STKaiti, KaiTi, "Songti SC", serif',
      fangsong: '"STFangsong", "Fangsong SC", "Songti SC", serif',
      heiti: '"Heiti SC", "PingFang SC", "Noto Sans CJK SC", sans-serif',
    };
    root.style.setProperty("--reader-font", fonts[state.settings.font] || fonts.songti);
    root.style.setProperty("--reader-size", state.settings.size + "px");
    root.style.setProperty("--reader-leading", String(state.settings.leading));
    root.style.setProperty("--reader-width", String(state.settings.width));
    document.querySelectorAll("p.para:not(.no-indent)").forEach(function (p) {
      p.style.textIndent = state.settings.indent ? state.settings.indent + "em" : "0";
    });
    layoutMargin();
  }
  CR.setSettings = applySettings;
  CR.settings = state.settings;

  // ---------- 载入案例 ----------
  CR.setDoc = function (payload) {
    state.doc = payload.meta;
    state.toc = payload.toc || [];
    state.annotations = payload.annotations || [];
    state.activeIdx = -1;
    state.findMarks = [];
    state.findIndex = -1;
    hideCiteCard();

    const doc = document.getElementById("doc");
    doc.innerHTML = payload.html;
    document.getElementById("margin").innerHTML = "";
    document.title = state.doc.title || "阅读";

    applySettings(payload.settings || state.settings);
    applyAnnotations();
    hookInteractions();
    setupObserver();
    window.scrollTo(0, 0);
    reportActive(state.toc.length ? state.toc[0].idx : 0, true);
    setTimeout(layoutMargin, 80);
    post("loaded", { paragraphs: document.querySelectorAll("p.para").length });
  };

  CR.setAnnotations = function (list) {
    state.annotations = list || [];
    applyAnnotations();
  };

  // ---------- 交互绑定 ----------
  function hookInteractions() {
    document.querySelectorAll(".jump-btn").forEach(function (btn) {
      btn.addEventListener("click", function (e) {
        e.preventDefault();
        const targetIdx = parseInt(btn.dataset.goto, 10);
        CR.gotoParaIdx(targetIdx, false);
      });
    });

    document.querySelectorAll(".kw-chip").forEach(function (chip) {
      chip.addEventListener("click", function (e) {
        e.preventDefault();
        const kw = chip.dataset.kw || chip.textContent;
        if (kw) post("searchLibrary", { query: kw, scope: "causeAndKeywords" });
      });
    });

    document.querySelectorAll("p.para").forEach(function (p) {
      const num = p.querySelector(".pnum");
      if (num) {
        num.addEventListener("click", function (e) {
          e.stopPropagation();
          selectPara(p);
        });
      }
      p.addEventListener("click", function (e) {
        if (e.target.closest(".cite")) return;
        const hl = e.target.closest("mark.hl.has-note");
        if (hl && hl.dataset.annId) {
          pulseMarginNote(hl.dataset.annId);
          return;
        }
        selectPara(p);
      });
      p.addEventListener("dblclick", function () {
        selectPara(p);
        post("focusAI", { paraIdx: idx(p) });
      });
    });

    document.querySelectorAll(".cite").forEach(function (c) {
      c.addEventListener("click", function (e) {
        e.preventDefault();
        e.stopPropagation();
        showCiteCard(c);
      });
    });
  }

  function pulseMarginNote(annId) {
    const card = document.querySelector('.note-card[data-ann-id="' + annId + '"]');
    if (card) {
      card.scrollIntoView({ behavior: "smooth", block: "nearest" });
      card.classList.add("pulse");
      setTimeout(function () { card.classList.remove("pulse"); }, 1400);
    } else {
      post("openNote", { id: annId });
    }
  }

  function idx(el) {
    return parseInt(el.dataset.idx, 10);
  }

  function selectPara(el) {
    document.querySelectorAll("p.selected").forEach(function (p) { p.classList.remove("selected"); });
    if (!el || !el.classList.contains("para")) return;
    el.classList.add("selected");
    state.activeIdx = idx(el);
    reportActive(state.activeIdx, false);
  }

  // ---------- 滚动同步 ----------
  let rafPending = false;
  let lastReported = -1;

  function onScroll() {
    const h = document.documentElement;
    const pct = h.scrollTop / Math.max(1, h.scrollHeight - h.clientHeight);
    const bar = document.getElementById("progress");
    if (bar) bar.style.width = Math.min(100, pct * 100).toFixed(2) + "%";
    if (rafPending) return;
    rafPending = true;
    requestAnimationFrame(function () {
      rafPending = false;
      const near = nearestBlock();
      if (near) {
        document.querySelectorAll("p.active-para").forEach(function (p) { p.classList.remove("active-para"); });
        if (near.classList.contains("para")) near.classList.add("active-para");
        reportActive(idx(near), false);
        post("scroll", {
          paraIdx: idx(near),
          paraNumber: parseInt(near.dataset.number || "0", 10),
          progress: pct,
        });
      }
    });
  }

  function nearestBlock() {
    const nodes = document.querySelectorAll("[data-idx]");
    let best = null;
    for (let i = 0; i < nodes.length; i++) {
      const r = nodes[i].getBoundingClientRect();
      if (r.top <= 140) best = nodes[i];
      else break;
    }
    return best || nodes[0];
  }

  function reportActive(i, force) {
    if (!force && i === lastReported) return;
    lastReported = i;
    post("active", { paraIdx: i });
  }

  function setupObserver() {
    window.removeEventListener("scroll", onScroll);
    window.addEventListener("scroll", onScroll, { passive: true });
    onScroll();
  }

  CR.gotoParaIdx = function (i, flash) {
    const el = document.querySelector('[data-idx="' + i + '"]');
    if (!el) return;
    el.scrollIntoView({ behavior: "smooth", block: el.tagName.startsWith("H") ? "start" : "center" });
    if (flash !== false && el.classList.contains("para")) {
      el.classList.add("search-hit");
      setTimeout(function () { el.classList.remove("search-hit"); }, 1500);
    }
    if (el.classList.contains("para")) selectPara(el);
  };

  CR.gotoParaNumber = function (n) {
    const el = document.querySelector('p.para[data-number="' + n + '"]');
    if (el) CR.gotoParaIdx(idx(el), true);
  };

  // ---------- 文内精确查找（⌘F） ----------
  function unwrapFindMarks() {
    document.querySelectorAll("mark.find-mark").forEach(function (m) {
      const parent = m.parentNode;
      if (!parent) return;
      while (m.firstChild) parent.insertBefore(m.firstChild, m);
      parent.removeChild(m);
      parent.normalize();
    });
    state.findMarks = [];
    state.findIndex = -1;
  }

  CR.clearFind = function () {
    unwrapFindMarks();
    state.findQuery = "";
    post("findStatus", { count: 0, current: 0 });
  };

  CR.findInDoc = function (query) {
    unwrapFindMarks();
    const terms = String(query || "")
      .trim()
      .split(/[\s,，；;、]+/)
      .filter(function (s) { return s.length > 0; });
    if (!terms.length) {
      post("findStatus", { count: 0, current: 0 });
      return 0;
    }
    state.findQuery = query;

    const container = document.getElementById("doc");
    const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT, {
      acceptNode: function (node) {
        if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
        const p = node.parentElement;
        if (p && (p.classList.contains("pnum") || p.closest(".jump-bar"))) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      },
    });

    const textNodes = [];
    let cur;
    while ((cur = walker.nextNode())) textNodes.push(cur);

    const escaped = terms
      .slice()
      .sort(function (a, b) { return b.length - a.length; })
      .map(function (t) { return t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"); });
    const re = new RegExp("(" + escaped.join("|") + ")", "gi");

    const marks = [];
    textNodes.forEach(function (node) {
      const val = node.nodeValue;
      re.lastIndex = 0;
      if (!re.test(val)) return;
      re.lastIndex = 0;
      const frag = document.createDocumentFragment();
      let last = 0;
      let m;
      while ((m = re.exec(val)) !== null) {
        if (m.index > last) {
          frag.appendChild(document.createTextNode(val.slice(last, m.index)));
        }
        const mk = document.createElement("mark");
        mk.className = "find-mark";
        mk.textContent = m[0];
        frag.appendChild(mk);
        marks.push(mk);
        last = m.index + m[0].length;
        if (m[0].length === 0) re.lastIndex++;
      }
      if (last < val.length) {
        frag.appendChild(document.createTextNode(val.slice(last)));
      }
      if (node.parentNode) node.parentNode.replaceChild(frag, node);
    });

    state.findMarks = marks;
    if (marks.length > 0) {
      state.findIndex = 0;
      focusFindMark(0);
    } else {
      post("findStatus", { count: 0, current: 0 });
    }
    return marks.length;
  };

  CR.findStep = function (delta) {
    const n = state.findMarks.length;
    if (!n) return;
    state.findIndex = (state.findIndex + (delta || 1) + n) % n;
    focusFindMark(state.findIndex);
  };

  function focusFindMark(i) {
    state.findMarks.forEach(function (m, idx) {
      m.classList.toggle("current", idx === i);
    });
    const target = state.findMarks[i];
    if (target) target.scrollIntoView({ behavior: "smooth", block: "center" });
    post("findStatus", { count: state.findMarks.length, current: i + 1 });
  }

  CR.markSearch = function (q) { return CR.findInDoc(q); };

  // 支持按规范名（如 "《中华人民共和国民法典》第465条"）精准定位并列后续条文！
  CR.flashCite = function (canonical) {
    const list = Array.from(document.querySelectorAll(".cite")).filter(function (c) {
      if ((c.dataset.display || "") === canonical || c.textContent === canonical) return true;
      if (c.dataset.cite === "statute" && c.dataset.law) {
        const rawArt = c.dataset.articleRaw || c.dataset.article || "";
        const artPart = rawArt.indexOf("条") >= 0 ? ("第" + rawArt) : ("第" + rawArt + "条");
        const built = "《" + c.dataset.law + "》" + artPart;
        if (canonical.indexOf(built) === 0 || built === canonical) return true;
      }
      return false;
    });
    list.forEach(function (c) {
      c.classList.add("statute-flash");
      setTimeout(function () { c.classList.remove("statute-flash"); }, 1400);
    });
    if (list.length) list[0].scrollIntoView({ behavior: "smooth", block: "center" });
    return list.length;
  };

  // ---------- 引注浮层（集成北大法宝 MCP 实时查询原文 & 法条全文） ----------
  function formatStatuteTitle(law, artRaw, extra) {
    if (!artRaw) return "《" + law + "》";
    const artPart = artRaw.indexOf("条") >= 0
      ? (artRaw.indexOf("第") === 0 ? artRaw : "第" + artRaw)
      : ("第" + artRaw + "条");
    return "《" + law + "》" + artPart + (extra || "");
  }

  function showCiteCard(el) {
    const card = document.getElementById("citecard");
    const kind = el.dataset.cite;
    const display = el.dataset.display || el.textContent;
    const law = el.dataset.law || "";
    const art = el.dataset.articleRaw || el.dataset.article || "";
    const caseNo = el.dataset.case || display;
    const extra = el.dataset.extra || "";

    const reqId = ++state.pkuReqSeq;
    state.activePkuReq = reqId;

    let title = display;
    let sub = "";
    let libQuery = display;
    let showPkuBox = false;
    let pkuLoadingText = "";

    if (kind === "statute") {
      title = formatStatuteTitle(law || display, art, extra);
      const artPart = art.indexOf("条") >= 0 ? ("第" + art) : ("第" + art + "条");
      libQuery = (law || "") + " " + artPart;
      showPkuBox = true;
      pkuLoadingText = "正在通过北大法宝 MCP 获取条文原文…";
    } else if (kind === "lawRef") {
      title = display;
      sub = "法律法规引注";
      libQuery = law || display.replace(/[《》]/g, "");
    } else if (kind === "caseRef") {
      title = caseNo;
      libQuery = caseNo;
      showPkuBox = true;
      pkuLoadingText = "正在通过北大法宝 MCP 核查是否收录该案号原文…";
    } else if (kind === "docNo") {
      title = extra || display;
      sub = "司法解释文号";
    } else if (kind === "guiding") {
      title = extra || display;
      sub = "最高人民法院指导性案例";
    }

    card.innerHTML =
      '<span class="cc-kind">' + escapeHtml(kindLabel(kind)) + "</span>" +
      '<p class="cc-title">' + escapeHtml(title) + "</p>" +
      (sub ? '<div class="cc-sub">' + escapeHtml(sub) + "</div>" : "") +
      (showPkuBox
        ? '<div class="cc-pku-box" id="cc-pku-box"><div class="pku-status">' + escapeHtml(pkuLoadingText) + "</div></div>"
        : "") +
      '<div class="cc-row">' +
      '<button class="primary" data-act="searchLib">搜本库相关案例</button>' +
      '<button data-act="copy">复制引注</button>' +
      '<button data-act="locate">文内定位</button>' +
      (kind === "statute" || kind === "lawRef" ? '<button data-act="flk">国家法规库</button>' : "") +
      "</div>";

    positionCiteCard(el, card);

    card.querySelector('[data-act="searchLib"]').onclick = function () {
      post("searchLibrary", {
        query: libQuery.trim(),
        scope: (kind === "statute" || kind === "lawRef") ? "statute" : "all",
      });
      hideCiteCard();
    };
    card.querySelector('[data-act="copy"]').onclick = function () {
      post("copy", { text: title });
      hideCiteCard();
    };
    card.querySelector('[data-act="locate"]').onclick = function () {
      CR.flashCite(kind === "statute" ? title.replace(/第[0-9一二三四五六七八九十]+[款项]/g, "") : display);
      hideCiteCard();
    };
    const flkBtn = card.querySelector('[data-act="flk"]');
    if (flkBtn) {
      flkBtn.onclick = function () {
        post("webSearch", { query: display, kind: kind, law: law, article: art });
        hideCiteCard();
      };
    }

    // 发起北大法宝 MCP 异步查询（案号查原文 / 法条取正文）
    if (kind === "caseRef") {
      post("pkulawCaseLookup", { reqId: reqId, caseNo: caseNo });
    } else if (kind === "statute" && law && art) {
      post("pkulawLawLookup", { reqId: reqId, law: law, article: art });
    }
  }

  function positionCiteCard(anchorEl, card) {
    const r = anchorEl.getBoundingClientRect();
    card.classList.add("show");
    const vw = document.documentElement.clientWidth || window.innerWidth;
    const cw = card.offsetWidth;
    const ch = card.offsetHeight;
    let left = r.left + window.scrollX + r.width / 2 - cw / 2;
    left = Math.max(12, Math.min(left, vw - cw - 12));
    card.style.left = left + "px";
    if (r.bottom + ch + 16 > window.innerHeight && r.top > ch + 20) {
      card.style.top = Math.max(window.scrollY + 10, r.top + window.scrollY - ch - 10) + "px";
    } else {
      card.style.top = r.bottom + window.scrollY + 10 + "px";
    }
  }

  // Swift 端返回北大法宝案号核查结果
  CR.onPKULawCaseResult = function (payload) {
    if (!payload || payload.reqId !== state.activePkuReq) return;
    const box = document.getElementById("cc-pku-box");
    if (!box) return;

    if (payload.error) {
      box.innerHTML = '<div class="pku-status miss">法宝查询提示：' + escapeHtml(payload.error) + "</div>";
      return;
    }
    const items = payload.items || [];
    if (!items.length) {
      box.innerHTML = '<div class="pku-status miss">北大法宝暂未收录该案号原文</div>';
      return;
    }

    let html = '<div class="pku-status">北大法宝已收录原文（匹配 ' + (payload.totalCount || items.length) + " 篇）</div>";
    items.forEach(function (it) {
      const metaParts = [];
      if (it.court) metaParts.push(it.court);
      if (it.date) metaParts.push(it.date);
      if (it.docType) metaParts.push(it.docType);
      if (it.resultType) metaParts.push(it.resultType);
      if (it.grades && it.grades.length) metaParts.push(it.grades.join("·"));

      html += '<div class="pku-item">';
      html += '<div class="pku-item-title">' + escapeHtml(it.title) + "</div>";
      if (metaParts.length) {
        html += '<div class="pku-item-meta">' + escapeHtml(metaParts.join(" · ")) + "</div>";
      }
      if (it.judges && it.judges.length) {
        html += '<div class="pku-item-meta">审理法官：' + escapeHtml(it.judges.join("、")) + "</div>";
      }
      if (it.previewExcerpt) {
        html += '<div class="pku-item-excerpt">' + escapeHtml(it.previewExcerpt) + "</div>";
      }
      html += '<div class="pku-item-actions">';
      html += '<button class="pku-act-btn solid" data-full-gid="' + escapeHtml(it.gid || "") + '" data-full-cno="' + escapeHtml(it.caseNumber || payload.caseNo || "") + '">应用内读全文' + (it.charCount > 80 ? " (" + it.charCount + "字)" : "") + "</button>";
      html += '<button class="pku-act-btn" data-imp-gid="' + escapeHtml(it.gid || "") + '" data-imp-cno="' + escapeHtml(it.caseNumber || payload.caseNo || "") + '">导入本库精读</button>';
      if (it.url) {
        html += '<a class="pku-link" data-open-url="' + escapeHtml(it.url) + '">法宝网页 ↗</a>';
      }
      html += "</div>";
      html += "</div>";
    });
    box.innerHTML = html;
    box.querySelectorAll("[data-full-cno]").forEach(function (btn) {
      btn.onclick = function (e) {
        e.preventDefault();
        post("pkulawOpenFullText", { caseNo: btn.dataset.fullCno, gid: btn.dataset.fullGid });
        hideCiteCard();
      };
    });
    box.querySelectorAll("[data-imp-cno]").forEach(function (btn) {
      btn.onclick = function (e) {
        e.preventDefault();
        post("pkulawImportCase", { caseNo: btn.dataset.impCno, gid: btn.dataset.impGid });
        hideCiteCard();
      };
    });
    box.querySelectorAll("[data-open-url]").forEach(function (a) {
      a.onclick = function (e) {
        e.preventDefault();
        post("openURL", { url: a.dataset.openUrl });
      };
    });
  };

  // Swift 端返回北大法宝法条原文结果
  CR.onPKULawArticleResult = function (payload) {
    if (!payload || payload.reqId !== state.activePkuReq) return;
    const box = document.getElementById("cc-pku-box");
    if (!box) return;

    if (payload.error || !payload.content) {
      box.innerHTML = '<div class="pku-status miss">' + escapeHtml(payload.error || "北大法宝未查到对应现行条文") + "</div>";
      return;
    }
    const statusLabel = "北大法宝条文原文" + (payload.timeliness ? " · " + payload.timeliness : "");
    let html = '<div class="pku-status">' + escapeHtml(statusLabel) + "</div>";
    html += '<div class="pku-law-text">' + escapeHtml(payload.content) + "</div>";
    if (payload.url) {
      html += '<a class="pku-link" data-open-url="' + escapeHtml(payload.url) + '">在北大法宝查看条文 ↗</a>';
    }
    box.innerHTML = html;
    box.querySelectorAll("[data-open-url]").forEach(function (a) {
      a.onclick = function (e) {
        e.preventDefault();
        post("openURL", { url: a.dataset.openUrl });
      };
    });
  };

  function kindLabel(k) {
    return { statute: "适用法条", lawRef: "法律法规", caseRef: "关联案号 · 法宝核验", docNo: "司法解释", guiding: "指导性案例" }[k] || "引注";
  }

  function hideCiteCard() {
    state.activePkuReq = -1;
    document.getElementById("citecard").classList.remove("show");
  }

  function escapeHtml(s) {
    return String(s == null ? "" : s)
      .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  // ---------- 划词浮条 ----------
  const selbar = () => document.getElementById("selbar");

  function syncSelectionBar() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed) {
      hideSelBarSoon();
      return;
    }
    const text = sel.toString().trim();
    if (text.length < 1) { hideSelBarSoon(); return; }
    if (!sel.rangeCount) return;
    const range = sel.getRangeAt(0);
    let node = range.startContainer;
    if (node.nodeType === 3) node = node.parentNode;
    const para = node && node.closest ? node.closest("p.para") : null;
    if (!para) return;
    if (selTimer) clearTimeout(selTimer);
    state.lastSelection = { paraIdx: idx(para), text: text, para: para, range: range.cloneRange() };
    showSelBar(range);
  }

  document.addEventListener("selectionchange", syncSelectionBar);
  document.addEventListener("touchend", function (e) {
    if (e.target && e.target.closest && e.target.closest("#selbar")) return;
    setTimeout(syncSelectionBar, 60);
  }, { passive: true });

  let selTimer = null;
  function hideSelBarSoon() {
    if (selTimer) clearTimeout(selTimer);
    selTimer = setTimeout(function () {
      const sel = window.getSelection();
      if (!sel || sel.isCollapsed) {
        state.lastSelection = null;
        selbar().classList.remove("show");
      }
    }, 160);
  }

  function showSelBar(range) {
    const bar = selbar();
    if (!bar.dataset.ready) buildSelBar();
    const r = range.getBoundingClientRect();
    if (!r || (!r.width && !r.height)) return;
    bar.classList.remove("below");
    bar.classList.add("show");
    const vw = document.documentElement.clientWidth || window.innerWidth;
    const half = bar.offsetWidth / 2;
    const barHeight = bar.offsetHeight || 38;
    let left = r.left + window.scrollX + r.width / 2;
    left = Math.max(half + 10, Math.min(left, vw - half - 10));
    bar.style.left = left + "px";

    if (r.top < barHeight + 44) {
      bar.classList.add("below");
      bar.style.top = (r.bottom + window.scrollY + 12) + "px";
    } else {
      bar.style.top = Math.max(window.scrollY + barHeight + 8, r.top + window.scrollY - 10) + "px";
    }
  }

  function buildSelBar() {
    const bar = selbar();
    bar.dataset.ready = "1";
    bar.innerHTML =
      '<button data-act="copy">复制</button>' +
      '<button data-act="copyCite">复制带引注</button>' +
      '<span class="sep"></span>' +
      '<button class="swatch y" data-color="黄色" title="黄色高亮"></button>' +
      '<button class="swatch g" data-color="绿色" title="绿色高亮"></button>' +
      '<button class="swatch b" data-color="蓝色" title="蓝色高亮"></button>' +
      '<button class="swatch p" data-color="粉色" title="粉色高亮"></button>' +
      '<span class="sep"></span>' +
      '<button data-act="note">批注…</button>' +
      '<button data-act="ai">问 AI</button>';

    bar.addEventListener("mousedown", function (e) { e.preventDefault(); }, true);
    bar.addEventListener("touchstart", function () {
      if (selTimer) clearTimeout(selTimer);
    }, { passive: true, capture: true });

    bar.querySelectorAll("button").forEach(function (b) {
      b.addEventListener("click", function (e) {
        e.preventDefault();
        e.stopPropagation();
        const sel = state.lastSelection;
        if (!sel) return;
        const act = b.dataset.act;
        const color = b.dataset.color;
        const offs = rangeOffsets(sel.para, sel.range);
        if (act === "copy") {
          post("copy", { text: sel.text });
        } else if (act === "copyCite") {
          post("copyWithCite", { text: sel.text, paraIdx: sel.paraIdx });
        } else if (act === "note") {
          post("requestNote", {
            text: sel.text, paraIdx: sel.paraIdx, color: color || "黄色",
            loc: offs.start, len: offs.len,
          });
        } else if (act === "ai") {
          post("askAI", { text: sel.text, paraIdx: sel.paraIdx });
        } else if (color) {
          post("annotate", {
            kind: "highlight",
            color: color,
            paraIdx: sel.paraIdx,
            loc: offs.start,
            len: offs.len,
            text: sel.text,
          });
        }
        clearSelection();
      });
    });
  }

  function clearSelection() {
    const sel = window.getSelection();
    if (sel) sel.removeAllRanges();
    state.lastSelection = null;
    selbar().classList.remove("show");
  }

  function rangeOffsets(paraEl, range) {
    const walker = document.createTreeWalker(paraEl, NodeFilter.SHOW_TEXT, {
      acceptNode: function (n) {
        return n.parentElement && n.parentElement.classList.contains("pnum")
          ? NodeFilter.FILTER_REJECT
          : NodeFilter.FILTER_ACCEPT;
      },
    });
    let acc = 0, start = -1, end = -1, n;
    while ((n = walker.nextNode())) {
      const len = n.nodeValue.length;
      if (start < 0 && n === range.startContainer) start = acc + range.startOffset;
      if (n === range.endContainer) end = acc + range.endOffset;
      acc += len;
      if (start >= 0 && end >= 0) break;
    }
    if (start < 0) start = 0;
    if (end < 0) end = acc;
    if (end < start) { const t = start; start = end; end = t; }
    return { start: start, len: end - start };
  }

  // ---------- 批注与纸面右侧边注渲染（精确像素对齐段落，带内联编辑与删除） ----------
  function unwrapMarks() {
    document.querySelectorAll("mark.hl").forEach(function (m) {
      const parent = m.parentNode;
      while (m.firstChild) parent.insertBefore(m.firstChild, m);
      parent.removeChild(m);
    });
    document.querySelectorAll("p.para").forEach(function (p) { p.normalize(); });
  }

  function applyAnnotations() {
    unwrapMarks();
    const byPara = {};
    state.annotations.forEach(function (a) {
      (byPara[a.paraIdx] = byPara[a.paraIdx] || []).push(a);
    });
    Object.keys(byPara).forEach(function (k) {
      const para = document.querySelector('p.para[data-idx="' + k + '"]');
      if (!para) return;
      byPara[k]
        .slice()
        .sort(function (a, b) { return b.len - a.len; })
        .forEach(function (a) { wrapRange(para, a.loc, a.len, a); });
    });
    rebuildMargin();
  }

  function wrapRange(paraEl, start, len, a) {
    if (len <= 0) return;
    const walker = document.createTreeWalker(paraEl, NodeFilter.SHOW_TEXT, {
      acceptNode: function (n) {
        return n.parentElement && n.parentElement.classList.contains("pnum")
          ? NodeFilter.FILTER_REJECT
          : NodeFilter.FILTER_ACCEPT;
      },
    });
    let acc = 0;
    const jobs = [];
    let n;
    while ((n = walker.nextNode())) {
      if (n.parentNode.closest && n.parentNode.closest("mark.hl")) { acc += n.nodeValue.length; continue; }
      const s = acc;
      const e = acc + n.nodeValue.length;
      acc = e;
      const a0 = Math.max(start, s);
      const a1 = Math.min(start + len, e);
      if (a1 <= a0) continue;
      jobs.push({ node: n, from: a0 - s, to: a1 - s });
    }
    jobs.forEach(function (j) {
      const node = j.node;
      if (!node.parentNode) return;
      const text = node.nodeValue;
      const mid = text.slice(j.from, j.to);
      if (!mid) return;
      const before = text.slice(0, j.from);
      const after = text.slice(j.to);
      const mark = document.createElement("mark");
      mark.className = "hl" + (a.note ? " has-note" : "");
      mark.dataset.annId = a.id;
      if (a.color) mark.classList.add("hl-" + a.color);
      mark.textContent = mid;
      const parent = node.parentNode;
      if (before) parent.insertBefore(document.createTextNode(before), node);
      parent.insertBefore(mark, node);
      if (after) parent.insertBefore(document.createTextNode(after), node);
      parent.removeChild(node);
    });
  }

  function rebuildMargin() {
    const margin = document.getElementById("margin");
    margin.innerHTML = "";
    const notes = state.annotations.filter(function (a) { return a.note && a.note.length; });
    if (!notes.length) return;

    // 先插入第一个节点使 #margin:not(:empty) 参与 flex 布局，再测量真实坐标对齐段落
    const entries = notes.map(function (a) {
      const para = document.querySelector('p.para[data-idx="' + a.paraIdx + '"]');
      const card = document.createElement("div");
      card.className = "note-card";
      card.dataset.annId = a.id;
      card.innerHTML =
        '<span class="nc-quote">「' + escapeHtml(a.text.slice(0, 42)) + '」</span>' +
        '<span class="nc-body">' + escapeHtml(a.note) + "</span>" +
        '<div class="nc-foot">' +
        '<span>第 ' + (para ? para.dataset.number : "?") + " 段</span>" +
        '<span class="nc-actions">' +
        '<button class="nc-btn" data-act="edit">编辑</button>' +
        '<button class="nc-btn del" data-act="del">删除</button>' +
        "</span></div>";

      card.addEventListener("click", function (e) {
        const btn = e.target.closest(".nc-btn");
        if (btn) {
          e.stopPropagation();
          if (btn.dataset.act === "edit") post("editNote", { id: a.id });
          else if (btn.dataset.act === "del") post("deleteNote", { id: a.id });
          return;
        }
        if (para) CR.gotoParaIdx(a.paraIdx, true);
      });
      margin.appendChild(card);
      return { card: card, para: para };
    });

    if (window.innerWidth <= 768) {
      entries.forEach(function (item) { item.card.style.top = ""; });
      return;
    }

    const marginRect = margin.getBoundingClientRect();
    const positioned = entries.map(function (item) {
      const anchorEl = item.para
        ? (item.para.querySelector('mark.hl[data-ann-id="' + item.card.dataset.annId + '"]') || item.para)
        : null;
      const top = anchorEl ? (anchorEl.getBoundingClientRect().top - marginRect.top) : 0;
      return { card: item.card, top: Math.max(0, top) };
    });

    positioned.sort(function (x, y) { return x.top - y.top; });
    let lastBottom = -999;
    positioned.forEach(function (c) {
      const h = c.card.offsetHeight;
      let top = c.top;
      if (top < lastBottom + 10) top = lastBottom + 10;
      c.card.style.top = top + "px";
      lastBottom = top + h;
    });
  }

  CR.layoutMargin = layoutMargin;
  function layoutMargin() { rebuildMargin(); }

  let resizeTimer = null;
  window.addEventListener("resize", function () {
    if (resizeTimer) clearTimeout(resizeTimer);
    resizeTimer = setTimeout(rebuildMargin, 120);
  });

  CR.aiFlashPara = function (i) { CR.gotoParaIdx(i, true); };

  document.addEventListener("click", function (e) {
    const card = document.getElementById("citecard");
    if (card.classList.contains("show") && !e.target.closest("#citecard") && !e.target.closest(".cite")) {
      hideCiteCard();
    }
  });

  document.addEventListener("keydown", function (e) {
    if (e.key === "Escape") {
      hideCiteCard();
      selbar().classList.remove("show");
    }
  });

  let saveTimer = null;
  window.addEventListener("scroll", function () {
    if (saveTimer) clearTimeout(saveTimer);
    saveTimer = setTimeout(function () {
      const near = nearestBlock();
      if (near) post("savePosition", { paraIdx: idx(near), progress: document.documentElement.scrollTop });
    }, 900);
  }, { passive: true });

  post("ready", {});
})();
