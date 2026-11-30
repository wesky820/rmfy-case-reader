'use strict';

const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const JSZip = require('jszip');

const { CitationEngine, CiteRenderer, Quoting } = require('../src/citations');
const { CaseLibraryParser } = require('../src/parser');
const { HTMLBuilder } = require('../src/html-builder');
const { Library, tokenizeQuery } = require('../src/store');
const { SettingsStore } = require('../src/settings-store');
const { AI_PRESETS, AIClient, buildChatRequest, parseSSEDelta } = require('../src/ai-client');
const { PKULawClient } = require('../src/pkulaw-mcp');

let tmpUserData = null;
let library = null;

before(() => {
  tmpUserData = fs.mkdtempSync(path.join(os.tmpdir(), 'casereader-win-test-'));
  library = new Library({ userDataDir: tmpUserData });
});

after(() => {
  if (library) library.close();
  if (tmpUserData && fs.existsSync(tmpUserData)) {
    fs.rmSync(tmpUserData, { recursive: true, force: true });
  }
});

test('(a) Seed DB gunzip decompression + FTS5 indexing of all 5,652 cases & 90,958 paragraphs', () => {
  assert.equal(library.docs.length, 5652, 'Should load exactly 5,652 deduplicated cases');

  const paraRow = library.db.get('SELECT count(*) AS n FROM paras');
  assert.equal(Number(paraRow.n), 90958, 'Should contain 90,958 structured paragraphs');

  const ftsRow = library.db.get('SELECT count(*) AS n FROM case_fts');
  assert.equal(Number(ftsRow.n), 5652, 'case_fts FTS5 index should have 5,652 rows');

  const uvRow = library.db.get('PRAGMA user_version');
  assert.equal(Number(Object.values(uvRow)[0]), 3, 'PRAGMA user_version should be upgraded to 3');

  const counts = library.getCategoryCounts();
  assert.equal(counts['全部'], 5652);
  assert.equal(counts['民事'], 2377);
  assert.equal(counts['刑事'], 2161);
  assert.equal(counts['行政'], 628);
  assert.equal(counts['执行'], 411);
  assert.equal(counts['国家赔偿'], 52);
  assert.equal(counts['调解'], 23);
  assert.equal(counts['指导性'], 279);
});

test('(b) Multi-term AND search, fused/split statute search, and 2-char Chinese short-term search', () => {
  // 1. Multi-term AND search: 诈骗 从犯
  const fraudResults = library.searchCases({ query: '诈骗 从犯' });
  assert.ok(fraudResults.length >= 10, `Expected >=10 hits for '诈骗 从犯', got ${fraudResults.length}`);
  const topFraud = fraudResults[0];
  assert.ok(topFraud.doc.title.length > 0);
  assert.ok(topFraud.score > 0);

  // 2. Statute search: 民法典 第465条 & fused 民法典第465条 & Chinese numeral 民法典第四百六十五条
  assert.deepEqual(tokenizeQuery('民法典第465条'), ['民法典', '第465条']);
  assert.deepEqual(tokenizeQuery('刑法第二百六十四条'), ['刑法', '第264条']);

  const statuteSplit = library.searchCases({ query: '民法典 第465条' });
  const statuteFused = library.searchCases({ query: '民法典第465条' });
  const statuteCN = library.searchCases({ query: '民法典第四百六十五条' });
  assert.ok(statuteSplit.length >= 15, `Expected >=15 hits for '民法典 第465条', got ${statuteSplit.length}`);
  assert.equal(statuteSplit.length, statuteFused.length, 'Fused statute query should match split query');
  assert.equal(statuteSplit.length, statuteCN.length, 'Chinese numeral statute query should match Arabic query');

  // 3. 2-char Chinese term search: 自首
  const twoCharResults = library.searchCases({ query: '自首', categoryFilter: '刑事', limit: 50 });
  assert.equal(twoCharResults.length, 50);
  assert.ok(twoCharResults.every((r) => r.doc.resolvedCategory === '刑事'));

  // 4. Scoped & sorted search
  const guidingOnly = library.searchCases({
    query: '合同',
    categoryFilter: '指导性',
    scope: 'holding',
    sort: 'entryDateDesc',
  });
  assert.ok(guidingOnly.length > 0);
  assert.ok(guidingOnly.every((r) => r.doc.isGuiding));
});

