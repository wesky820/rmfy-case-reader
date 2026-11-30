'use strict';

/**
 * 本地偏好设置与安全密钥存储
 * 在 Electron 环境优先使用系统级加密（Windows DPAPI / macOS Keychain via safeStorage），
 * 绝不扫描任何外部目录或第三方工具配置文件。
 */

const fs = require('fs');
const path = require('path');

const DEFAULT_READER_SETTINGS = Object.freeze({
  font: 'songti', // songti / pingfang / kaiti / fangsong / heiti
  size: 17,
  leading: 1.92,
  width: 38,
  theme: 'system', // system / light / sepia / dark
  numbers: true,
  indent: 2,
});

const DEFAULT_TRAY_SETTINGS = Object.freeze({
  showInTray: true,
  minimizeToTrayOnClose: true,
  shortcutPreset: 'Alt+CommandOrControl+K', // or 'Control+CommandOrControl+L' | 'CommandOrControl+Shift+Space' | 'none'
});

class SettingsStore {
  constructor({ userDataDir, safeStorage = null } = {}) {
    if (!userDataDir) throw new Error('SettingsStore requires userDataDir');
    this.userDataDir = userDataDir;
    fs.mkdirSync(this.userDataDir, { recursive: true });
    this.settingsPath = path.join(this.userDataDir, 'settings.json');
    this.secretsPath = path.join(this.userDataDir, 'credentials.json');
    this.safeStorage = safeStorage;

    this.data = this._loadJSON(this.settingsPath, {
      reader: { ...DEFAULT_READER_SETTINGS },
      tray: { ...DEFAULT_TRAY_SETTINGS },
      lastDocID: null,
      positions: {},
      ai: {
        provider: 'openai',
        providers: {},
      },
      pkulaw: {
        aggURL: '',
        caseURL: '',
        semanticCaseURL: '',
        lawURL: '',
      },
    });
    this.secrets = this._loadJSON(this.secretsPath, {});
  }

  _loadJSON(filePath, fallback) {
    try {
      if (fs.existsSync(filePath)) {
        const parsed = JSON.parse(fs.readFileSync(filePath, 'utf8'));
        if (parsed && typeof parsed === 'object') {
          return { ...fallback, ...parsed };
        }
      }
    } catch (_) {}
    return JSON.parse(JSON.stringify(fallback));
  }

  _saveSettings() {
    const tmp = `${this.settingsPath}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(this.data, null, 2), 'utf8');
    fs.renameSync(tmp, this.settingsPath);
  }

  _saveSecrets() {
    const tmp = `${this.secretsPath}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(this.secrets, null, 2), { encoding: 'utf8', mode: 0o600 });
    fs.renameSync(tmp, this.secretsPath);
  }

  canEncrypt() {
    try {
      return Boolean(
        this.safeStorage &&
          typeof this.safeStorage.isEncryptionAvailable === 'function' &&
          this.safeStorage.isEncryptionAvailable()
      );
    } catch (_) {
      return false;
    }
  }

  setSecret(account, plainValue) {
    const val = String(plainValue || '').trim();
    if (!val) {
      delete this.secrets[account];
      this._saveSecrets();
      return;
    }
    if (this.canEncrypt()) {
      const encBuf = this.safeStorage.encryptString(val);
      this.secrets[account] = { enc: true, data: encBuf.toString('base64') };
    } else {
      this.secrets[account] = { enc: false, data: Buffer.from(val, 'utf8').toString('base64') };
    }
    this._saveSecrets();
  }

  getSecret(account) {
    const entry = this.secrets[account];
    if (!entry || !entry.data) return '';
    try {
      if (entry.enc) {
        if (!this.canEncrypt()) return '';
        return this.safeStorage.decryptString(Buffer.from(entry.data, 'base64'));
      }
      return Buffer.from(entry.data, 'base64').toString('utf8');
    } catch (_) {
      return '';
    }
  }

  getReaderSettings() {
    return { ...DEFAULT_READER_SETTINGS, ...(this.data.reader || {}) };
  }

  setReaderSettings(partial) {
    this.data.reader = { ...this.getReaderSettings(), ...(partial || {}) };
    this._saveSettings();
    return this.getReaderSettings();
  }

  getTraySettings() {
    return { ...DEFAULT_TRAY_SETTINGS, ...(this.data.tray || {}) };
  }

  setTraySettings(partial) {
    this.data.tray = { ...this.getTraySettings(), ...(partial || {}) };
    this._saveSettings();
    return this.getTraySettings();
  }

  getLastDocID() {
    return this.data.lastDocID || null;
  }

  setLastDocID(docID) {
    this.data.lastDocID = docID || null;
    this._saveSettings();
  }

  getDocPosition(docID) {
    return Number((this.data.positions && this.data.positions[docID]) || 0);
  }

  setDocPosition(docID, paraIdx) {
    if (!docID) return;
    if (!this.data.positions) this.data.positions = {};
    this.data.positions[docID] = Number(paraIdx || 0);
    // 控制存储体积，保留最近 500 篇阅读位置
    const keys = Object.keys(this.data.positions);
    if (keys.length > 500) {
      delete this.data.positions[keys[0]];
    }
    this._saveSettings();
  }

  getAIConfig() {
    return this.data.ai || { provider: 'openai', providers: {} };
  }

  setAIProvider(providerId) {
    if (!this.data.ai) this.data.ai = { provider: 'openai', providers: {} };
    this.data.ai.provider = providerId;
    this._saveSettings();
  }

  setAIProviderSettings(providerId, { baseURL, model }) {
    if (!this.data.ai) this.data.ai = { provider: 'openai', providers: {} };
    if (!this.data.ai.providers) this.data.ai.providers = {};
    const cur = this.data.ai.providers[providerId] || {};
    this.data.ai.providers[providerId] = {
      ...cur,
      ...(baseURL !== undefined ? { baseURL: String(baseURL || '').trim() } : {}),
      ...(model !== undefined ? { model: String(model || '').trim() } : {}),
    };
    this._saveSettings();
  }

  getPKUConfig() {
    return this.data.pkulaw || {};
  }

  setPKUConfig({ aggURL, caseURL, semanticCaseURL, lawURL }) {
    if (!this.data.pkulaw) this.data.pkulaw = {};
    if (aggURL !== undefined) this.data.pkulaw.aggURL = String(aggURL || '').trim();
    if (caseURL !== undefined) this.data.pkulaw.caseURL = String(caseURL || '').trim();
    if (semanticCaseURL !== undefined) {
      this.data.pkulaw.semanticCaseURL = String(semanticCaseURL || '').trim();
    }
    if (lawURL !== undefined) this.data.pkulaw.lawURL = String(lawURL || '').trim();
    this._saveSettings();
  }
}

module.exports = {
  DEFAULT_READER_SETTINGS,
  DEFAULT_TRAY_SETTINGS,
  SettingsStore,
};
