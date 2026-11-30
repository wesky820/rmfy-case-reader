'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');

test('Headless Electron launch, IPC bootstrap, and unmodified reader.html/reader.js WebKit bridge round-trip', async () => {
  const electronBinary = require('electron');
  const winProjectDir = path.resolve(__dirname, '..');
  const tmpUserData = fs.mkdtempSync(path.join(os.tmpdir(), 'casereader-electron-e2e-'));

  try {
    const output = await new Promise((resolve, reject) => {
      const args = [winProjectDir, '--no-sandbox', '--disable-gpu'];
      const child = spawn(electronBinary, args, {
        cwd: winProjectDir,
        env: {
          ...process.env,
          ELECTRON_ENABLE_LOGGING: '1',
          CR_HEADLESS_TEST: '1',
          CR_HEADLESS_SMOKE: '1',
          CR_USER_DATA_DIR: tmpUserData,
        },
        stdio: ['ignore', 'pipe', 'pipe'],
      });

      let stdout = '';
      let stderr = '';
      const timer = setTimeout(() => {
        child.kill('SIGKILL');
        reject(new Error(`Electron E2E timed out. stdout=${stdout}\nstderr=${stderr}`));
      }, 45000);

      child.stdout.on('data', (chunk) => {
        stdout += chunk.toString('utf8');
      });
      child.stderr.on('data', (chunk) => {
        stderr += chunk.toString('utf8');
      });
      child.on('error', (err) => {
        clearTimeout(timer);
        reject(err);
      });
      child.on('close', (code) => {
        clearTimeout(timer);
        resolve({ code, stdout, stderr });
      });
    });

    const match = (output.stdout + '\n' + output.stderr).match(/CR_HEADLESS_RESULT:(\{.*\})/);
    assert.ok(
      match,
      `Expected CR_HEADLESS_RESULT JSON from Electron main window. code=${output.code}\nstdout=${output.stdout}\nstderr=${output.stderr}`
    );

    const result = JSON.parse(match[1]);
    assert.equal(output.code, 0, `Electron process exited with code ${output.code}`);
    assert.equal(result.ready, true, 'Main renderer should reach readyForTest state');
    assert.equal(result.totalDocs, 5652, 'IPC bootstrap should report all 5,652 cases');
    assert.equal(result.hasBridge, true, 'reader.html subframe should expose window.webkit.messageHandlers.bridge');
    assert.ok(result.paraCount > 0, `Unmodified reader.js should render paragraphs (got ${result.paraCount})`);
    assert.ok(result.statuteHits >= 15, `IPC statute search should return hits (got ${result.statuteHits})`);
    assert.ok(result.findHits > 0, `CR.findInDoc should highlight matches in reader.html (got ${result.findHits})`);
    assert.equal(result.marginCardCount, 1, 'Right-margin #margin note card should render inside reader.html');
    assert.equal(result.bothSidebarsVisible, true, 'Both left and right sidebars stay visible alongside #margin');
  } finally {
    fs.rmSync(tmpUserData, { recursive: true, force: true });
  }
});
