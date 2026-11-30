'use strict';

/**
 * 人民法院案例库阅读器 —— Electron 主进程
 * 支持 Windows / macOS / Linux 跨平台运行、系统托盘常驻、全局快捷键速查（Alt+Ctrl/Cmd+K）、
 * SQLite FTS5 案例检索、多服务商流式 AI 研读、北大法宝 MCP 三级全文联查与文书导入导出。
 */

const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');
const {
  app,
  BrowserWindow,
  Tray,
  Menu,
  ipcMain,
  dialog,
  clipboard,
  shell,
  globalShortcut,
  nativeTheme,
  nativeImage,
  safeStorage,
} = require('electron');

const { LawTarget } = require('./models');
const { Quoting } = require('./citations');
const { HTMLBuilder } = require('./html-builder');
const { Library, tokenizeQuery } = require('./store');
const { SettingsStore } = require('./settings-store');
const { AIClient } = require('./ai-client');
const { PKULawClient, splitRawJudgmentIntoSections } = require('./pkulaw-mcp');

const IS_HEADLESS_TEST = process.env.CR_HEADLESS_TEST === '1';
const IS_E2E_SCREENSHOT = Boolean(process.env.CR_SCREENSHOT_PATH);

if (process.env.CR_USER_DATA_DIR) {
  app.setPath('userData', process.env.CR_USER_DATA_DIR);
}

app.setName('人民法院案例库阅读器');

let library = null;
let settingsStore = null;
let aiClient = null;
let pkuClient = null;

let mainWindow = null;
let quickWindow = null;
let tray = null;
let isQuitting = false;
let registeredShortcut = null;

function resolveReaderHtmlUrl() {
  const candidates = [
    path.resolve(__dirname, '..', 'app-web', 'reader.html'),
    process.resourcesPath ? path.join(process.resourcesPath, 'Web', 'reader.html') : null,
    path.resolve(__dirname, '..', '..', 'Web', 'reader.html'),
  ].filter(Boolean);

  const found = candidates.find((p) => fs.existsSync(p)) || candidates[0];
  return pathToFileURL(found).toString();
}

function resolveAssetPath(fileName) {
  const candidates = [
    process.resourcesPath ? path.join(process.resourcesPath, 'assets', fileName) : null,
    path.resolve(__dirname, '..', 'assets', fileName),
  ].filter(Boolean);
  return candidates.find((p) => fs.existsSync(p)) || candidates[0];
}

function buildDocRenderBundle(docID, { markTouched = true } = {}) {
  const doc = library.getDocDetail(docID);
  if (!doc) return null;
  if (markTouched) {
    library.touch(docID);
    settingsStore.setLastDocID(docID);
  }
  const paras = library.getParas(docID);
  const built = HTMLBuilder.render(doc, paras);
  const annotations = library.getAnnotations(docID);
  const savedPosition = settingsStore.getDocPosition(docID);
  const hasPdf = Boolean(doc.pdfPath && fs.existsSync(doc.pdfPath));
  const pdfUrl = hasPdf ? pathToFileURL(doc.pdfPath).toString() : '';

  return {
    doc,
    paras,
    html: built.html,
    toc: built.toc,
    citeCount: built.citeCount,
    annotations,
    savedPosition,
    hasPdf,
    pdfUrl,
  };
}

function initServices() {
  const userDataDir = app.getPath('userData');
  settingsStore = new SettingsStore({ userDataDir, safeStorage });
  library = new Library({ userDataDir });
  aiClient = new AIClient({ settingsStore });
  pkuClient = new PKULawClient({ settingsStore });
}

// MARK: - 主阅读器窗口与全局速查悬浮窗
function createMainWindow() {
  const iconPath = resolveAssetPath(process.platform === 'win32' ? 'icon.ico' : 'icon.png');
  const showInitially = !IS_HEADLESS_TEST;

  mainWindow = new BrowserWindow({
    width: 1520,
    height: 940,
    minWidth: 1040,
    minHeight: 680,
    show: false,
    title: '人民法院案例库阅读器',
    icon: fs.existsSync(iconPath) ? iconPath : undefined,
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#131518' : '#f1efeb',
    autoHideMenuBar: false,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      nodeIntegrationInSubFrames: true,
      sandbox: false,
      spellcheck: false,
      paintWhenInitiallyHidden: true,
    },
  });

  mainWindow.loadFile(path.resolve(__dirname, '..', 'renderer', 'index.html'));

  mainWindow.once('ready-to-show', () => {
    if (showInitially && mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
    }
  });

  mainWindow.on('close', (event) => {
    if (isQuitting || IS_HEADLESS_TEST) return;
    const trayCfg = settingsStore ? settingsStore.getTraySettings() : null;
    if (trayCfg && trayCfg.showInTray && trayCfg.minimizeToTrayOnClose) {
      event.preventDefault();
      mainWindow.hide();
    }
  });

  mainWindow.on('closed', () => {
    mainWindow = null;
  });

  return mainWindow;
}

