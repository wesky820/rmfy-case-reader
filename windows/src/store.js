'use strict';

/**
 * 案例资料库与案例级 FTS5 检索引擎（1:1 对应 Sources/CaseReaderCN/Store.swift）
 * 采用纯 WASM SQLite 3.54+（node-sqlite3-wasm），原生支持 FTS5 trigram + bm25 + snippet，
 * 零 C++ 编译（node-gyp），在 Windows / macOS / Linux CI 上 100% 免编译稳定运行。
 */

const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const crypto = require('crypto');
const { Database } = require('node-sqlite3-wasm');

const {
  CaseCategoryFilters,
  ParaKind,
  resolveCategory,
  matchesCategoryFilter,
  normalizeSearchScope,
  normalizeSortOrder,
  detectDocKind,
  enrichDoc,
} = require('./models');
const { CitationEngine } = require('./citations');
const { CaseLibraryParser } = require('./parser');
const {
  SUPPORTED_EXTENSIONS,
  stableCaseID,
  loadDocumentFile,
  isCaseLibraryDirectory,
  walkFiles,
  importCaseLibraryTree,
} = require('./ingest');

const FUSED_LAW_ART_RE =
  /^([\u4e00-\u9fa5]{2,24}?)(?:第\s*([0-9〇零一二三四五六七八九十百千]{1,10})\s*条(之[一二三四五六七八九十0-9]{1,3})?|([0-9]{1,4})\s*条)$/;
const STANDALONE_ART_RE =
  /^第?\s*([0-9〇零一二三四五六七八九十百千]{1,10})\s*条(之[一二三四五六七八九十0-9]{1,3})?$/;

function tokenizeQuery(query) {
  const cleaned = String(query || '')
    .replace(/《/g, ' ')
    .replace(/》/g, ' ');
  const rawTokens = cleaned
    .split(/[\s，,；;、]+/)
    .map((s) => s.trim())
    .filter(Boolean);

  const expanded = [];
  for (const tok of rawTokens) {
    const m = tok.match(FUSED_LAW_ART_RE);
    if (m) {
      const lawPart = m[1];
      if (m[2] != null) {
        const rawNum = m[2];
        const zhi = m[3] || '';
        const parsed = CitationEngine.chineseToInt(rawNum);
        const normNum = parsed != null ? String(parsed) : rawNum;
        expanded.push(lawPart);
        expanded.push(`第${normNum}条${zhi}`);
        continue;
      }
      if (m[4] != null) {
        expanded.push(lawPart);
        expanded.push(`第${m[4]}条`);
        continue;
      }
    }

    if (tok.startsWith('第') || tok.endsWith('条')) {
      const sm = tok.match(STANDALONE_ART_RE);
      if (sm) {
        const parsed = CitationEngine.chineseToInt(sm[1]);
        if (parsed != null) {
          expanded.push(`第${parsed}条${sm[2] || ''}`);
          continue;
        }
      }
    }
    expanded.push(tok);
  }

  const seen = new Set();
  return expanded.filter((t) => {
    if (seen.has(t)) return false;
    seen.add(t);
    return true;
  });
}

function ftsColumnsForScope(scope) {
  switch (normalizeSearchScope(scope)) {
    case 'holding':
      return 'holding';
    case 'causeAndKeywords':
      return 'category_cause keywords';
    case 'statute':
      return 'related_index';
    case 'titleAndMeta':
      return 'title meta_info';
    case 'all':
    default:
      return '';
  }
}

