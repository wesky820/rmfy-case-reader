'use strict';

const { contextBridge, ipcRenderer, webUtils } = require('electron');

if (!process.isMainFrame) {
  // 在未修改的 app-web/reader.html 子 frame 中注入兼容 WKWebView 的 window.webkit.messageHandlers.bridge
  // 确保 reader.js 在顶层 IIFE 执行时即可捕获 host 桥接对象！
  contextBridge.exposeInMainWorld('webkit', {
    messageHandlers: {
      bridge: {
        postMessage(payload) {
          ipcRenderer.send('reader:frame-bridge', {
            frameName: window.name || 'main',
            payload: payload || {},
          });
        },
      },
    },
  });
} else {
  // 主窗口与全局速查悬浮窗安全 IPC API
  const subscribe = (channel, callback) => {
    const handler = (_event, data) => callback(data);
    ipcRenderer.on(channel, handler);
    return () => ipcRenderer.removeListener(channel, handler);
  };

  contextBridge.exposeInMainWorld('caseReaderAPI', {
    platform: process.platform,
    getPathForFile: (file) => {
      try {
        return webUtils && typeof webUtils.getPathForFile === 'function'
          ? webUtils.getPathForFile(file)
          : file && file.path;
      } catch (_) {
        return (file && file.path) || '';
      }
    },

    // 初始化与库浏览/检索
    bootstrap: () => ipcRenderer.invoke('app:bootstrap'),
    browseCases: (params) => ipcRenderer.invoke('library:browse', params),
    searchCases: (params) => ipcRenderer.invoke('library:search', params),
    openDoc: (params) => ipcRenderer.invoke('library:openDoc', params),
    removeDoc: (docID) => ipcRenderer.invoke('library:removeDoc', docID),
    savePosition: (docID, paraIdx) => ipcRenderer.invoke('library:savePosition', { docID, paraIdx }),

    // 引注复制与导出
    copyWithCitation: (params) => ipcRenderer.invoke('library:copyWithCitation', params),
    copyHoldingCitation: (docID) => ipcRenderer.invoke('library:copyHoldingCitation', docID),
    exportMarkdown: (params) => ipcRenderer.invoke('library:exportMarkdown', params),

    // 导入外部文书与案例库目录
    pickAndImportFiles: () => ipcRenderer.invoke('library:pickAndImportFiles'),
    pickAndImportFolder: () => ipcRenderer.invoke('library:pickAndImportFolder'),
    importPaths: (paths) => ipcRenderer.invoke('library:importPaths', paths),

    // 高亮与批注
    addAnnotation: (ann) => ipcRenderer.invoke('annotations:add', ann),
    updateAnnotation: (params) => ipcRenderer.invoke('annotations:update', params),
    deleteAnnotation: (params) => ipcRenderer.invoke('annotations:delete', params),

    // 排版、外观与托盘/热键设置
    setReaderSettings: (partial) => ipcRenderer.invoke('settings:setReader', partial),
    setTraySettings: (partial) => ipcRenderer.invoke('settings:setTray', partial),

    // 10 大预设多服务商 AI 研读
    getAIConfig: () => ipcRenderer.invoke('ai:getConfig'),
    setActiveAIProvider: (presetId) => ipcRenderer.invoke('ai:setActiveProvider', presetId),
    saveAIProviderConfig: (params) => ipcRenderer.invoke('ai:saveProviderConfig', params),
    fetchAIModels: (params) => ipcRenderer.invoke('ai:fetchModels', params),
    testAIConnection: (params) => ipcRenderer.invoke('ai:testConnection', params),
    askAIStream: (params) => ipcRenderer.invoke('ai:askStream', params),
    stopAIStream: () => ipcRenderer.invoke('ai:stopStream'),

    // 北大法宝 MCP（可选扩展）
    getPKUConfig: () => ipcRenderer.invoke('pkulaw:getConfig'),
    savePKUConfig: (params) => ipcRenderer.invoke('pkulaw:saveConfig', params),
    checkPKUStatus: () => ipcRenderer.invoke('pkulaw:checkStatus'),
    lookupPKULawArticle: (params) => ipcRenderer.invoke('pkulaw:lookupLaw', params),
    lookupPKUCase: (params) => ipcRenderer.invoke('pkulaw:lookupCase', params),
    searchPKUUniversal: (params) => ipcRenderer.invoke('pkulaw:searchUniversal', params),
    fetchPKUFullText: (params) => ipcRenderer.invoke('pkulaw:fetchFullText', params),
    importPKUCase: (params) => ipcRenderer.invoke('pkulaw:importCase', params),

    // 系统能力
    copyText: (text) => ipcRenderer.invoke('system:copyText', text),
    openExternal: (url) => ipcRenderer.invoke('system:openExternal', url),
    webSearch: (params) => ipcRenderer.invoke('system:webSearch', params),
    showItemInFolder: (filePath) => ipcRenderer.invoke('system:showItemInFolder', filePath),
    openDataFolder: () => ipcRenderer.invoke('system:openDataFolder'),

    // 速查悬浮窗专用控制
    openQuickSearchWindow: (initialQuery) => ipcRenderer.invoke('quickSearch:show', initialQuery),
    hideQuickSearchWindow: () => ipcRenderer.invoke('quickSearch:hide'),
    openDocFromQuickSearch: (params) => ipcRenderer.invoke('quickSearch:openDocInMain', params),
    quitApp: () => ipcRenderer.invoke('quickSearch:quitApp'),

    // 事件订阅
    onReaderBridge: (cb) => subscribe('reader:bridge-event', cb),
    onAIStreamChunk: (cb) => subscribe('ai:stream-chunk', cb),
    onMenuCommand: (cb) => subscribe('menu:command', cb),
    onSystemThemeChanged: (cb) => subscribe('system:theme-changed', cb),
    onImportProgress: (cb) => subscribe('import:progress', cb),
    onQuickSearchInit: (cb) => subscribe('quickSearch:init', cb),
  });
}