test('(c) Chained multi-article statute citation parser inherits law full name', () => {
  const sample = '依照《民法典》第7条、第465条及《刑法》第72条、第291条之二第1款之规定，参照（2024）京01民终1234号判决与法释〔2020〕17号、指导性案例第24号。';
  const cites = CitationEngine.scan(sample);

  const statutes = cites.filter((c) => c.kind === 'statute');
  assert.equal(statutes.length, 4, 'Should emit 4 independent statute citations');

  assert.equal(statutes[0].display, '《民法典》第7条');
  assert.equal(statutes[0].lawFullName, '中华人民共和国民法典');
  assert.equal(statutes[0].canonical, '《中华人民共和国民法典》第7条');

  assert.equal(statutes[1].display, '第465条');
  assert.equal(statutes[1].lawFullName, '中华人民共和国民法典');
  assert.equal(statutes[1].article, 465);
  assert.equal(statutes[1].canonical, '《中华人民共和国民法典》第465条');

  assert.equal(statutes[3].display, '第291条之二第1款');
  assert.equal(statutes[3].lawFullName, '中华人民共和国刑法');
  assert.equal(statutes[3].articleRaw, '291条之二');
  assert.equal(statutes[3].subClause, '第1款');
  assert.equal(statutes[3].canonical, '《中华人民共和国刑法》第291条之二第1款');

  assert.ok(cites.some((c) => c.kind === 'caseRef' && c.caseNo === '（2024）京01民终1234号'));
  assert.ok(cites.some((c) => c.kind === 'docNo' && c.extra === '法释〔2020〕17号'));
  assert.ok(cites.some((c) => c.kind === 'guiding' && c.extra === '指导性案例第24号'));

  const rendered = CiteRenderer.render('适用《民法典》第7条、第465条。');
  assert.equal(rendered.count, 2);
  assert.match(rendered.html, /data-law="中华人民共和国民法典" data-article="465"/);
  assert.match(rendered.html, /<\/span>、<span class="cite cite-statute"/);

  const expanded = CitationEngine.expandedStatuteSearchIndex('《中华人民共和国民法典》第7条、第465条');
  assert.ok(expanded.includes('民法典第465条'));
  assert.ok(expanded.includes('第四百六十五条'));
});

test('(d) HTMLBuilder, CaseLibraryParser, DOCX ingest, annotations & Markdown export', async () => {
  const doc = library.getDocDetail(library.docs[0].id);
  const paras = library.getParas(doc.id);
  assert.ok(paras.length >= 3);

  const built = HTMLBuilder.render(doc, paras);
  assert.ok(built.html.includes('class="reporter-head"'));
  assert.ok(built.html.includes('class="syllabus-box"'));
  assert.ok(built.html.includes('class="pnum"'));
  assert.ok(built.toc.length >= 2);

  // Copy with standard legal citation
  const quote = Quoting.withCitation({ quote: '依法成立的合同受法律保护', doc, paraNumber: 3 });
  assert.ok(quote.includes('人民法院案例库'));
  assert.ok(quote.includes('第3段'));

  // Annotations + Markdown export
  const ann = library.addAnnotation({
    docID: doc.id,
    paraIdx: paras[1].idx,
    loc: 0,
    len: 6,
    text: paras[1].text.slice(0, 6),
    note: '核心裁判规则批注测试',
    color: '绿色',
  });
  assert.ok(ann && ann.id);
  const exported = library.exportMarkdown(doc.id, true);
  assert.ok(exported.markdown.includes(doc.title));
  assert.ok(exported.markdown.includes('核心裁判规则批注测试'));
  library.deleteAnnotation(ann.id);

  // DOCX ingest via JSZip
  const zip = new JSZip();
  zip.file(
    'word/document.xml',
    `<?xml version="1.0" encoding="UTF-8"?>
     <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
       <w:body>
         <w:p><w:r><w:t>上海市第一中级人民法院</w:t></w:r></w:p>
         <w:p><w:r><w:t>民事判决书</w:t></w:r></w:p>
         <w:p><w:r><w:t>（2025）沪01民终9999号</w:t></w:r></w:p>
         <w:p><w:r><w:t>上诉人甲公司因与被上诉人乙公司买卖合同纠纷一案，不服一审判决提起上诉。</w:t></w:r></w:p>
         <w:p><w:r><w:t>本院认为，依照《中华人民共和国民法典》第509条、第577条之规定，当事人应当按照约定全面履行自己的义务。</w:t></w:r></w:p>
         <w:p><w:r><w:t>判决如下：驳回上诉，维持原判。</w:t></w:r></w:p>
       </w:body>
     </w:document>`
  );
  const docxPath = path.join(tmpUserData, 'sample_judgment.docx');
  fs.writeFileSync(docxPath, await zip.generateAsync({ type: 'nodebuffer' }));
  const importedDoc = await library.importFile(docxPath);
  assert.equal(importedDoc.resolvedCategory, '民事');
  assert.equal(importedDoc.caseNo, '（2025）沪01民终9999号');
  assert.equal(library.docs.length, 5653);
  library.remove(importedDoc.id);
  assert.equal(library.docs.length, 5652);

  // CaseLibraryParser TXT parse check
  const parsedTxt = CaseLibraryParser.parse(
    '标题：李某诈骗案\n入库编号：2024-05-1-222-001\n一级分类：刑事\n二级分类：诈骗罪\n法院名称：某市中级人民法院\n案件证号：(2024)京02刑终88号\n裁判要旨：在共同犯罪中起次要作用的系从犯。\n基本案情：被告人李某参与电信网络诈骗。\n裁判结果：判处有期徒刑三年。\n裁判理由：综合全案情节予以从轻处罚。\n关联索引：《中华人民共和国刑法》第266条、第27条'
  );
  assert.equal(parsedTxt.category, '刑事');
  assert.deepEqual(parsedTxt.lawRefs, ['《中华人民共和国刑法》第266条', '《中华人民共和国刑法》第27条']);
});