function escapeRegExp(s) {
  return String(s).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function highlightSnippet(text, terms, maxLen = 92) {
  const flat = String(text || '')
    .replace(/\n+/g, ' ')
    .replace(/\s{2,}/g, ' ')
    .trim();
  if (!flat) return '';

  let anchorIdx = -1;
  for (const t of terms) {
    if (!t) continue;
    const idx = flat.toLowerCase().indexOf(t.toLowerCase());
    if (idx >= 0) {
      anchorIdx = idx;
      break;
    }
  }

  let slice;
  if (anchorIdx >= 0) {
    const start = Math.max(0, anchorIdx - 28);
    const end = Math.min(flat.length, start + maxLen);
    let s = flat.slice(start, end);
    if (start > 0) s = '…' + s;
    if (end < flat.length) s += '…';
    slice = s;
  } else {
    slice = flat.length > maxLen ? `${flat.slice(0, maxLen)}…` : flat;
  }

  let marked = slice;
  const sortedTerms = [...terms].filter(Boolean).sort((a, b) => b.length - a.length);
  for (const t of sortedTerms) {
    const wrappedRe = new RegExp(`【${escapeRegExp(t)}】`, 'gi');
    const plainRe = new RegExp(escapeRegExp(t), 'gi');
    marked = marked.replace(wrappedRe, (m) => m.slice(1, -1));
    marked = marked.replace(plainRe, (m) => `【${m}】`);
  }
  return marked;
}

class Library {
  constructor({ userDataDir, seedGzPath = null } = {}) {
    if (!userDataDir) {
      throw new Error('Library requires userDataDir');
    }
    this.userDataDir = userDataDir;
    fs.mkdirSync(this.userDataDir, { recursive: true });
    this.dbPath = path.join(this.userDataDir, 'library.sqlite');
    this.seedGzPath = seedGzPath;

    this.db = null;
    this.docs = [];
    this.docsByID = new Map();
    this.annotations = [];
    this.parasCache = new Map();
    this.expandedRelCache = new Map();

    this.openDB();
    this.migrate();
    this.reload();
  }

  resolveSeedGzCandidates() {
    const candidates = [];
    if (this.seedGzPath) candidates.push(this.seedGzPath);
    if (process.resourcesPath) {
      candidates.push(path.join(process.resourcesPath, 'seed_cases.sqlite.gz'));
      candidates.push(path.join(process.resourcesPath, 'Resources', 'seed_cases.sqlite.gz'));
    }
    const repoRoot = path.resolve(__dirname, '..', '..');
    candidates.push(path.join(repoRoot, 'Resources', 'seed_cases.sqlite.gz'));
    candidates.push(path.resolve(process.cwd(), '..', 'Resources', 'seed_cases.sqlite.gz'));
    candidates.push(path.resolve(process.cwd(), 'Resources', 'seed_cases.sqlite.gz'));
    return candidates;
  }

  installBundledSeedDatabaseIfNeeded() {
    if (fs.existsSync(this.dbPath) && fs.statSync(this.dbPath).size > 4096) {
      return false;
    }
    const seedFile = this.resolveSeedGzCandidates().find((p) => p && fs.existsSync(p));
    if (!seedFile) return false;

    const tmpPath = `${this.dbPath}.tmp.${process.pid}`;
    try {
      const gzBuffer = fs.readFileSync(seedFile);
      const sqliteBuffer = zlib.gunzipSync(gzBuffer);
      fs.writeFileSync(tmpPath, sqliteBuffer);
      fs.renameSync(tmpPath, this.dbPath);
      return true;
    } catch (err) {
      try {
        if (fs.existsSync(tmpPath)) fs.unlinkSync(tmpPath);
      } catch (_) {}
      throw err;
    }
  }

  openDB() {
    this.installBundledSeedDatabaseIfNeeded();
    this.db = new Database(this.dbPath);
    try {
      this.db.exec('PRAGMA synchronous=NORMAL;');
      this.db.exec('PRAGMA temp_store=MEMORY;');
    } catch (_) {}
  }

  close() {
    if (this.db) {
      try {
        this.db.close();
      } catch (_) {}
      this.db = null;
    }
  }

  migrate() {
    if (!this.db) return;
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS docs(
        id TEXT PRIMARY KEY,
        title TEXT, file_path TEXT, file_name TEXT, kind TEXT,
        court TEXT, case_no TEXT, cause TEXT, judge_date TEXT,
        imported_at REAL, last_opened REAL, open_count INTEGER DEFAULT 0,
        char_count INTEGER, page_count INTEGER, fingerprint TEXT,
        ref_no TEXT, category TEXT, sub_category TEXT, region TEXT, instance TEXT,
        holding TEXT, keywords TEXT, related_index TEXT, pdf_path TEXT,
        is_guiding INTEGER DEFAULT 0, entry_date TEXT DEFAULT ''
      );
      CREATE TABLE IF NOT EXISTS paras(
        doc_id TEXT, idx INTEGER, kind TEXT, text TEXT, number INTEGER,
        PRIMARY KEY(doc_id, idx)
      );
      CREATE TABLE IF NOT EXISTS annotations(
        id TEXT PRIMARY KEY, doc_id TEXT, para_idx INTEGER, loc INTEGER, len INTEGER,
        text TEXT, note TEXT, kind TEXT, color TEXT, created_at REAL
      );
      CREATE TABLE IF NOT EXISTS folders(path TEXT PRIMARY KEY, added_at REAL);
      CREATE INDEX IF NOT EXISTS idx_paras_doc ON paras(doc_id);
      CREATE INDEX IF NOT EXISTS idx_docs_ref ON docs(ref_no);
    `);

    const existingCols = new Set(
      this.db.all('PRAGMA table_info(docs)').map((r) => r.name)
    );
    const textCols = [
      'ref_no',
      'category',
      'sub_category',
      'region',
      'instance',
      'holding',
      'keywords',
      'related_index',
      'pdf_path',
      'entry_date',
    ];
    for (const c of textCols) {
      if (!existingCols.has(c)) {
        this.db.exec(`ALTER TABLE docs ADD COLUMN ${c} TEXT DEFAULT '';`);
      }
    }
    if (!existingCols.has('is_guiding')) {
      this.db.exec('ALTER TABLE docs ADD COLUMN is_guiding INTEGER DEFAULT 0;');
    }

    this.db.exec(`
      CREATE VIRTUAL TABLE IF NOT EXISTS para_fts USING fts5(
        text, doc_id UNINDEXED, idx UNINDEXED, number UNINDEXED, tokenize='trigram'
      );
      CREATE VIRTUAL TABLE IF NOT EXISTS case_fts USING fts5(
        title,
        category_cause,
        keywords,
        meta_info,
        holding,
        related_index,
        body_text,
        doc_id UNINDEXED,
        tokenize='trigram'
      );
    `);

    this.ensureCaseFTSPopulated();
  }

  ensureCaseFTSPopulated() {
    if (!this.db) return;
    const uvRow = this.db.get('PRAGMA user_version');
    const userVer = uvRow ? Number(Object.values(uvRow)[0] || 0) : 0;
    const docCount = Number((this.db.get('SELECT count(*) AS n FROM docs') || {}).n || 0);
    const ftsCount = Number((this.db.get('SELECT count(*) AS n FROM case_fts') || {}).n || 0);

    if (!(docCount > 0 && (ftsCount < Math.floor(docCount / 2) || userVer < 3))) {
      if (userVer < 3) this.db.exec('PRAGMA user_version = 3;');
      return;
    }

    const rows = this.db.all(`
      SELECT d.id,
             COALESCE(d.title,'') AS title,
             COALESCE(d.category,'') AS category,
             COALESCE(d.sub_category,'') AS subCategory,
             COALESCE(d.cause,'') AS cause,
             COALESCE(d.keywords,'') AS keywords,
             COALESCE(d.ref_no,'') AS refNo,
             COALESCE(d.case_no,'') AS caseNo,
             COALESCE(d.court,'') AS court,
             COALESCE(d.region,'') AS region,
             COALESCE(d.instance,'') AS instance,
             COALESCE(d.holding,'') AS holding,
             COALESCE(d.related_index,'') AS related,
             COALESCE((SELECT group_concat(p.text, char(10)) FROM paras p WHERE p.doc_id = d.id AND p.kind = 'body'), '') AS body
      FROM docs d
    `);

    const insStmt = this.db.prepare(`
      INSERT INTO case_fts(title, category_cause, keywords, meta_info, holding, related_index, body_text, doc_id)
      VALUES(?,?,?,?,?,?,?,?)
    `);

    try {
      this.db.exec('BEGIN IMMEDIATE;');
      this.db.exec('DELETE FROM case_fts;');
      for (const r of rows) {
        const resolvedCat = resolveCategory({
          rawCategory: r.category,
          caseNo: r.caseNo,
          title: r.title,
          subCategory: r.subCategory || r.cause,
          keywords: r.keywords,
        });
        const catCause = `${resolvedCat} ${r.category} ${r.subCategory} ${r.cause}`.trim();
        const meta = `${r.refNo} ${r.caseNo} ${r.court} ${r.region} ${r.instance}`.trim();
        const expanded = CitationEngine.expandedStatuteSearchIndex(r.related);
        const relIndexed = expanded ? `${r.related}\n${expanded}` : r.related;
        insStmt.run([r.title, catCause, r.keywords, meta, r.holding, relIndexed, r.body, r.id]);
      }
      this.db.exec('PRAGMA user_version = 3;');
      this.db.exec('COMMIT;');
    } catch (err) {
      try {
        this.db.exec('ROLLBACK;');
      } catch (_) {}
      throw err;
    } finally {
      insStmt.finalize();
    }
  }

  clearCache() {
    this.parasCache.clear();
    this.expandedRelCache.clear();
  }

  reload() {
    if (!this.db) return;
    const rows = this.db.all(`
      SELECT id,
             COALESCE(title,'') AS title,
             COALESCE(file_path,'') AS filePath,
             COALESCE(file_name,'') AS fileName,
             COALESCE(kind,'') AS rawKind,
             COALESCE(court,'') AS court,
             COALESCE(case_no,'') AS caseNo,
             COALESCE(cause,'') AS cause,
             COALESCE(judge_date,'') AS judgeDate,
             COALESCE(imported_at, 0) AS importedAt,
             COALESCE(char_count, 0) AS charCount,
             COALESCE(page_count, 0) AS pageCount,
             COALESCE(fingerprint,'') AS fingerprint,
             COALESCE(ref_no,'') AS refNo,
             COALESCE(category,'') AS category,
             COALESCE(sub_category,'') AS subCategory,
             COALESCE(region,'') AS region,
             COALESCE(instance,'') AS instance,
             COALESCE(holding,'') AS holding,
             COALESCE(keywords,'') AS keywords,
             COALESCE(related_index,'') AS relatedIndex,
             COALESCE(pdf_path,'') AS pdfPath,
             COALESCE(is_guiding, 0) AS isGuidingInt,
             COALESCE(entry_date,'') AS entryDate
      FROM docs
      ORDER BY CASE WHEN last_opened IS NOT NULL THEN 0 ELSE 1 END,
               last_opened DESC,
               CASE WHEN COALESCE(entry_date,'') != '' THEN entry_date ELSE COALESCE(ref_no,'') END DESC,
               imported_at DESC
    `);

    const out = [];
    const map = new Map();
    for (const r of rows) {
      const isGuiding = r.isGuidingInt !== 0 || r.title.includes('指导性案例');
      const kind = detectDocKind(
        r.rawKind === '其他' || !r.rawKind ? r.title : r.rawKind,
        Boolean(r.refNo),
        isGuiding
      );
      const doc = enrichDoc({
        id: r.id,
        title: r.title,
        filePath: r.filePath,
        fileName: r.fileName,
        kind,
        court: r.court,
        caseNo: r.caseNo,
        cause: r.cause,
        judgeDate: r.judgeDate,
        importedAt: Number(r.importedAt || 0),
        charCount: Number(r.charCount || 0),
        pageCount: Number(r.pageCount || 0),
        fingerprint: r.fingerprint,
        refNo: r.refNo,
        category: r.category,
        subCategory: r.subCategory,
        region: r.region,
        instance: r.instance,
        holding: r.holding,
        keywords: r.keywords,
        relatedIndex: r.relatedIndex,
        pdfPath: r.pdfPath,
        isGuiding,
        entryDate: r.entryDate,
      });
      out.push(doc);
      map.set(doc.id, doc);
    }

    this.docs = out;
    this.docsByID = map;
    this.loadAnnotations();
  }

  loadAnnotations() {
    if (!this.db) return;
    const rows = this.db.all(`
      SELECT id, doc_id AS docID, para_idx AS paraIdx, loc, len, text, note, kind, color, created_at AS createdAt
      FROM annotations
      ORDER BY created_at DESC
    `);
    this.annotations = rows.map((r) => ({
      id: r.id,
      docID: r.docID,
      paraIdx: Number(r.paraIdx || 0),
      loc: Number(r.loc || 0),
      len: Number(r.len || 0),
      text: r.text || '',
      note: r.note || '',
      kind: r.kind || '高亮',
      color: r.color || '黄色',
      createdAt: Number(r.createdAt || 0),
    }));
  }

  getDoc(id) {
    return this.docsByID.get(id) || null;
  }

  getDocDetail(id) {
    const doc = this.getDoc(id);
    if (!doc) return null;
    return {
      ...doc,
      lawRefs: CaseLibraryParser.extractLawRefs(doc.relatedIndex),
      historyLines: CaseLibraryParser.extractHistoryLines(doc.relatedIndex),
    };
  }

  getParas(docID) {
    if (this.parasCache.has(docID)) {
      return this.parasCache.get(docID);
    }
    if (!this.db) return [];
    const rows = this.db.all(
      'SELECT idx, kind, text, number FROM paras WHERE doc_id=? ORDER BY idx',
      [docID]
    );
    const out = rows.map((r) => ({
      docID,
      idx: Number(r.idx),
      kind: r.kind || ParaKind.BODY,
      text: r.text || '',
      number: Number(r.number || 0),
    }));
    this.parasCache.set(docID, out);
    return out;
  }

  getAnnotations(docID) {
    return this.annotations.filter((a) => a.docID === docID);
  }

  getExpandedRelated(doc) {
    if (this.expandedRelCache.has(doc.id)) {
      return this.expandedRelCache.get(doc.id);
    }
    const exp = `${doc.relatedIndex || ''} ${CitationEngine.expandedStatuteSearchIndex(
      doc.relatedIndex || ''
    )}`.trim();
    this.expandedRelCache.set(doc.id, exp);
    return exp;
  }

  getCategoryCounts() {
    const counts = {};
    for (const f of CaseCategoryFilters) counts[f] = 0;
    for (const d of this.docs) {
      counts['全部'] += 1;
      if (d.isGuiding) counts['指导性'] += 1;
      const rc = d.resolvedCategory;
      if (rc === '执行' || rc === '执行实施') counts['执行'] += 1;
      else if (counts[rc] != null) counts[rc] += 1;
    }
    return counts;
  }

  getAvailableSubCategories(categoryFilter = '全部') {
    const counts = new Map();
    for (const d of this.docs) {
      if (!matchesCategoryFilter(categoryFilter, d)) continue;
      if (d.displayCause) {
        counts.set(d.displayCause, (counts.get(d.displayCause) || 0) + 1);
      }
    }
    return Array.from(counts.entries())
      .map(([name, count]) => ({ name, count }))
      .sort((a, b) => (b.count !== a.count ? b.count - a.count : a.name.localeCompare(b.name, 'zh-Hans')));
  }

  browsedDocs({
    categoryFilter = '全部',
    subCategoryFilter = '',
    sortOrder = 'relevance',
    offset = 0,
    limit = 500,
  } = {}) {
    const normSort = normalizeSortOrder(sortOrder);
    const list = this.docs.filter((doc) => {
      if (!matchesCategoryFilter(categoryFilter, doc)) return false;
      if (subCategoryFilter && doc.displayCause !== subCategoryFilter) return false;
      return true;
    });

    if (normSort === 'entryDateDesc') {
      list.sort((a, b) => {
        if (a.entryDate !== b.entryDate) return b.entryDate.localeCompare(a.entryDate);
        return b.refNo.localeCompare(a.refNo);
      });
    } else if (normSort === 'judgeDateDesc') {
      list.sort((a, b) => {
        if (a.judgeDate !== b.judgeDate) return b.judgeDate.localeCompare(a.judgeDate);
        return b.refNo.localeCompare(a.refNo);
      });
    }

    return {
      total: list.length,
      items: list.slice(offset, offset + limit),
    };
  }

  // MARK: - 案例级多维度检索（一案一卡、多词 AND、连写法条拆解、BM25 权重、短词精确兜底）
  searchCases({
    query = '',
    categoryFilter = '全部',
    subCategoryFilter = '',
    scope = 'all',
    sort = 'relevance',
    limit = 250,
  } = {}) {
    const terms = tokenizeQuery(query);
    if (!terms.length || !this.db) return [];

    const normScope = normalizeSearchScope(scope);
    const normSort = normalizeSortOrder(sort);
    const longTerms = terms.filter((t) => t.length >= 3);
    const shortTerms = terms.filter((t) => t.length < 3);

    const candidates = []; // { docID, rankScore, bodySample }

    if (longTerms.length > 0) {
      const ftsCols = ftsColumnsForScope(normScope);
      const expr = longTerms
        .map((term) => {
          const esc = term.replace(/"/g, '""');
          return ftsCols ? `{${ftsCols}} : "${esc}"` : `"${esc}"`;
        })
        .join(' AND ');

      const sql = `
        SELECT doc_id AS docID,
               -bm25(case_fts, 14.0, 11.0, 10.0, 9.0, 7.0, 6.0, 1.2) AS score,
               snippet(case_fts, 6, '【', '】', '…', 34) AS bodySnip
        FROM case_fts
        WHERE case_fts MATCH ?
        ORDER BY score DESC
        LIMIT 1200
      `;
      const rows = this.db.all(sql, [expr]);
      for (const r of rows) {
        candidates.push({
          docID: r.docID,
          rankScore: Number(r.score || 0),
          bodySample: r.bodySnip || '',
          bodyText: null,
        });
      }
    } else {
      // 纯 1-2 字短词查询（如 "诈骗 从犯"、"自首"、"立功"、"缓刑"）
      // 对元数据内存范围可直接秒筛；对全部字段范围通过单条 SQLite 查询极速扫描 case_fts，避免 5,652 次分段查询
      if (normScope !== 'all') {
        for (const d of this.docs) {
          if (!matchesCategoryFilter(categoryFilter, d)) continue;
          if (subCategoryFilter && d.displayCause !== subCategoryFilter) continue;
          candidates.push({ docID: d.id, rankScore: 1.0, bodySample: '', bodyText: '' });
        }
      } else {
        const whereClauses = shortTerms.map(
          () =>
            `(instr(lower(title), ?) > 0 OR instr(lower(category_cause), ?) > 0 OR instr(lower(keywords), ?) > 0 OR instr(lower(meta_info), ?) > 0 OR instr(lower(holding), ?) > 0 OR instr(lower(related_index), ?) > 0 OR instr(lower(body_text), ?) > 0)`
        );
        const bindParams = [];
        for (const st of shortTerms) {
          const low = st.toLowerCase();
          bindParams.push(low, low, low, low, low, low, low);
        }
        const rows = this.db.all(
          `SELECT doc_id AS docID, body_text AS bodyText FROM case_fts WHERE ${whereClauses.join(' AND ')}`,
          bindParams
        );
        for (const r of rows) {
          candidates.push({
            docID: r.docID,
            rankScore: 1.0,
            bodySample: '',
            bodyText: r.bodyText || '',
          });
        }
      }
    }

    const results = [];
    for (const cand of candidates) {
      const doc = this.docsByID.get(cand.docID);
      if (!doc) continue;
      if (!matchesCategoryFilter(categoryFilter, doc)) continue;
      if (subCategoryFilter && doc.displayCause !== subCategoryFilter) continue;

      let cachedBody = cand.bodyText;
      const loadBody = () => {
        if (cachedBody != null) return cachedBody;
        cachedBody = this.getParas(doc.id)
          .filter((p) => p.kind === ParaKind.BODY)
          .map((p) => p.text)
          .join('\n');
        return cachedBody;
      };

      if (shortTerms.length > 0) {
        const hay = this.scopedText(doc, normScope, loadBody).toLowerCase();
        const allMatched = shortTerms.every((st) => hay.includes(st.toLowerCase()));
        if (!allMatched) continue;
      }

      const { field, snippet, bonus } = this.bestCaseSnippet({
        doc,
        terms,
        scope: normScope,
        ftsBodySnippet: cand.bodySample,
        bodyLoader: shortTerms.length > 0 ? loadBody : null,
      });

      results.push({
        doc,
        matchedField: field,
        snippet,
        targetParaIdx: null,
        score: cand.rankScore + bonus,
      });
    }

    if (normSort === 'relevance') {
      results.sort((a, b) => {
        if (Math.abs(a.score - b.score) > 0.01) return b.score - a.score;
        return b.doc.entryDate.localeCompare(a.doc.entryDate);
      });
    } else if (normSort === 'entryDateDesc') {
      results.sort((a, b) => {
        if (a.doc.entryDate !== b.doc.entryDate) {
          return b.doc.entryDate.localeCompare(a.doc.entryDate);
        }
        return b.score - a.score;
      });
    } else if (normSort === 'judgeDateDesc') {
      results.sort((a, b) => {
        if (a.doc.judgeDate !== b.doc.judgeDate) {
          return b.doc.judgeDate.localeCompare(a.doc.judgeDate);
        }
        return b.score - a.score;
      });
    }

    const sliced = results.slice(0, limit);
    for (const item of sliced) {
      if (item.matchedField === '裁判理由 / 案情') {
        const ps = this.getParas(item.doc.id);
        const hitPara = ps.find(
          (p) =>
            p.kind === ParaKind.BODY &&
            terms.some((t) => p.text.toLowerCase().includes(t.toLowerCase()))
        );
        if (hitPara) item.targetParaIdx = hitPara.idx;
      }
    }
    return sliced;
  }

  scopedText(doc, scope, bodyLoader) {
    const expandedRel = this.getExpandedRelated(doc);
    switch (scope) {
      case 'holding':
        return doc.holding || '';
      case 'causeAndKeywords':
        return `${doc.categoryBadge} ${doc.subCategory} ${doc.cause} ${doc.keywords}`;
      case 'statute':
        return expandedRel;
      case 'titleAndMeta':
        return `${doc.title} ${doc.refNo} ${doc.caseNo} ${doc.court} ${doc.region} ${doc.instance}`;
      case 'all':
      default: {
        const head = `${doc.title} ${doc.categoryBadge} ${doc.subCategory} ${doc.keywords} ${doc.refNo} ${doc.caseNo} ${doc.court} ${doc.holding} ${expandedRel}`;
        return `${head}\n${bodyLoader()}`;
      }
    }
  }

  bestCaseSnippet({ doc, terms, scope, ftsBodySnippet, bodyLoader }) {
    const lowerTerms = terms.map((t) => t.toLowerCase());
    const hasAny = (s) => {
      if (!s) return false;
      const low = s.toLowerCase();
      return lowerTerms.some((t) => low.includes(t));
    };
    const countMatches = (s) => {
      if (!s) return 0;
      const low = s.toLowerCase();
      let c = 0;
      for (const t of lowerTerms) {
        if (low.includes(t)) c += 1;
      }
      return c;
    };

    let bonus = 0;
    const expandedRel = this.getExpandedRelated(doc);
    if (hasAny(doc.title)) bonus += 25 * countMatches(doc.title);
    if (hasAny(doc.displayCause)) bonus += 22 * countMatches(doc.displayCause);
    if (hasAny(doc.keywords)) bonus += 16 * countMatches(doc.keywords);
    if (hasAny(doc.holding)) bonus += 14 * countMatches(doc.holding);
    if (hasAny(expandedRel)) bonus += 12 * countMatches(expandedRel);
    if (hasAny(doc.refNo) || hasAny(doc.caseNo)) bonus += 30;
    if (doc.isGuiding) bonus += 2;

    if ((scope === 'all' || scope === 'holding') && hasAny(doc.holding)) {
      return {
        field: '裁判要旨',
        snippet: highlightSnippet(doc.holding, terms, 96),
        bonus,
      };
    }

    if ((scope === 'all' || scope === 'statute') && hasAny(expandedRel)) {
      const rel = highlightSnippet((doc.relatedIndex || '').replace(/\n+/g, ' · '), terms, 92);
      return {
        field: '关联法条',
        snippet: rel,
        bonus,
      };
    }

    if (
      hasAny(doc.displayCause) ||
      hasAny(doc.keywords) ||
      hasAny(doc.title) ||
      hasAny(doc.caseNo) ||
      hasAny(doc.refNo) ||
      hasAny(doc.court)
    ) {
      const tag = hasAny(doc.displayCause) || hasAny(doc.keywords) ? '案由·关键词' : '标题·案号';
      if (doc.holding) {
        return {
          field: tag,
          snippet: highlightSnippet(doc.holding, terms, 96),
          bonus,
        };
      }
    }

    if (ftsBodySnippet) {
      return {
        field: '裁判理由 / 案情',
        snippet: ftsBodySnippet.replace(/\n+/g, ' '),
        bonus,
      };
    }

    if (bodyLoader) {
      const body = bodyLoader();
      if (hasAny(body)) {
        return {
          field: '裁判理由 / 案情',
          snippet: highlightSnippet(body, terms, 96),
          bonus,
        };
      }
    }

    if (doc.holding) {
      return {
        field: '案例要旨',
        snippet: highlightSnippet(doc.holding, terms, 96),
        bonus,
      };
    }

    return {
      field: '案例命中',
      snippet: doc.subtitle || '',
      bonus,
    };
  }

  // MARK: - 文书导入与移除
  async importFile(filePath) {
    const result = await loadDocumentFile(filePath);
    if (!this.db) throw new Error('数据库未就绪');

    if (result.doc.refNo) {
      const existing = this.docs.find((d) => d.refNo === result.doc.refNo);
      if (existing) return existing;
    }
    const existingFp = this.docs.find(
      (d) => d.fingerprint === result.doc.fingerprint && d.filePath === filePath
    );
    if (existingFp) return existingFp;

    const d = enrichDoc(result.doc);
    const bodyText = result.paras
      .filter((p) => p.kind === ParaKind.BODY)
      .map((p) => p.text)
      .join('\n');
    const expandedLaws = CitationEngine.expandedStatuteSearchIndex(d.relatedIndex || '');
    const relIndexed = expandedLaws ? `${d.relatedIndex}\n${expandedLaws}` : d.relatedIndex || '';

    this.db.exec('BEGIN IMMEDIATE;');
    try {
      this.db.run(
        `INSERT OR REPLACE INTO docs(
          id,title,file_path,file_name,kind,court,case_no,cause,
          judge_date,imported_at,char_count,page_count,fingerprint,open_count,
          ref_no,category,sub_category,region,instance,holding,keywords,related_index,pdf_path,
          is_guiding,entry_date
        ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?,?,?,?,?,?,?,?,?,?)`,
        [
          d.id,
          d.title,
          d.filePath,
          d.fileName,
          d.kind,
          d.court,
          d.caseNo,
          d.cause,
          d.judgeDate,
          d.importedAt,
          d.charCount,
          d.pageCount,
          d.fingerprint,
          d.refNo,
          d.category,
          d.subCategory,
          d.region,
          d.instance,
          d.holding,
          d.keywords,
          d.relatedIndex,
          d.pdfPath,
          d.isGuiding ? 1 : 0,
          d.entryDate,
        ]
      );
      this.db.run('DELETE FROM paras WHERE doc_id=?', [d.id]);
      this.db.run('DELETE FROM para_fts WHERE doc_id=?', [d.id]);
      this.db.run('DELETE FROM case_fts WHERE doc_id=?', [d.id]);

      const insPara = this.db.prepare('INSERT INTO paras(doc_id,idx,kind,text,number) VALUES(?,?,?,?,?)');
      const insParaFts = this.db.prepare('INSERT INTO para_fts(text,doc_id,idx,number) VALUES(?,?,?,?)');
      try {
        for (const p of result.paras) {
          insPara.run([d.id, p.idx, p.kind, p.text, p.number]);
          insParaFts.run([p.text, d.id, p.idx, p.number]);
        }
      } finally {
        insPara.finalize();
        insParaFts.finalize();
      }

      const catCause = `${d.categoryBadge} ${d.subCategory} ${d.cause}`.trim();
      const metaInfo = `${d.refNo} ${d.caseNo} ${d.court} ${d.region} ${d.instance}`.trim();
      this.db.run(
        `INSERT INTO case_fts(title,category_cause,keywords,meta_info,holding,related_index,body_text,doc_id)
         VALUES(?,?,?,?,?,?,?,?)`,
        [d.title, catCause, d.keywords, metaInfo, d.holding, relIndexed, bodyText, d.id]
      );
      this.db.exec('COMMIT;');
    } catch (err) {
      this.db.exec('ROLLBACK;');
      throw err;
    }

    this.parasCache.set(d.id, result.paras);
    this.reload();
    return this.getDoc(d.id) || d;
  }

  async importFolder(folderPath, onProgress = null) {
    if (isCaseLibraryDirectory(folderPath)) {
      const stats = importCaseLibraryTree(this, folderPath, {
        cleanDuplicates: false,
        onProgress,
      });
      return {
        mode: 'caseLibrary',
        ...stats,
      };
    }

    const all = walkFiles(folderPath).filter((f) => {
      const ext = path.extname(f).replace(/^\./, '').toLowerCase();
      return !path.basename(path.dirname(f)).endsWith('_pdf') && SUPPORTED_EXTENSIONS.has(ext);
    });
    let imported = 0;
    let lastDocID = null;
    for (let i = 0; i < all.length; i++) {
      try {
        const doc = await this.importFile(all[i]);
        if (doc) {
          imported += 1;
          lastDocID = doc.id;
        }
      } catch (_) {}
      if (onProgress) onProgress(i + 1, all.length);
    }
    return {
      mode: 'folder',
      total: all.length,
      imported,
      deduplicated: 0,
      lastDocID,
    };
  }

  importPKULawCase(item, splitRawSectionsFn) {
    if (!this.db) throw new Error('数据库未就绪');
    const seed = item.gid ? `pku:${item.gid}` : `pku:${item.caseNumber || ''}#${item.title || ''}`;
    const docID = `pku_${stableCaseID(seed)}`;

    const pkuDir = path.join(this.userDataDir, 'PKULawCases');
    fs.mkdirSync(pkuDir, { recursive: true });
    const safeBase = (item.caseNumber ? `${item.caseNumber}_${item.title}` : item.title || 'pkulaw_case')
      .replace(/[/:\\*?"<>|]/g, '·')
      .slice(0, 90);
    const fileName = `${safeBase}.txt`;
    const filePath = path.join(pkuDir, fileName);
    const fullText = String(item.assembledFullText || '');
    fs.writeFileSync(filePath, fullText, 'utf8');

    const paras = [];
    let idx = 0;
    let bodyNum = 0;
    const addPara = (kind, text) => {
      const t = String(text || '').trim();
      if (!t) return;
      if (kind === ParaKind.BODY) bodyNum += 1;
      paras.push({
        docID,
        idx,
        kind,
        text: t,
        number: kind === ParaKind.BODY ? bodyNum : 0,
      });
      idx += 1;
    };

    if (item.parties) {
      for (const p of String(item.parties).split(/[;；\n]+/)) {
        addPara(ParaKind.META, p);
      }
    }
    if (Array.isArray(item.agents) && item.agents.length) {
      addPara(ParaKind.META, `诉讼代理人：${item.agents.join('；')}`);
    }

    const sections =
      Array.isArray(item.sections) && item.sections.length
        ? item.sections
        : splitRawSectionsFn
        ? splitRawSectionsFn(item.rawFullText || '')
        : [];

    for (const sec of sections) {
      addPara(ParaKind.H2, sec.title);
      for (const line of String(sec.content || '').split('\n')) {
        addPara(ParaKind.BODY, line);
      }
    }

    if (!paras.some((p) => p.kind === ParaKind.BODY) && fullText) {
      for (const line of fullText.split('\n')) {
        addPara(ParaKind.BODY, line);
      }
    }

    if (Array.isArray(item.judges) && item.judges.length) {
      addPara(ParaKind.SIGNATURE, `合议庭 / 审理法官：${item.judges.join('  ')}`);
    }
    if (item.date) {
      addPara(ParaKind.SIGNATURE, item.date);
    }

    const bodyCharCount = paras.reduce(
      (acc, p) => acc + (p.kind === ParaKind.BODY ? p.text.length : 0),
      0
    );
    const charCount = Math.max(bodyCharCount, fullText.length);
    const grades = Array.isArray(item.grades) ? item.grades : [];
    const isGuiding =
      grades.some((g) => g.includes('指导')) || String(item.title || '').includes('指导性案例');
    const resolvedCat = resolveCategory({
      rawCategory: item.category || '',
      caseNo: item.caseNumber || '',
      title: item.title || '',
      subCategory: item.cause || '',
      keywords: grades.join(','),
    });
    const relatedLines = [
      item.refereeBasis || '',
      item.url ? `北大法宝来源：${item.url}` : '',
    ]
      .filter(Boolean)
      .join('\n');
    const kwList = ['北大法宝', ...grades, item.cause || ''].filter(Boolean).join('，');
    const now = Date.now() / 1000;

    const doc = enrichDoc({
      id: docID,
      title: item.title || item.caseNumber || '北大法宝案例',
      filePath,
      fileName,
      kind: detectDocKind(item.docType || item.title || '', false, isGuiding),
      court: item.court || '',
      caseNo: item.caseNumber || '',
      cause: item.cause || '',
      judgeDate: item.date || '',
      importedAt: now,
      charCount,
      pageCount: 0,
      fingerprint: `${seed}#${charCount}`,
      refNo: grades[0] || '北大法宝',
      category: resolvedCat,
      subCategory: item.cause || '',
      region: '',
      instance: item.instance || '',
      holding: item.gist || '',
      keywords: kwList,
      relatedIndex: relatedLines,
      pdfPath: '',
      isGuiding,
      entryDate: item.date || '',
    });

    const bodyText = paras
      .filter((p) => p.kind === ParaKind.BODY)
      .map((p) => p.text)
      .join('\n');
    const expandedLaws = CitationEngine.expandedStatuteSearchIndex(relatedLines);
    const relIndexed = expandedLaws ? `${relatedLines}\n${expandedLaws}` : relatedLines;

    this.db.exec('BEGIN IMMEDIATE;');
    try {
      this.db.run(
        `INSERT OR REPLACE INTO docs(
          id,title,file_path,file_name,kind,court,case_no,cause,
          judge_date,imported_at,last_opened,char_count,page_count,fingerprint,open_count,
          ref_no,category,sub_category,region,instance,holding,keywords,related_index,pdf_path,
          is_guiding,entry_date
        ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?,?,?,?,?,?,?,?,?,?,?)`,
        [
          doc.id,
          doc.title,
          doc.filePath,
          doc.fileName,
          doc.kind,
          doc.court,
          doc.caseNo,
          doc.cause,
          doc.judgeDate,
          now,
          now,
          doc.charCount,
          0,
          doc.fingerprint,
          doc.refNo,
          doc.category,
          doc.subCategory,
          doc.region,
          doc.instance,
          doc.holding,
          doc.keywords,
          doc.relatedIndex,
          doc.pdfPath,
          doc.isGuiding ? 1 : 0,
          doc.entryDate,
        ]
      );
      this.db.run('DELETE FROM paras WHERE doc_id=?', [doc.id]);
      this.db.run('DELETE FROM para_fts WHERE doc_id=?', [doc.id]);
      this.db.run('DELETE FROM case_fts WHERE doc_id=?', [doc.id]);

      const insPara = this.db.prepare('INSERT INTO paras(doc_id,idx,kind,text,number) VALUES(?,?,?,?,?)');
      const insParaFts = this.db.prepare('INSERT INTO para_fts(text,doc_id,idx,number) VALUES(?,?,?,?)');
      try {
        for (const p of paras) {
          insPara.run([doc.id, p.idx, p.kind, p.text, p.number]);
          insParaFts.run([p.text, doc.id, p.idx, p.number]);
        }
      } finally {
        insPara.finalize();
        insParaFts.finalize();
      }

      const catCause = `${doc.categoryBadge} ${doc.subCategory} ${doc.cause}`.trim();
      const metaInfo = `${doc.refNo} ${doc.caseNo} ${doc.court} ${doc.region} ${doc.instance}`.trim();
      this.db.run(
        `INSERT INTO case_fts(title,category_cause,keywords,meta_info,holding,related_index,body_text,doc_id)
         VALUES(?,?,?,?,?,?,?,?)`,
        [doc.title, catCause, doc.keywords, metaInfo, doc.holding, relIndexed, bodyText, doc.id]
      );
      this.db.exec('COMMIT;');
    } catch (err) {
      this.db.exec('ROLLBACK;');
      throw err;
    }

    this.parasCache.set(doc.id, paras);
    this.reload();
    return this.getDoc(doc.id) || doc;
  }

  remove(docID) {
    if (!this.db) return;
    this.db.exec('BEGIN IMMEDIATE;');
    try {
      this.db.run('DELETE FROM docs WHERE id=?', [docID]);
      this.db.run('DELETE FROM paras WHERE doc_id=?', [docID]);
      this.db.run('DELETE FROM para_fts WHERE doc_id=?', [docID]);
      this.db.run('DELETE FROM case_fts WHERE doc_id=?', [docID]);
      this.db.run('DELETE FROM annotations WHERE doc_id=?', [docID]);
      this.db.exec('COMMIT;');
    } catch (err) {
      this.db.exec('ROLLBACK;');
      throw err;
    }
    this.parasCache.delete(docID);
    this.expandedRelCache.delete(docID);
    this.reload();
  }

  touch(docID) {
    if (!this.db) return;
    this.db.run(
      'UPDATE docs SET last_opened=?, open_count=COALESCE(open_count,0)+1 WHERE id=?',
      [Date.now() / 1000, docID]
    );
  }

  // MARK: - 批注 CRUD
  addAnnotation(ann) {
    if (!this.db) return null;
    const id = ann.id || crypto.randomUUID();
    const createdAt = ann.createdAt || Date.now() / 1000;
    const kind = ann.kind || (ann.note ? '批注' : '高亮');
    const color = ann.color || '黄色';
    this.db.run(
      `INSERT OR REPLACE INTO annotations(id,doc_id,para_idx,loc,len,text,note,kind,color,created_at)
       VALUES(?,?,?,?,?,?,?,?,?,?)`,
      [
        id,
        ann.docID,
        Number(ann.paraIdx || 0),
        Number(ann.loc || 0),
        Number(ann.len || 0),
        ann.text || '',
        ann.note || '',
        kind,
        color,
        createdAt,
      ]
    );
    this.loadAnnotations();
    return this.annotations.find((a) => a.id === id) || null;
  }

  updateAnnotation(id, note, color = null) {
    if (!this.db) return;
    const kind = note && String(note).trim() ? '批注' : '高亮';
    if (color) {
      this.db.run('UPDATE annotations SET note=?, kind=?, color=? WHERE id=?', [note || '', kind, color, id]);
    } else {
      this.db.run('UPDATE annotations SET note=?, kind=? WHERE id=?', [note || '', kind, id]);
    }
    this.loadAnnotations();
  }

  updateAnnotationColor(id, color) {
    if (!this.db) return;
    this.db.run('UPDATE annotations SET color=? WHERE id=?', [color, id]);
    this.loadAnnotations();
  }

  deleteAnnotation(id) {
    if (!this.db) return;
    this.db.run('DELETE FROM annotations WHERE id=?', [id]);
    this.loadAnnotations();
  }

  // MARK: - 导出 Markdown
  exportMarkdown(docID, includeAnnotations = true) {
    const doc = this.getDoc(docID);
    if (!doc) throw new Error('案例不存在');

    let md = `# ${doc.title}\n\n`;
    md += `- **案件分类**：${doc.categoryBadge}${doc.displayCause ? ` · ${doc.displayCause}` : ''}${
      doc.isGuiding ? '（指导性案例）' : ''
    }\n`;
    if (doc.refNo) md += `- **入库编号**：${doc.refNo}\n`;
    if (doc.caseNo) md += `- **审理案号**：${doc.caseNo}\n`;
    if (doc.court) md += `- **审理法院**：${doc.court}\n`;
    if (doc.judgeDate) md += `- **裁判日期**：${doc.judgeDate}\n`;
    if (doc.keywords) md += `- **关键词**：${doc.keywords}\n`;
    md += '\n---\n\n';

    const paras = this.getParas(docID);
    const notes = includeAnnotations ? this.getAnnotations(docID) : [];
    const notesByPara = new Map();
    for (const a of notes) {
      if (!notesByPara.has(a.paraIdx)) notesByPara.set(a.paraIdx, []);
      notesByPara.get(a.paraIdx).push(a);
    }

    for (const p of paras) {
      switch (p.kind) {
        case 'h1':
        case 'h2':
          md += `## ${p.text}\n\n`;
          break;
        case 'h3':
          md += `### ${p.text}\n\n`;
          break;
        case 'h4':
          md += `#### ${p.text}\n\n`;
          break;
        default:
          md += `${p.text}\n\n`;
          break;
      }
      const pNotes = notesByPara.get(p.idx) || [];
      for (const a of pNotes) {
        md += `> **批注（第${p.number}段）**：${a.note || a.text}\n\n`;
      }
    }

    const safeFileName = `${doc.title.replace(/[/:\\*?"<>|]/g, '·')}.md`;
    return { markdown: md, suggestedFileName: safeFileName };
  }
}

module.exports = {
  Library,
  tokenizeQuery,
  highlightSnippet,
};
