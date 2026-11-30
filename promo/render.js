#!/usr/bin/env node
/**
 * Deterministic 1080p60 Offscreen Electron Renderer for rmfy-case-reader Promo Film
 *
 * Modes:
 *   node promo/render.js --preview   -> Renders 8 check keyframes into /tmp/rmfy-promo-build/check_*.png
 *   node promo/render.js --full      -> Renders all 2,160 frames @ 1920x1080 60fps, pipes directly to ffmpeg,
 *                                       muxes WAV audio, and produces MP4 + GitHub GIF + Poster PNG.
 */

const { app, BrowserWindow } = require('electron');
const os = require('os');
const path = require('path');
const fs = require('fs');
const { spawn, execFileSync } = require('child_process');

// Deterministic software/GPU color consistency flags
app.disableHardwareAcceleration();
app.commandLine.appendSwitch('force-color-profile', 'srgb');
app.commandLine.appendSwitch('high-dpi-support', '1');
app.commandLine.appendSwitch('force-device-scale-factor', '1');

const REPO_ROOT = path.resolve(__dirname, '..');
const SCENE_PATH = path.join(__dirname, 'scene.html');
const BUILD_DIR = process.env.PROMO_BUILD_DIR || path.join(os.tmpdir(), 'rmfy-promo-build');
const WAV_PATH = path.join(BUILD_DIR, 'soundtrack.wav');
const FFMPEG_BIN = process.env.FFMPEG_PATH || path.join(BUILD_DIR, 'node_modules', 'ffmpeg-static', 'ffmpeg');

const OUT_MP4 = process.env.OUT_MP4 || path.join(os.homedir(), 'Downloads', '人民法院案例库阅读器-宣传片-1080p.mp4');
const DOCS_DIR = path.join(REPO_ROOT, 'docs');
const OUT_GIF = path.join(DOCS_DIR, 'promo-preview.gif');
const OUT_POSTER = path.join(DOCS_DIR, 'promo-poster.png');

const WIDTH = 1920;
const HEIGHT = 1080;
const FPS = 60;
const DURATION = 36.0;
const TOTAL_FRAMES = Math.round(DURATION * FPS); // 2160

const isPreview = process.argv.includes('--preview');

async function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

async function captureAtTime(win, t, seq = 0) {
  await win.webContents.executeJavaScript(
    `window.setTime(${t.toFixed(6)}); document.body.dataset.seq = "${seq}"; void document.body.offsetHeight; true;`,
    true
  );
  await win.webContents.executeJavaScript(
    'new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))',
    true
  );
  const img = await win.webContents.capturePage({ x: 0, y: 0, width: WIDTH, height: HEIGHT });
  const sz = img.getSize();
  if (sz.width !== WIDTH || sz.height !== HEIGHT) {
    return img.resize({ width: WIDTH, height: HEIGHT, quality: 'best' });
  }
  return img;
}