test('(e) 10 AI presets, PKULaw default-unconfigured privacy & 3-tier assembly, and Windows ICO validity', async () => {
  assert.equal(AI_PRESETS.length, 10, 'Must provide all 10 AI provider presets');
  const ollama = AI_PRESETS.find((p) => p.id === 'ollama');
  assert.equal(ollama.requiresAPIKey, false);

  const claudeReq = buildChatRequest({
    presetId: 'anthropic',
    baseURL: 'https://api.anthropic.com/v1',
    apiKey: 'test-key',
    model: 'claude-sonnet-4-5-20250929',
    turns: [{ role: 'user', content: '测试' }],
  });
  assert.equal(claudeReq.proto, 'anthropicMessages');
  assert.equal(claudeReq.url, 'https://api.anthropic.com/v1/messages');

  const rsnDelta = parseSSEDelta(
    { choices: [{ delta: { reasoning_content: '先分析请求权基础', content: '结论如下（第2段）' } }] },
    'openAIChat'
  );
  assert.equal(rsnDelta.reasoning, '先分析请求权基础');
  assert.equal(rsnDelta.text, '结论如下（第2段）');

  const store = new SettingsStore({ userDataDir: tmpUserData });
  const savedEnvToken = process.env.PKULAW_MCP_TOKEN;
  delete process.env.PKULAW_MCP_TOKEN;
  try {
    const pku = new PKULawClient({ settingsStore: store });
    assert.equal(pku.isConfigured(), false, 'PKULaw must be unconfigured by default');
  } finally {
    if (savedEnvToken !== undefined) process.env.PKULAW_MCP_TOKEN = savedEnvToken;
  }

  // Mock 3-tier PKULaw fallback (Tier 1 403 -> Tier 2 structured sections)
  store.setSecret('pkulaw_token', 'mock-token');
  const mockPku = new PKULawClient({
    settingsStore: store,
    fetchImpl: async (url) => {
      if (String(url).includes('mcp-law-agg')) {
        return {
          ok: false,
          status: 403,
          headers: new Map(),
          text: async () => '900908 forbidden',
        };
      }
      return {
        ok: true,
        status: 200,
        headers: new Map([['Mcp-Session-Id', 'sid-1']]),
        text: async () =>
          JSON.stringify({
            jsonrpc: '2.0',
            id: 1,
            result: {
              structuredContent: {
                total_count: 1,
                items: [
                  {
                    gid: 'pfnl_test_1',
                    title: '甲诉乙合同纠纷案',
                    case_number: '（2024）最高法民终100号',
                    court: '最高人民法院',
                    ascertain: '一审法院查明合同依法成立并生效，双方均已签字盖章确认。',
                    identified: '本院认为，依法成立的合同对当事人具有法律约束力，应当全面履行。',
                    judgment_result: '驳回上诉，维持原判。',
                  },
                ],
              },
            },
          }),
      };
    },
  });
  const ft = await mockPku.fetchFullText({
    gid: 'pfnl_test_1',
    title: '甲诉乙合同纠纷案',
    caseNumber: '（2024）最高法民终100号',
    sections: [],
  });
  assert.equal(ft.errorMessage, null);
  assert.ok(ft.item.hasFullText);
  assert.equal(ft.item.sections.length, 3);

  // Verify assets/icon.png (512x512) & assets/icon.ico (contains 256x256 PNG frame)
  const iconPng = fs.readFileSync(path.resolve(__dirname, '..', 'assets', 'icon.png'));
  assert.equal(iconPng.readUInt32BE(16), 512);
  assert.equal(iconPng.readUInt32BE(20), 512);

  const iconIco = fs.readFileSync(path.resolve(__dirname, '..', 'assets', 'icon.ico'));
  assert.equal(iconIco.readUInt16LE(0), 0);
  assert.equal(iconIco.readUInt16LE(2), 1);
  const icoCount = iconIco.readUInt16LE(4);
  assert.ok(icoCount >= 6);
  let has256Frame = false;
  for (let i = 0; i < icoCount; i++) {
    const w = iconIco.readUInt8(6 + i * 16);
    const h = iconIco.readUInt8(6 + i * 16 + 1);
    if (w === 0 && h === 0) has256Frame = true;
  }
  assert.equal(has256Frame, true, 'icon.ico must include a 256x256 frame (width=0, height=0)');
});
