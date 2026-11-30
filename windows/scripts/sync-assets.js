#!/usr/bin/env node
'use strict';

const fs = require('fs');
const path = require('path');

const winRoot = path.resolve(__dirname, '..');
const repoWebDir = path.resolve(winRoot, '..', 'Web');
const targetWebDir = path.join(winRoot, 'app-web');

function syncWebAssets() {
  fs.mkdirSync(targetWebDir, { recursive: true });
  if (!fs.existsSync(repoWebDir)) {
    if (fs.existsSync(path.join(targetWebDir, 'reader.html'))) {
      console.log('[sync-assets] Using existing app-web assets.');
      return;
    }
    throw new Error(`Cannot locate Web directory at ${repoWebDir}`);
  }

  const files = ['reader.html', 'reader.css', 'reader.js'];
  for (const file of files) {
    const src = path.join(repoWebDir, file);
    const dst = path.join(targetWebDir, file);
    if (!fs.existsSync(src)) {
      throw new Error(`Missing required web asset: ${src}`);
    }
    fs.copyFileSync(src, dst);
    fs.chmodSync(dst, 0o644);
  }
  console.log(`[sync-assets] Synced ${files.join(', ')} -> app-web/`);
}

if (require.main === module) {
  syncWebAssets();
}

module.exports = { syncWebAssets };