function ensureQuickSearchWindow() {
  if (quickWindow && !quickWindow.isDestroyed()) return quickWindow;
  const iconPath = resolveAssetPath(process.platform === 'win32' ? 'icon.ico' : 'icon.png');

  quickWindow = new BrowserWindow({
    width: 740,
    height: 510,
    minWidth: 620,
    minHeight: 420,
    frame: false,
    resizable: true,
    show: false,
    alwaysOnTop: true,
    skipTaskbar: true,
    title: '案例库全局速查',
    icon: fs.existsSync(iconPath) ? iconPath : undefined,
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#1c1f26' : '#f8f7f4',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false,
      spellcheck: false,
    },
  });

  quickWindow.loadFile(path.resolve(__dirname, '..', 'renderer', 'quick-search.html'));

  quickWindow.on('blur', () => {
    if (!IS_HEADLESS_TEST && quickWindow && !quickWindow.isDestroyed() && quickWindow.isVisible()) {
      quickWindow.hide();
    }
  });

  quickWindow.on('closed', () => {
    quickWindow = null;
  });

  return quickWindow;
}

function showQuickSearchWindow(initialQuery = '') {
  const win = ensureQuickSearchWindow();
  const sendInit = () => {
    if (!win.isDestroyed()) {
      win.webContents.send('quickSearch:init', {
        query: initialQuery || '',
        shortcut: settingsStore.getTraySettings().shortcutPreset,
        readerSettings: settingsStore.getReaderSettings(),
        systemIsDark: nativeTheme.shouldUseDarkColors,
      });
    }
  };

  if (win.webContents.isLoading()) {
    win.webContents.once('did-finish-load', () => {
      if (!IS_HEADLESS_TEST) {
        win.center();
        win.show();
        win.focus();
      }
      sendInit();
    });
  } else {
    if (!IS_HEADLESS_TEST) {
      if (!win.isVisible()) win.center();
      win.show();
      win.focus();
    }
    sendInit();
  }
}

function toggleQuickSearchWindow() {
  if (quickWindow && !quickWindow.isDestroyed() && quickWindow.isVisible()) {
    quickWindow.hide();
  } else {
    showQuickSearchWindow('');
  }
}

function focusMainWindow() {
  if (!mainWindow || mainWindow.isDestroyed()) {
    createMainWindow();
  }
  if (mainWindow.isMinimized()) mainWindow.restore();
  if (!IS_HEADLESS_TEST) {
    mainWindow.show();
    mainWindow.focus();
  }
  return mainWindow;
}

function sendMenuCommand(action, extra = {}) {
  const win = focusMainWindow();
  const dispatch = () => {
    if (!win.isDestroyed()) {
      win.webContents.send('menu:command', { action, ...extra });
    }
  };
  if (win.webContents.isLoading()) {
    win.webContents.once('did-finish-load', dispatch);
  } else {
    dispatch();
  }
}

// MARK: - 系统托盘与跨应用全局快捷键
function updateTray() {
  if (IS_HEADLESS_TEST) return;
  const trayCfg = settingsStore.getTraySettings();
  if (!trayCfg.showInTray) {
    if (tray) {
      tray.destroy();
      tray = null;
    }
    return;
  }

  if (!tray) {
    const trayIconPath = resolveAssetPath(
      process.platform === 'win32' ? 'icon.ico' : 'tray-icon.png'
    );
    let img = fs.existsSync(trayIconPath)
      ? nativeImage.createFromPath(trayIconPath)
      : nativeImage.createEmpty();
    if (process.platform === 'darwin' && !img.isEmpty()) {
      img = img.resize({ width: 18, height: 18 });
    }
    tray = new Tray(img);
    tray.setToolTip('人民法院案例库阅读器（点击速查或唤起主窗口）');
    tray.on('click', () => {
      if (process.platform === 'win32') {
        if (mainWindow && mainWindow.isVisible() && mainWindow.isFocused()) {
          toggleQuickSearchWindow();
        } else {
          focusMainWindow();
        }
      } else {
        toggleQuickSearchWindow();
      }
    });
    tray.on('double-click', () => {
      focusMainWindow();
    });
  }

  const contextMenu = Menu.buildFromTemplate([
    {
      label: '打开全局速查浮窗',
      accelerator: trayCfg.shortcutPreset !== 'none' ? trayCfg.shortcutPreset : undefined,
      click: () => showQuickSearchWindow(''),
    },
    {
      label: '打开主阅读器窗口',
      click: () => focusMainWindow(),
    },
    {
      label: '北大法宝 MCP 全文检索…',
      click: () => sendMenuCommand('openPKU'),
    },
    { type: 'separator' },
    {
      label: '关闭主窗口时最小化到系统托盘',
      type: 'checkbox',
      checked: Boolean(trayCfg.minimizeToTrayOnClose),
      click: (menuItem) => {
        settingsStore.setTraySettings({ minimizeToTrayOnClose: menuItem.checked });
        updateTray();
      },
    },
    {
      label: '设置…',
      click: () => sendMenuCommand('openSettings'),
    },
    { type: 'separator' },
    {
      label: '退出人民法院案例库阅读器',
      click: () => {
        isQuitting = true;
        app.quit();
      },
    },
  ]);

  tray.setContextMenu(contextMenu);
}

