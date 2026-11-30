#!/usr/bin/env node
'use strict';

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const electronDir = path.resolve(__dirname, '..', 'node_modules', 'electron');
const pathTxt = path.join(electronDir, 'path.txt');
const installScript = path.join(electronDir, 'install.js');

if (fs.existsSync(electronDir) && !fs.existsSync(pathTxt) && fs.existsSync(installScript)) {
  console.log('[ensure-electron] Downloading Electron runtime binary...');
  execFileSync(process.execPath, [installScript], { stdio: 'inherit' });
}