async function run() {
  fs.mkdirSync(BUILD_DIR, { recursive: true });
  fs.mkdirSync(DOCS_DIR, { recursive: true });

  const win = new BrowserWindow({
    width: WIDTH,
    height: HEIGHT,
    useContentSize: true,
    show: false,
    frame: false,
    enableLargerThanScreen: true,
    backgroundColor: '#F6F4EE',
    webPreferences: {
      offscreen: true,
      contextIsolation: false,
      nodeIntegration: false,
      backgroundThrottling: false
    }
  });
  win.webContents.setFrameRate(60);

  win.setContentSize(WIDTH, HEIGHT);
  await win.loadFile(SCENE_PATH);
  await sleep(300);

  if (isPreview) {
    const checkPoints = [
      { name: 'check_act1_opening.png', t: 2.80 },
      { name: 'check_act2_search.png', t: 9.60 },
      { name: 'check_act3a_popover.png', t: 15.20 },
      { name: 'check_act3b_margin_note.png', t: 18.50 },
      { name: 'check_act4a_quicksearch.png', t: 21.30 },
      { name: 'check_act4b_ai.png', t: 24.60 },
      { name: 'check_act5_family.png', t: 28.50 },
      { name: 'check_act6_closing.png', t: 33.60 }
    ];
    let seq = 1;
    for (const cp of checkPoints) {
      const img = await captureAtTime(win, cp.t, seq++);
      const outPath = path.join(BUILD_DIR, cp.name);
      fs.writeFileSync(outPath, img.toPNG());
      console.log(`[preview] Saved ${outPath} (t=${cp.t}s)`);
    }
    win.destroy();
    app.quit();
    return;
  }

  // Full 60fps render!
  if (!fs.existsSync(WAV_PATH)) {
    throw new Error(`Missing soundtrack WAV at ${WAV_PATH} — run generate_audio.py first!`);
  }
  if (!fs.existsSync(FFMPEG_BIN)) {
    throw new Error(`Missing ffmpeg binary at ${FFMPEG_BIN}`);
  }

  console.log(`[render] Starting deterministic ${WIDTH}x${HEIGHT} @ ${FPS}fps capture (${TOTAL_FRAMES} frames)...`);

  // Verify bitmap channel format on frame 0 (Electron macOS nativeImage.toBitmap() is BGRA, 4 bytes/px)
  const testImg = await captureAtTime(win, 0);
  const testBmp = testImg.toBitmap();
  const expectedBytes = WIDTH * HEIGHT * 4;
  const useRawBGRA = testBmp.length === expectedBytes;
  console.log(`[render] Bitmap bytes=${testBmp.length} (expected=${expectedBytes}), mode=${useRawBGRA ? 'raw-bgra' : 'png-pipe'}`);

  const ffArgs = useRawBGRA
    ? [
        '-y',
        '-f', 'rawvideo',
        '-pix_fmt', 'bgra',
        '-s', `${WIDTH}x${HEIGHT}`,
        '-r', String(FPS),
        '-i', 'pipe:0',
        '-i', WAV_PATH,
        '-c:v', 'libx264',
        '-preset', 'slow',
        '-profile:v', 'high',
        '-crf', '17',
        '-pix_fmt', 'yuv420p',
        '-c:a', 'aac',
        '-b:a', '192k',
        '-ar', '44100',
        '-ac', '2',
        '-shortest',
        '-movflags', '+faststart',
        OUT_MP4
      ]
    : [
        '-y',
        '-f', 'image2pipe',
        '-vcodec', 'png',
        '-r', String(FPS),
        '-i', 'pipe:0',
        '-i', WAV_PATH,
        '-c:v', 'libx264',
        '-preset', 'slow',
        '-profile:v', 'high',
        '-crf', '17',
        '-pix_fmt', 'yuv420p',
        '-c:a', 'aac',
        '-b:a', '192k',
        '-ar', '44100',
        '-ac', '2',
        '-shortest',
        '-movflags', '+faststart',
        OUT_MP4
      ];

  const ff = spawn(FFMPEG_BIN, ffArgs, { stdio: ['pipe', 'inherit', 'inherit'] });

  const posterFrameIdx = Math.round(28.5 * FPS); // Crisp Act 5 Tri-Platform Family Showcase hero frame
  const checkMap = new Map([
    [Math.round(2.8 * FPS), 'check_act1_opening.png'],
    [Math.round(9.6 * FPS), 'check_act2_search.png'],
    [Math.round(15.2 * FPS), 'check_act3a_popover.png'],
    [Math.round(18.5 * FPS), 'check_act3b_margin_note.png'],
    [Math.round(21.3 * FPS), 'check_act4a_quicksearch.png'],
    [Math.round(24.6 * FPS), 'check_act4b_ai.png'],
    [Math.round(28.5 * FPS), 'check_act5_family.png'],
    [Math.round(33.6 * FPS), 'check_act6_closing.png']
  ]);

  const startWall = Date.now();
  for (let f = 0; f < TOTAL_FRAMES; f++) {
    const t = f / FPS;
    const img = await captureAtTime(win, t, f + 1);

    if (f === posterFrameIdx) {
      fs.writeFileSync(OUT_POSTER, img.toPNG());
      console.log(`[render] Wrote poster PNG -> ${OUT_POSTER}`);
    }
    if (checkMap.has(f)) {
      fs.writeFileSync(path.join(BUILD_DIR, checkMap.get(f)), img.toPNG());
    }

    const buf = useRawBGRA ? img.toBitmap() : img.toPNG();
    if (!ff.stdin.write(buf)) {
      await new Promise((resolve) => ff.stdin.once('drain', resolve));
    }

    if ((f + 1) % 180 === 0 || f === TOTAL_FRAMES - 1) {
      const elapsed = ((Date.now() - startWall) / 1000).toFixed(1);
      console.log(`[render] Frame ${f + 1}/${TOTAL_FRAMES} (${((f + 1) / TOTAL_FRAMES * 100).toFixed(1)}%) — ${elapsed}s elapsed`);
    }
  }

  ff.stdin.end();
  await new Promise((resolve, reject) => {
    ff.on('close', (code) => (code === 0 ? resolve() : reject(new Error(`ffmpeg exited with ${code}`))));
  });
  console.log(`[render] Encoded 1080p60 MP4 -> ${OUT_MP4}`);

  // Generate high-clarity GitHub README Preview GIF (< 9 MB) via 2-pass palettegen/paletteuse
  const palettePath = path.join(BUILD_DIR, 'palette.png');
  const gifFilterBase = `select='between(t,1.3,2.7)+between(t,6.6,9.4)+between(t,14.1,15.5)+between(t,17.4,18.7)+between(t,20.0,21.4)+between(t,23.2,24.7)+between(t,26.4,28.5)+between(t,32.1,33.5)',setpts=N/(130*TB),fps=16,scale=880:495:flags=lanczos,hqdn3d=2:2:4:4`;

  console.log('[render] Generating 2-pass optimized GitHub README GIF (880x495 @ 16fps)...');
  execFileSync(FFMPEG_BIN, [
    '-y', '-i', OUT_MP4,
    '-vf', `${gifFilterBase},palettegen=max_colors=96:stats_mode=diff`,
    '-update', '1',
    palettePath
  ], { stdio: 'inherit' });

  execFileSync(FFMPEG_BIN, [
    '-y', '-i', OUT_MP4, '-i', palettePath,
    '-lavfi', `${gifFilterBase} [x]; [x][1:v] paletteuse=dither=none:diff_mode=rectangle`,
    OUT_GIF
  ], { stdio: 'inherit' });

  let gifSizeMB = fs.statSync(OUT_GIF).size / (1024 * 1024);
  console.log(`[render] GIF size: ${gifSizeMB.toFixed(2)} MB`);

  win.destroy();
  app.quit();
}

app.whenReady().then(run).catch((err) => {
  console.error(err);
  process.exit(1);
});