function registerConfiguredGlobalShortcut() {
  if (registeredShortcut) {
    try {
      globalShortcut.unregister(registeredShortcut);
    } catch (_) {}
    registeredShortcut = null;
  }
  if (IS_HEADLESS_TEST) return;
  const preset = settingsStore.getTraySettings().shortcutPreset;
  if (!preset || preset === 'none') return;
  try {
    const ok = globalShortcut.register(preset, () => {
      toggleQuickSearchWindow();
    });
    if (ok) registeredShortcut = preset;
  } catch (_) {
    // 若快捷键被其他软件占用则静默降级，不阻塞启动
  }
}

function setupApplicationMenu() {
  const isMac = process.platform === 'darwin';
  const template = [
    ...(isMac
      ? [
          {
            label: app.name,
            submenu: [
              { label: '关于人民法院案例库阅读器', role: 'about' },
              { type: 'separator' },
              {
                label: '偏好设置…',
                accelerator: 'CmdOrCtrl+,',
                click: () => sendMenuCommand('openSettings'),
              },
              { type: 'separator' },
              { role: 'hide', label: '隐藏' },
              { role: 'hideOthers', label: '隐藏其他' },
              { type: 'separator' },
              {
                label: '退出',
                accelerator: 'CmdOrCtrl+Q',
                click: () => {
                  isQuitting = true;
                  app.quit();
                },
              },
            ],
          },
        ]
      : []),
    {
      label: '文件',
      submenu: [
        {
          label: '导入单篇法律文书…',
          accelerator: 'CmdOrCtrl+O',
          click: () => sendMenuCommand('importFiles'),
        },
        {
          label: '导入案例库目录 / 文件夹…',
          accelerator: 'CmdOrCtrl+Shift+O',
          click: () => sendMenuCommand('importFolder'),
        },
        { type: 'separator' },
        {
          label: '导出为 Markdown（含批注）…',
          accelerator: 'CmdOrCtrl+Shift+E',
          click: () => sendMenuCommand('exportMarkdown'),
        },
        {
          label: '打印当前文书…',
          accelerator: 'CmdOrCtrl+P',
          click: () => sendMenuCommand('printDoc'),
        },
        ...(!isMac
          ? [
              { type: 'separator' },
              {
                label: '设置…',
                accelerator: 'CmdOrCtrl+,',
                click: () => sendMenuCommand('openSettings'),
              },
              { type: 'separator' },
              {
                label: '退出',
                accelerator: 'Alt+F4',
                click: () => {
                  isQuitting = true;
                  app.quit();
                },
              },
            ]
          : []),
      ],
    },
    {
      label: '编辑',
      submenu: [
        { role: 'undo', label: '撤销' },
        { role: 'redo', label: '重做' },
        { type: 'separator' },
        { role: 'cut', label: '剪切' },
        { role: 'copy', label: '复制' },
        { role: 'paste', label: '粘贴' },
        { role: 'selectAll', label: '全选' },
      ],
    },
    {
      label: '检索与阅读',
      submenu: [
        {
          label: '跨应用全局速查浮窗',
          accelerator: 'Alt+CmdOrCtrl+K',
          click: () => toggleQuickSearchWindow(),
        },
        {
          label: '聚焦全库案例检索',
          accelerator: 'CmdOrCtrl+Shift+F',
          click: () => sendMenuCommand('focusLibrarySearch'),
        },
        {
          label: '北大法宝 MCP 全文检索与精读…',
          accelerator: 'CmdOrCtrl+Shift+P',
          click: () => sendMenuCommand('openPKU'),
        },
        { type: 'separator' },
        {
          label: '在当前案例内查找',
          accelerator: 'CmdOrCtrl+F',
          click: () => sendMenuCommand('openFindBar'),
        },
        {
          label: '查找下一个',
          accelerator: 'CmdOrCtrl+G',
          click: () => sendMenuCommand('findNext'),
        },
        {
          label: '查找上一个',
          accelerator: 'CmdOrCtrl+Shift+G',
          click: () => sendMenuCommand('findPrev'),
        },
        { type: 'separator' },
        {
          label: '切换左侧案例导航栏',
          accelerator: 'CmdOrCtrl+B',
          click: () => sendMenuCommand('toggleSidebar'),
        },
        {
          label: '切换右侧导读检查器',
          accelerator: 'CmdOrCtrl+Alt+I',
          click: () => sendMenuCommand('toggleInspector'),
        },
        {
          label: '切换双栏同案对照阅读',
          accelerator: 'CmdOrCtrl+\\',
          click: () => sendMenuCommand('toggleCompare'),
        },
        { type: 'separator' },
        {
          label: '放大正文字号',
          accelerator: 'CmdOrCtrl+=',
          click: () => sendMenuCommand('fontSizeDelta', { delta: 1 }),
        },
        {
          label: '缩小正文字号',
          accelerator: 'CmdOrCtrl+-',
          click: () => sendMenuCommand('fontSizeDelta', { delta: -1 }),
        },
      ],
    },
    {
      label: '窗口',
      submenu: [
        { role: 'minimize', label: '最小化' },
        { role: 'togglefullscreen', label: '切换全屏' },
        { role: 'toggleDevTools', label: '开发者工具' },
      ],
    },
  ];

  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

// MARK: - IPC 注册
function registerIPCHandlers() {
  // 子 frame (reader.js) 桥接转发至所属窗口的主 frame
  ipcMain.on('reader:frame-bridge', (event, msg) => {
    if (!event.sender.isDestroyed()) {
      event.sender.send('reader:bridge-event', msg);
    }
  });

  ipcMain.handle('app:bootstrap', () => {
    let initialDocID = settingsStore.getLastDocID();
    if (!initialDocID || !library.getDoc(initialDocID)) {
      initialDocID = library.docs[0] ? library.docs[0].id : null;
    }
    const initialDocPayload = initialDocID
      ? buildDocRenderBundle(initialDocID, { markTouched: false })
      : null;

    return {
      totalDocs: library.docs.length,
      categoryCounts: library.getCategoryCounts(),
      subCategories: library.getAvailableSubCategories('全部').slice(0, 80),
      browsed: library.browsedDocs({ categoryFilter: '全部', offset: 0, limit: 300 }),
      initialDocPayload,
      readerSettings: settingsStore.getReaderSettings(),
      traySettings: settingsStore.getTraySettings(),
      aiConfig: aiClient.getFullConfigSnapshot(),
      pkuConfig: pkuClient.getConfigSnapshot(),
      systemIsDark: nativeTheme.shouldUseDarkColors,
      platform: process.platform,
      readerHtmlUrl: resolveReaderHtmlUrl(),
    };
  });

  ipcMain.handle('library:browse', (_e, params = {}) => {
    const categoryFilter = params.categoryFilter || '全部';
    const subCategoryFilter = params.subCategoryFilter || '';
    const sortOrder = params.sortOrder || 'relevance';
    const offset = Number(params.offset || 0);
    const limit = Number(params.limit || 300);
    return {
      ...library.browsedDocs({ categoryFilter, subCategoryFilter, sortOrder, offset, limit }),
      categoryCounts: library.getCategoryCounts(),
      subCategories: library.getAvailableSubCategories(categoryFilter).slice(0, 80),
    };
  });

  ipcMain.handle('library:search', (_e, params = {}) => {
    const query = String(params.query || '');
    const results = library.searchCases({
      query,
      categoryFilter: params.categoryFilter || '全部',
      subCategoryFilter: params.subCategoryFilter || '',
      scope: params.scope || 'all',
      sort: params.sort || 'relevance',
      limit: Number(params.limit || 300),
    });
    return {
      results,
      tokens: tokenizeQuery(query),
      subCategories: library
        .getAvailableSubCategories(params.categoryFilter || '全部')
        .slice(0, 80),
    };
  });

  ipcMain.handle('library:openDoc', (_e, params = {}) => {
    const docID = typeof params === 'string' ? params : params.docID;
    if (!docID) return null;
    return buildDocRenderBundle(docID, { markTouched: params.markTouched !== false });
  });

  ipcMain.handle('library:removeDoc', (_e, docID) => {
    library.remove(docID);
    return {
      ok: true,
      totalDocs: library.docs.length,
      categoryCounts: library.getCategoryCounts(),
    };
  });

  ipcMain.handle('library:savePosition', (_e, { docID, paraIdx }) => {
    settingsStore.setDocPosition(docID, paraIdx);
    return { ok: true };
  });

  ipcMain.handle('library:copyWithCitation', (_e, { docID, quote, paraIdx }) => {
    const doc = library.getDoc(docID);
    const paras = docID ? library.getParas(docID) : [];
    const para = paras.find((p) => p.idx === Number(paraIdx || 0));
    const paraNumber = para ? para.number : 0;
    const text = Quoting.withCitation({ quote, doc, paraNumber });
    clipboard.writeText(text);
    return { text };
  });

  ipcMain.handle('library:copyHoldingCitation', (_e, docID) => {
    const doc = library.getDoc(docID);
    if (!doc) return { text: '' };
    const body = doc.holding ? doc.holding.replace(/\n+/g, '') : doc.title;
    const cite = doc.refNo
      ? `【裁判要旨】${body}（参见人民法院案例库：《${doc.title}》，入库编号：${doc.refNo}${
          doc.caseNo ? `，${doc.caseNo}` : ''
        }）`
      : `“${body}”（见${doc.court || ''}${doc.caseNo || doc.title}）`;
    clipboard.writeText(cite);
    return { text: cite };
  });

  ipcMain.handle('library:exportMarkdown', async (event, { docID, saveDialog = true, destPath = '' } = {}) => {
    const { markdown, suggestedFileName } = library.exportMarkdown(docID, true);
    if (destPath) {
      fs.writeFileSync(destPath, markdown, 'utf8');
      return { saved: true, filePath: destPath, markdown };
    }
    if (!saveDialog || IS_HEADLESS_TEST) {
      return { saved: false, suggestedFileName, markdown };
    }
    const win = BrowserWindow.fromWebContents(event.sender) || mainWindow;
    const { canceled, filePath } = await dialog.showSaveDialog(win, {
      title: '导出为 Markdown（含案例信息与批注）',
      defaultPath: suggestedFileName,
      filters: [{ name: 'Markdown 笔记', extensions: ['md'] }],
    });
    if (canceled || !filePath) {
      return { saved: false, markdown };
    }
    fs.writeFileSync(filePath, markdown, 'utf8');
    return { saved: true, filePath, fileName: path.basename(filePath), markdown };
  });

  ipcMain.handle('library:pickAndImportFiles', async (event) => {
    const win = BrowserWindow.fromWebContents(event.sender) || mainWindow;
    const { canceled, filePaths } = await dialog.showOpenDialog(win, {
      title: '选择要导入的法律文书（PDF / DOCX / TXT / MD / RTF）',
      properties: ['openFile', 'multiSelections'],
      filters: [
        {
          name: '法律文书',
          extensions: ['pdf', 'docx', 'doc', 'txt', 'md', 'markdown', 'rtf'],
        },
      ],
    });
    if (canceled || !filePaths.length) return { canceled: true, imported: 0 };

    let imported = 0;
    let lastDocID = null;
    const errors = [];
    for (let i = 0; i < filePaths.length; i++) {
      event.sender.send('import:progress', {
        status: `正在解析 ${i + 1}/${filePaths.length}：${path.basename(filePaths[i])}…`,
      });
      try {
        const doc = await library.importFile(filePaths[i]);
        if (doc) {
          imported += 1;
          lastDocID = doc.id;
        }
      } catch (err) {
        errors.push(`${path.basename(filePaths[i])}：${err.message}`);
      }
    }
    event.sender.send('import:progress', { status: '' });
    return {
      canceled: false,
      imported,
      lastDocID,
      errors,
      totalDocs: library.docs.length,
      categoryCounts: library.getCategoryCounts(),
    };
  });

  ipcMain.handle('library:pickAndImportFolder', async (event) => {
    const win = BrowserWindow.fromWebContents(event.sender) || mainWindow;
    const { canceled, filePaths } = await dialog.showOpenDialog(win, {
      title: '选择人民法院案例库目录（含 law2.db 或分类文件夹）或文书目录',
      properties: ['openDirectory'],
    });
    if (canceled || !filePaths.length) return { canceled: true, imported: 0 };

    const folderPath = filePaths[0];
    event.sender.send('import:progress', { status: '正在扫描并同步目录…' });
    const stats = await library.importFolder(folderPath, (done, total) => {
      if (!event.sender.isDestroyed()) {
        event.sender.send('import:progress', { status: `正在入库 ${done}/${total}…` });
      }
    });
    if (!event.sender.isDestroyed()) {
      event.sender.send('import:progress', { status: '' });
    }
    return {
      canceled: false,
      ...stats,
      totalDocs: library.docs.length,
      categoryCounts: library.getCategoryCounts(),
    };
  });

  ipcMain.handle('library:importPaths', async (event, rawPaths = []) => {
    let imported = 0;
    let lastDocID = null;
    const errors = [];
    for (const p of rawPaths) {
      if (!p || !fs.existsSync(p)) continue;
      const st = fs.statSync(p);
      if (st.isDirectory()) {
        const res = await library.importFolder(p, (done, total) => {
          if (!event.sender.isDestroyed()) {
            event.sender.send('import:progress', { status: `正在入库 ${done}/${total}…` });
          }
        });
        imported += Number(res.imported || 0);
        if (res.lastDocID) lastDocID = res.lastDocID;
      } else if (st.isFile()) {
        try {
          const doc = await library.importFile(p);
          if (doc) {
            imported += 1;
            lastDocID = doc.id;
          }
        } catch (err) {
          errors.push(`${path.basename(p)}：${err.message}`);
        }
      }
    }
    if (!event.sender.isDestroyed()) {
      event.sender.send('import:progress', { status: '' });
    }
    return {
      imported,
      lastDocID,
      errors,
      totalDocs: library.docs.length,
      categoryCounts: library.getCategoryCounts(),
    };
  });

  // 批注
  ipcMain.handle('annotations:add', (_e, ann) => {
    const created = library.addAnnotation(ann);
    return {
      created,
      annotations: library.getAnnotations(ann.docID),
    };
  });

  ipcMain.handle('annotations:update', (_e, { id, docID, note, color }) => {
    library.updateAnnotation(id, note, color);
    return {
      annotations: docID ? library.getAnnotations(docID) : [],
    };
  });

  ipcMain.handle('annotations:delete', (_e, { id, docID }) => {
    library.deleteAnnotation(id);
    return {
      annotations: docID ? library.getAnnotations(docID) : [],
    };
  });

  // 设置
  ipcMain.handle('settings:setReader', (_e, partial) => {
    const readerSettings = settingsStore.setReaderSettings(partial);
    if (readerSettings.theme === 'dark') nativeTheme.themeSource = 'dark';
    else if (readerSettings.theme === 'light' || readerSettings.theme === 'sepia') {
      nativeTheme.themeSource = 'light';
    } else {
      nativeTheme.themeSource = 'system';
    }
    return {
      readerSettings,
      systemIsDark: nativeTheme.shouldUseDarkColors,
    };
  });

  ipcMain.handle('settings:setTray', (_e, partial) => {
    const traySettings = settingsStore.setTraySettings(partial);
    updateTray();
    registerConfiguredGlobalShortcut();
    return { traySettings };
  });

  // AI
  ipcMain.handle('ai:getConfig', () => aiClient.getFullConfigSnapshot());
  ipcMain.handle('ai:setActiveProvider', (_e, presetId) => aiClient.setActiveProviderId(presetId));
  ipcMain.handle('ai:saveProviderConfig', (_e, { presetId, baseURL, apiKey, model }) =>
    aiClient.saveProviderConfig(presetId, { baseURL, apiKey, model })
  );
  ipcMain.handle('ai:fetchModels', async (_e, params) => {
    const models = await aiClient.fetchAvailableModels(params || {});
    return { models };
  });
  ipcMain.handle('ai:testConnection', async (_e, params) => {
    try {
      const message = await aiClient.testConnection(params || {});
      return { ok: true, message };
    } catch (err) {
      return { ok: false, message: `连接失败：${err.message}` };
    }
  });
  ipcMain.handle('ai:stopStream', () => {
    aiClient.stopStreaming();
    return { ok: true };
  });
  ipcMain.handle(
    'ai:askStream',
    async (event, { reqId, docID, question, priorTurns = [], focusedPara = null, selection = '' }) => {
      const doc = docID ? library.getDoc(docID) : null;
      const paras = docID ? library.getParas(docID) : [];
      try {
        const finalRes = await aiClient.streamAsk({
          question,
          priorTurns,
          doc,
          paras,
          focusedPara,
          selection,
          onChunk: (chunk) => {
            if (!event.sender.isDestroyed()) {
              event.sender.send('ai:stream-chunk', { reqId, ...chunk });
            }
          },
        });
        return { ok: true, ...finalRes };
      } catch (err) {
        if (!event.sender.isDestroyed()) {
          event.sender.send('ai:stream-chunk', {
            reqId,
            error: err.message || '请求失败',
            pending: false,
          });
        }
        return { ok: false, error: err.message || '请求失败' };
      }
    }
  );

  // 北大法宝 MCP
  ipcMain.handle('pkulaw:getConfig', () => pkuClient.getConfigSnapshot());
  ipcMain.handle('pkulaw:saveConfig', (_e, cfg) => pkuClient.saveConfig(cfg || {}));
  ipcMain.handle('pkulaw:checkStatus', async () => ({
    status: await pkuClient.checkAccountStatus(),
  }));
  ipcMain.handle('pkulaw:lookupLaw', (_e, { law, article }) =>
    pkuClient.lookupLawArticle(law, article)
  );
  ipcMain.handle('pkulaw:lookupCase', (_e, { caseNo }) => pkuClient.lookupCase(caseNo));
  ipcMain.handle('pkulaw:searchUniversal', (_e, { query }) =>
    pkuClient.searchCasesUniversal(query)
  );
  ipcMain.handle('pkulaw:fetchFullText', (_e, { item }) => pkuClient.fetchFullText(item));
  ipcMain.handle('pkulaw:importCase', async (_e, { item = null, caseNo = '', gid = '' } = {}) => {
    let targetItem = item;
    if (!targetItem && caseNo) {
      const resp = await pkuClient.searchCasesUniversal(caseNo);
      targetItem =
        resp.items.find((x) => gid && x.gid === gid) || resp.items[0] || null;
      if (!targetItem) {
        throw new Error(resp.errorMessage || '未在北大法宝检索到该案号正文');
      }
    }
    if (!targetItem) throw new Error('缺少待导入的北大法宝文书数据');
    const full = await pkuClient.fetchFullText(targetItem);
    const doc = library.importPKULawCase(full.item, splitRawJudgmentIntoSections);
    return {
      doc,
      totalDocs: library.docs.length,
      categoryCounts: library.getCategoryCounts(),
    };
  });

  // 系统辅助
  ipcMain.handle('system:copyText', (_e, text) => {
    clipboard.writeText(String(text || ''));
    return { ok: true };
  });

  ipcMain.handle('system:openExternal', async (_e, rawUrl) => {
    const u = String(rawUrl || '').trim();
    if (/^https?:\/\//i.test(u)) {
      await shell.openExternal(u);
      return { ok: true };
    }
    return { ok: false };
  });

  ipcMain.handle('system:webSearch', async (_e, { query = '', kind = '', law = '' } = {}) => {
    let targetUrl;
    if (kind === 'caseRef' || kind === 'guiding') {
      targetUrl = LawTarget.wenshu(query);
    } else if (kind === 'statute' || kind === 'lawRef') {
      const name = String(query).split('》')[0].replace(/《/g, '') || law;
      targetUrl = LawTarget.flkSearch(name || law);
    } else {
      targetUrl = `https://www.bing.com/search?q=${encodeURIComponent(query)}`;
    }
    await shell.openExternal(targetUrl);
    return { ok: true, url: targetUrl };
  });

  ipcMain.handle('system:showItemInFolder', (_e, filePath) => {
    if (filePath && fs.existsSync(filePath)) {
      shell.showItemInFolder(filePath);
      return { ok: true };
    }
    return { ok: false };
  });

  ipcMain.handle('system:openDataFolder', async () => {
    await shell.openPath(app.getPath('userData'));
    return { ok: true };
  });

  // 全局速查浮窗动作
  ipcMain.handle('quickSearch:show', (_e, initialQuery = '') => {
    showQuickSearchWindow(initialQuery);
    return { ok: true };
  });

  ipcMain.handle('quickSearch:hide', () => {
    if (quickWindow && !quickWindow.isDestroyed()) quickWindow.hide();
    return { ok: true };
  });

  ipcMain.handle(
    'quickSearch:openDocInMain',
    (_e, { docID, targetParaIdx = null, highlightQuery = '' } = {}) => {
      if (quickWindow && !quickWindow.isDestroyed()) quickWindow.hide();
      sendMenuCommand('openDoc', { docID, targetParaIdx, highlightQuery });
      return { ok: true };
    }
  );

  ipcMain.handle('quickSearch:quitApp', () => {
    isQuitting = true;
    app.quit();
    return { ok: true };
  });
}

// MARK: - 单实例锁与生命周期
const gotSingleInstanceLock = IS_HEADLESS_TEST ? true : app.requestSingleInstanceLock();
if (!gotSingleInstanceLock) {
  app.quit();
} else {
  app.on('second-instance', (_event, argv) => {
    focusMainWindow();
    const docArgs = argv
      .slice(1)
      .filter((a) => !a.startsWith('-') && fs.existsSync(a) && path.extname(a));
    if (docArgs.length && mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.webContents.send('menu:command', { action: 'importPaths', paths: docArgs });
    }
  });

  app.whenReady().then(() => {
    initServices();

    const savedTheme = settingsStore.getReaderSettings().theme;
    if (savedTheme === 'dark') nativeTheme.themeSource = 'dark';
    else if (savedTheme === 'light' || savedTheme === 'sepia') nativeTheme.themeSource = 'light';
    else nativeTheme.themeSource = 'system';

    nativeTheme.on('updated', () => {
      const payload = { systemIsDark: nativeTheme.shouldUseDarkColors };
      if (mainWindow && !mainWindow.isDestroyed()) {
        mainWindow.webContents.send('system:theme-changed', payload);
      }
      if (quickWindow && !quickWindow.isDestroyed()) {
        quickWindow.webContents.send('system:theme-changed', payload);
      }
    });

    registerIPCHandlers();
    setupApplicationMenu();
    createMainWindow();
    updateTray();
    registerConfiguredGlobalShortcut();

    // 若指定了截图输出环境变量（用于本地自动化视觉验收），渲染完成后自动截取高清窗口 PNG 并退出
    if (IS_E2E_SCREENSHOT && mainWindow) {
      mainWindow.webContents.on('did-finish-load', () => {
        setTimeout(async () => {
          try {
            if (!mainWindow || mainWindow.isDestroyed()) return;
            await mainWindow.webContents.executeJavaScript(`
              (async () => {
                const start = Date.now();
                while ((!window.__CR_APP_STATE__ || !window.__CR_APP_STATE__.readyForTest) && Date.now() - start < 9000) {
                  await new Promise(r => setTimeout(r, 100));
                }
                const input = document.getElementById('case-search-input');
                if (input) {
                  input.value = '民法典 第465条';
                  input.dispatchEvent(new Event('input', { bubbles: true }));
                }
                await new Promise(r => setTimeout(r, 500));
                const firstCard = document.querySelector('#case-list .case-card');
                if (firstCard) firstCard.click();
                await new Promise(r => setTimeout(r, 450));
                const frame = document.getElementById('reader-frame');
                const fdoc = frame && frame.contentDocument;
                const bodyParas = fdoc ? Array.from(fdoc.querySelectorAll('p.para:not(.syllabus-para)')) : [];
                const targetP = bodyParas[0];
                if (targetP && frame.contentWindow && frame.contentWindow.CR) {
                  const pIdx = Number(targetP.dataset.idx || 1);
                  const txt = targetP.textContent.replace(/^[0-9]+\\s*/, '').slice(0, 16);
                  frame.contentWindow.CR.setAnnotations([{
                    id: 'demo_ss_1',
                    paraIdx: pIdx,
                    loc: 0,
                    len: Math.max(6, txt.length),
                    text: txt,
                    note: '核心裁判规则与《民法典》第465条合同相对性边界研读批注。',
                    color: '黄色',
                    kind: 'note',
                  }]);
                  frame.contentWindow.scrollTo(0, 0);
                  frame.contentWindow.CR.layoutMargin();
                }
                await new Promise(r => setTimeout(r, 350));
              })();
            `);
            const image = await mainWindow.webContents.capturePage();
            fs.mkdirSync(path.dirname(process.env.CR_SCREENSHOT_PATH), { recursive: true });
            fs.writeFileSync(process.env.CR_SCREENSHOT_PATH, image.toPNG());
            isQuitting = true;
            app.quit();
          } catch (err) {
            console.error('[screenshot] failed:', err);
            isQuitting = true;
            app.exit(1);
          }
        }, 300);
      });
    }

    // Headless E2E 验证钩子：当 CR_HEADLESS_SMOKE=1 时执行主渲染器 + 子 frame CR.setDoc 完整往返断言
    if (process.env.CR_HEADLESS_SMOKE === '1' && mainWindow) {
      mainWindow.webContents.on('did-finish-load', () => {
        setTimeout(async () => {
          try {
            const probe = await mainWindow.webContents.executeJavaScript(`
              (async () => {
                const start = Date.now();
                while ((!window.__CR_APP_STATE__ || !window.__CR_APP_STATE__.readyForTest) && Date.now() - start < 8000) {
                  await new Promise(r => setTimeout(r, 100));
                }
                const st = window.__CR_APP_STATE__ || {};
                const frame = document.getElementById('reader-frame');
                const frameDoc = frame && frame.contentDocument;
                const paraCount = frameDoc ? frameDoc.querySelectorAll('p.para').length : 0;
                const citeCount = frameDoc ? frameDoc.querySelectorAll('.cite').length : 0;
                const hasBridge = Boolean(frame && frame.contentWindow && frame.contentWindow.webkit && frame.contentWindow.webkit.messageHandlers && frame.contentWindow.webkit.messageHandlers.bridge);
                const searchRes = await window.caseReaderAPI.searchCases({ query: '民法典 第465条', limit: 50 });
                const findHits = frame && frame.contentWindow && frame.contentWindow.CR
                  ? frame.contentWindow.CR.findInDoc('法院')
                  : 0;
                if (frame && frame.contentWindow && frame.contentWindow.CR) {
                  frame.contentWindow.CR.setAnnotations([{
                    id: 'e2e_note_1',
                    paraIdx: 1,
                    loc: 0,
                    len: 6,
                    text: '测试边注原文',
                    note: '右侧边注免隐藏侧栏对齐验证',
                    color: '黄色',
                    kind: 'note',
                  }]);
                }
                const marginCardCount = frameDoc ? frameDoc.querySelectorAll('#margin .note-card').length : 0;
                const bothSidebarsVisible =
                  !document.getElementById('sidebar').classList.contains('hidden') &&
                  !document.getElementById('inspector').classList.contains('hidden');
                return {
                  ready: Boolean(st.readyForTest),
                  totalDocs: st.totalDocs || 0,
                  currentDocTitle: st.currentDocTitle || '',
                  paraCount,
                  citeCount,
                  hasBridge,
                  statuteHits: (searchRes && searchRes.results ? searchRes.results.length : 0),
                  findHits,
                  marginCardCount,
                  bothSidebarsVisible,
                };
              })();
            `);
            console.log('CR_HEADLESS_RESULT:' + JSON.stringify(probe));
            isQuitting = true;
            app.exit(probe && probe.ready && probe.totalDocs >= 5652 && probe.paraCount > 0 && probe.hasBridge ? 0 : 1);
          } catch (err) {
            console.error('CR_HEADLESS_ERROR:', err);
            isQuitting = true;
            app.exit(1);
          }
        }, 400);
      });
    }
  });

  app.on('activate', () => {
    focusMainWindow();
  });

  app.on('window-all-closed', () => {
    const trayCfg = settingsStore ? settingsStore.getTraySettings() : null;
    if (IS_HEADLESS_TEST || !(trayCfg && trayCfg.showInTray && trayCfg.minimizeToTrayOnClose)) {
      app.quit();
    }
  });

  app.on('will-quit', () => {
    globalShortcut.unregisterAll();
    if (library) library.close();
  });
}
