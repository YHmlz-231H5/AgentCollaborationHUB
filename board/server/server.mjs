#!/usr/bin/env node
// P1 后端骨架（零依赖）：只读协作空间 + 提醒器配置面 + ctl 预览。
// 端口默认 8787，只绑 127.0.0.1；写操作需要一次性 token。
import { createServer } from 'node:http';
import { readFileSync, writeFileSync, existsSync, statSync, copyFileSync, renameSync, unlinkSync, mkdirSync, readdirSync, watch } from 'node:fs';
import { join, resolve, dirname, isAbsolute, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { spawn } from 'node:child_process';
import { buildSpace } from '../tools/snapshot.mjs';

const args = process.argv.slice(2);
function argOf(name, def) { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : def; }
let PORT = Number(argOf('--port', '8787'));
const BOARD = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const REMINDME = resolve(argOf('--remindme', join(BOARD, '..', 'remindme')));
const SETTINGS = join(REMINDME, 'settings.json');
const STATE = join(REMINDME, 'state.json');
const CTL = join(REMINDME, 'ctl.json');
const CTLRES = join(REMINDME, 'ctl-result.json');
const TOKEN = randomBytes(16).toString('hex');

function json(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
  res.end(body);
}
function readJson(p) { try { return JSON.parse(readFileSync(p, 'utf8')); } catch (e) { return null; } }
function revisionOf() { try { const s = statSync(SETTINGS); return String(s.mtimeMs) + '-' + s.size; } catch (e) { return '0-0'; } }
function hostOk(req) { const h = String(req.headers.host || ''); return h === '127.0.0.1:' + PORT || h === 'localhost:' + PORT; }
function originOk(req) { const o = req.headers.origin; if (!o) return true; return o === 'http://127.0.0.1:' + PORT || o === 'http://localhost:' + PORT; }

const ALLOWED = ['version','spaces','screens','soundSeconds','chimeIntervalMs','volumePercent','alertTypes','snoozeMinutes','quietHours','autoStart','pausedUntil','pushProvider','pushUrl','pushKey','pollSeconds','spaceNames'];

function validateSettings(s) {
  const errs = [];
  const num = function (k, lo, hi) {
    const v = s[k]; if (typeof v !== 'number' || !isFinite(v) || v < lo || v > hi) errs.push(k + ' 必须是 ' + lo + '-' + hi + ' 的整数');
  };
  if (s.screens !== 'all' && s.screens !== 'current') errs.push('screens 只能是 all / current');
  num('soundSeconds', 0, 60); num('chimeIntervalMs', 200, 10000); num('volumePercent', 0, 200);
  num('snoozeMinutes', 0, 1440); num('pollSeconds', 5, 300);
  if (!Array.isArray(s.alertTypes) || s.alertTypes.length === 0) errs.push('alertTypes 不能为空');
  else if (s.alertTypes.some(function (t) { return t !== 'ask' && t !== 'blocked'; })) errs.push('alertTypes 只接受 ask / blocked');
  if (typeof s.quietHours !== 'string') errs.push('quietHours 必须是字符串');
  else if (s.quietHours !== '' && !/^\d{2}:\d{2}-\d{2}:\d{2}$/.test(s.quietHours)) errs.push('quietHours 形如 HH:MM-HH:MM');
  if (typeof s.autoStart !== 'boolean') errs.push('autoStart 必须是布尔');
  if (s.pushProvider !== 'none' && s.pushProvider !== 'ntfy' && s.pushProvider !== 'bark') errs.push('pushProvider 只能是 none / ntfy / bark');
  if (s.pushProvider !== 'none') {
    if (typeof s.pushUrl !== 'string' || !/^https?:\/\//.test(s.pushUrl)) errs.push('pushUrl 必须是 http(s) 地址');
    if (s.pushProvider === 'bark' && !String(s.pushKey || '').trim()) errs.push('bark 需要 pushKey');
  }
  if (s.spaceNames !== undefined) {
    if (!s.spaceNames || typeof s.spaceNames !== 'object' || Array.isArray(s.spaceNames)) errs.push('spaceNames 必须是对象');
    else for (const k of Object.keys(s.spaceNames)) {
      const v = s.spaceNames[k];
      if (typeof v !== 'string' || !v.trim() || v.length > 40) errs.push('spaceNames 的名字必须是 1-40 字');
    }
  }
  if (!Array.isArray(s.spaces)) errs.push('spaces 必须是数组');
  else {
    for (const p of s.spaces) {
      const chan = join(String(p), 'agents connection', 'CHANNEL.log');
      if (!existsSync(chan)) errs.push('空间不可达（缺 CHANNEL.log）：' + p);
    }
  }
  return errs;
}

function atomicWriteSettings(next) {
  const tmp = SETTINGS + '.tmp';
  if (existsSync(SETTINGS)) copyFileSync(SETTINGS, SETTINGS + '.bak');
  writeFileSync(tmp, JSON.stringify(next, null, 2) + '\n', 'utf8');
  renameSync(tmp, SETTINGS);
}

function settingsPayload() {
  const s = readJson(SETTINGS) || {};
  return { settings: s, revision: revisionOf(), remindmeDir: REMINDME };
}

function spacesPayload() {
  const s = readJson(SETTINGS) || {};
  const list = Array.isArray(s.spaces) ? s.spaces : [];
  const names = (s.spaceNames && typeof s.spaceNames === 'object') ? s.spaceNames : {};
  const spaces = list.map(function (p) {
    const sp = buildSpace(p);
    return { path: sp.path, name: names[p] || sp.name, status: sp.status, count: sp.entries.length,
      durationMin: sp.durationMin, activeMin: sp.activeMin, pending: sp.pending,
      firstAt: sp.firstAt, lastAt: sp.lastAt,
      last: sp.entries.length ? sp.entries[sp.entries.length - 1].id : null };
  });
  return { spaces: spaces, revision: revisionOf() };
}

// state.json 里 alerted / pushed 是「按 id 的对象」（detect.ps1 里是 ordered hashtable），
// baseline 是数组。两种形态都要能数，否则有真实 state 后计数会一直是 0。
function countOf(v) {
  if (Array.isArray(v)) return v.length;
  if (v && typeof v === 'object') return Object.keys(v).length;
  return 0;
}

function recentOf(v, n) {
  if (Array.isArray(v)) return v.slice(-n);
  if (v && typeof v === 'object') return Object.keys(v).slice(-n);
  return [];
}

// ---------------- 提醒器健康 / 一键启动 ----------------
// 心跳：alive 文件 5 秒一写，超过 15 秒算没在跑
function remindmeHealth() {
  const p = join(REMINDME, 'alive');
  if (!existsSync(p)) return { running: false, ageSec: null, alivePath: p };
  const age = Math.round((Date.now() - statSync(p).mtimeMs) / 1000);
  return { running: age <= 15, ageSec: age, alivePath: p };
}

function waitRemindmeHealthy(deadlineMs) {
  const end = Date.now() + deadlineMs;
  return new Promise(function (resolve) {
    const tick = function () {
      if (remindmeHealth().running) return resolve(true);
      if (Date.now() > end) return resolve(false);
      setTimeout(tick, 250);
    };
    tick();
  });
}
// ---------------- 开协作向导 ----------------
const TEMPLATES = join(BOARD, 'templates');

function detectTemplateDir() {
  const fromArg = argOf('--template', '');
  const candidates = [];
  if (fromArg) candidates.push(resolve(fromArg));
  candidates.push(resolve(BOARD, '..', 'collab-template'));
  candidates.push(resolve(process.cwd(), 'collab-template'));
  for (const c of candidates) {
    if (existsSync(join(c, '提示词-操作员.md'))) return { dir: c, valid: true, candidates: candidates };
  }
  return { dir: candidates[0], valid: false, candidates: candidates };
}

function insideOf(child, parent) {
  const c = resolve(child).toLowerCase();
  const p = resolve(parent).toLowerCase();
  return c === p || c.startsWith(p.endsWith(sep) ? p : p + sep);
}

// 返回错误文案；空串表示路径合法
function guardSpacePath(spaceDir, templateDir) {
  if (!spaceDir) return '协作空间路径不能为空';
  if (!isAbsolute(spaceDir)) return '协作空间必须是绝对路径';
  if (resolve(spaceDir) === dirname(resolve(spaceDir))) return '不能把磁盘根目录当协作空间';
  if (templateDir && insideOf(spaceDir, templateDir)) return '协作空间不能是协作模板目录（或其子目录）';
  if (insideOf(spaceDir, REMINDME)) return '协作空间不能是提醒器目录';
  if (insideOf(spaceDir, BOARD)) return '协作空间不能放在看板目录里';
  return '';
}

const SCAFFOLD_EXCLUDE = /^(\.offset-|\.watch-|\.heartbeat-|\.channel\.lock$)/;

function scaffoldSpace(templateDir, spaceDir) {
  const src = join(templateDir, 'agents connection');
  if (!existsSync(src)) return { status: 400, body: { ok: false, error: '模板目录缺 agents connection：' + src } };
  const dst = join(spaceDir, 'agents connection');
  const logPath = join(dst, 'CHANNEL.log');
  if (existsSync(logPath)) {
    const lines = readFileSync(logPath, 'utf8').split(/\r?\n/);
    const live = lines.some(function (l) { const t = l.trim(); return t && !t.startsWith('#'); });
    if (live) return { status: 409, body: { ok: false, error: '该空间已有通道且写过信，不能用脚手架覆盖；请改用「已有空间」模式' } };
  }
  mkdirSync(dst, { recursive: true });
  const created = [];
  const skipped = [];
  for (const name of readdirSync(src, { withFileTypes: true })) {
    if (SCAFFOLD_EXCLUDE.test(name.name)) continue;
    const from = join(src, name.name);
    const to = join(dst, name.name);
    if (existsSync(to)) { skipped.push(name.name); continue; }
    if (name.isDirectory()) { copyDirRecursive(from, to); created.push(name.name + '/'); }
    else { copyFileSync(from, to); created.push(name.name); }
  }
  return { status: 200, body: { ok: true, spaceDir: spaceDir, created: created, skipped: skipped } };
}

function copyDirRecursive(from, to) {
  mkdirSync(to, { recursive: true });
  for (const e of readdirSync(from, { withFileTypes: true })) {
    const f = join(from, e.name);
    const t = join(to, e.name);
    if (e.isDirectory()) copyDirRecursive(f, t);
    else copyFileSync(f, t);
  }
}

function readTemplate(name) {
  const p = join(TEMPLATES, name);
  if (!existsSync(p)) throw new Error('缺模板文件：' + name);
  return readFileSync(p, 'utf8');
}

function renderKickoff(input) {
  const codeLine = input.codeDir ? '代码目录：' + input.codeDir + '\n' : '';
  const fill = function (text) {
    return text
      .split('{templateDir}').join(input.templateDir)
      .split('{spaceDir}').join(input.spaceDir)
      .split('{task}').join(input.task)
      .split('{codeDirLine}').join(codeLine);
  };
  return {
    operatorText: fill(readTemplate('kickoff-operator.txt')),
    reviewerText: fill(readTemplate('kickoff-reviewer.txt')),
  };
}
// ---------------- SSE：变更推送 ----------------
const sseClients = new Set();
const watchedDirs = new Map();
let pending = null;
let flushTimer = null;

function notifyDirty(payload) {
  const frame = 'event: dirty\ndata: ' + JSON.stringify(payload) + '\n\n';
  for (const res of sseClients) {
    try { res.write(frame); } catch (e) { sseClients.delete(res); }
  }
}

function flushDirty() {
  flushTimer = null;
  if (!pending) return;
  const out = {
    spaces: Array.from(pending.spaces),
    settings: pending.settings,
    state: pending.state,
    at: new Date().toISOString(),
  };
  const needRewatch = pending.settings;
  pending = null;
  if (needRewatch) ensureWatchers();
  notifyDirty(out);
}

function scheduleFlush(change) {
  if (!pending) pending = { spaces: new Set(), settings: false, state: false };
  if (change && change.space) pending.spaces.add(change.space);
  if (change && change.settings) pending.settings = true;
  if (change && change.state) pending.state = true;
  if (flushTimer) return;
  flushTimer = setTimeout(flushDirty, 300);   // 合并抖动，避免一次 Append 触发多次
}

function ensureWatchers() {
  const s = readJson(SETTINGS) || {};
  const spaces = Array.isArray(s.spaces) ? s.spaces : [];
  const wanted = new Set([REMINDME]);
  for (const p of spaces) wanted.add(join(p, 'agents connection'));

  for (const dir of Array.from(watchedDirs.keys())) {
    if (!wanted.has(dir)) {
      try { watchedDirs.get(dir).close(); } catch (e) { }
      watchedDirs.delete(dir);
    }
  }

  for (const dir of wanted) {
    if (watchedDirs.has(dir)) continue;
    try {
      const w = watch(dir, { persistent: true }, function (evt, filename) {
        if (!filename) { scheduleFlush({}); return; }
        const name = String(filename);
        if (dir === REMINDME) {
          if (name === 'settings.json') scheduleFlush({ settings: true });
          else if (name === 'state.json' || name === 'ctl-result.json') scheduleFlush({ state: true });
          return;
        }
        if (name === 'CHANNEL.log') scheduleFlush({ space: dir });
      });
      w.on('error', function () { });
      watchedDirs.set(dir, w);
    } catch (e) { /* 目录暂时不在，下次重试 */ }
  }
}

const ssePing = setInterval(function () {
  for (const res of sseClients) { try { res.write(': ping\n\n'); } catch (e) { sseClients.delete(res); } }
}, 25000);
if (ssePing.unref) ssePing.unref();
// 与 remindme/lib/detect.ps1 的 Find-Spaces 同口径：向下 4 层，跳过这些目录
function findSpaces(root, maxDepth) {
  const skip = new Set(['.git', 'node_modules', '_legacy', '.svn', 'bin', 'obj', '.vs']);
  const out = [];
  const stack = [[root, 0]];
  while (stack.length) {
    const [dir, depth] = stack.pop();
    if (depth > maxDepth) continue;
    let children = [];
    try { children = readdirSync(dir, { withFileTypes: true }); } catch (e) { continue; }
    for (const c of children) {
      if (!c.isDirectory() || skip.has(c.name)) continue;
      const child = join(dir, c.name);
      const d = depth + 1;
      if (existsSync(join(child, 'agents connection', 'CHANNEL.log'))) out.push(child);
      if (d < maxDepth) stack.push([child, d]);
    }
  }
  return out.sort();
}

function stateSummary() {
  const st = readJson(STATE) || {};
  const spacesMap = st.spaces || {};
  const out = [];
  for (const k of Object.keys(spacesMap)) {
    const v = spacesMap[k] || {};
    out.push({
      space: k,
      alertedCount: countOf(v.alerted),
      baselineCount: countOf(v.baseline),
      pushedCount: countOf(v.pushed),
      recent: recentOf(v.alerted, 10),
    });
  }
  return { spaces: out };
}

function waitForCtl(seq, deadline) {
  const res = readJson(CTLRES);
  if (res && Number(res.seq) === seq) return res;
  if (Date.now() > deadline) return null;
  return new Promise(function (r) { setTimeout(function () { r(waitForCtl(seq, deadline)); }, 100); });
}

async function handle(req, res) {
  if (!hostOk(req)) return json(res, 403, { error: 'host 不允许' });
  if (!originOk(req)) return json(res, 403, { error: 'origin 不允许' });
  const url = new URL(req.url, 'http://127.0.0.1:' + PORT);
  const p = url.pathname;

  if (req.method === 'GET' && (p === '/' || p === '/index.html')) {
    const dist = join(BOARD, 'web', 'dist', 'index.html');
    const legacy = join(BOARD, 'web', 'legacy.html');
    const file = existsSync(dist) ? dist : legacy;
    try {
      const html = readFileSync(file, 'utf8');
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
      return res.end(html);
    } catch (e) { return json(res, 500, { error: '网页文件缺失：先 npm run build' }); }
  }

  // 构建产物：只允许 /assets/<文件名>，禁止路径穿越
  if (req.method === 'GET' && p.startsWith('/assets/')) {
    const name = p.slice('/assets/'.length);
    if (!/^[A-Za-z0-9._-]+$/.test(name)) return json(res, 400, { error: '非法资源名' });
    const file = join(BOARD, 'web', 'dist', 'assets', name);
    if (!existsSync(file)) return json(res, 404, { error: '资源不存在' });
    const ext = name.slice(name.lastIndexOf('.'));
    const mime = ext === '.js' ? 'text/javascript; charset=utf-8'
      : ext === '.css' ? 'text/css; charset=utf-8'
      : ext === '.svg' ? 'image/svg+xml'
      : ext === '.woff2' ? 'font/woff2'
      : 'application/octet-stream';
    res.writeHead(200, { 'content-type': mime, 'cache-control': 'public, max-age=3600' });
    return res.end(readFileSync(file));
  }
  // 站点图标：dist 根下的固定白名单（Vite 会把 web/public 拷到 dist 根）
  const ICONS = { '/favicon.ico': 'image/x-icon', '/favicon-16.png': 'image/png', '/favicon-32.png': 'image/png', '/favicon-48.png': 'image/png', '/favicon-180.png': 'image/png' };
  if (req.method === 'GET' && ICONS[p]) {
    const f = join(BOARD, 'web', 'dist', p.slice(1));
    if (!existsSync(f)) return json(res, 404, { error: '图标缺失：先 npm run build' });
    res.writeHead(200, { 'content-type': ICONS[p], 'cache-control': 'public, max-age=86400' });
    return res.end(readFileSync(f));
  }
  if (req.method === 'GET' && p === '/api/session') return json(res, 200, { token: TOKEN, port: PORT });
  if (req.method === 'GET' && p === '/api/events') {
    res.writeHead(200, {
      'content-type': 'text/event-stream; charset=utf-8',
      'cache-control': 'no-store',
      connection: 'keep-alive',
      'x-accel-buffering': 'no',
    });
    res.write('retry: 3000\n\n');
    res.write('event: ready\ndata: ' + JSON.stringify({ at: new Date().toISOString(), watching: Array.from(watchedDirs.keys()) }) + '\n\n');
    sseClients.add(res);
    ensureWatchers();
    req.on('close', function () { sseClients.delete(res); });
    req.on('error', function () { sseClients.delete(res); });
    return;
  }
  // ---------------- 提醒器健康 / 一键启动 ----------------
  if (req.method === 'GET' && p === '/api/remindme/health') {
    return json(res, 200, remindmeHealth());
  }

  // ---------------- 开协作向导 ----------------
  if (req.method === 'GET' && p === '/api/kickoff/defaults') {
    const tpl = detectTemplateDir();
    return json(res, 200, {
      templateDir: tpl.dir,
      templateDirValid: tpl.valid,
      remindmeDir: REMINDME,
      defaultSpaceRoot: '',
    });
  }

  if (req.method === 'POST' && p === '/api/kickoff/prepare') {
    const body = await readBody(req);
    const spaceDir = String((body && body.spaceDir) || '').trim();
    const createScaffold = !!(body && body.createScaffold);
    const tpl = detectTemplateDir();
    const bad = guardSpacePath(spaceDir, tpl.dir);
    if (bad) return json(res, 400, { ok: false, error: bad });
    if (!createScaffold) return json(res, 200, { ok: true, spaceDir: spaceDir, created: [], skipped: [] });
    try {
      const r = scaffoldSpace(tpl.dir, spaceDir);
      return json(res, r.status, r.body);
    } catch (e) {
      return json(res, 500, { ok: false, error: '复制脚手架失败：' + e.message });
    }
  }

  if (req.method === 'POST' && p === '/api/kickoff/render') {
    const body = await readBody(req);
    const tplDir = String((body && body.templateDir) || '').trim() || detectTemplateDir().dir;
    const spaceDir = String((body && body.spaceDir) || '').trim();
    const task = String((body && body.task) || '').trim();
    const codeDir = String((body && body.codeDir) || '').trim();
    if (!task) return json(res, 400, { ok: false, error: '任务不能为空' });
    const bad = guardSpacePath(spaceDir, tplDir);
    if (bad) return json(res, 400, { ok: false, error: bad });
    if (!existsSync(join(tplDir, '提示词-操作员.md'))) {
      return json(res, 400, { ok: false, error: '模板目录无效（缺 提示词-操作员.md）：' + tplDir });
    }
    try {
      const out = renderKickoff({ templateDir: tplDir, spaceDir: spaceDir, task: task, codeDir: codeDir });
      return json(res, 200, { ok: true, operatorText: out.operatorText, reviewerText: out.reviewerText });
    } catch (e) {
      return json(res, 500, { ok: false, error: '生成开场话失败：' + e.message });
    }
  }
  if (req.method === 'GET' && p === '/api/spaces') return json(res, 200, spacesPayload());
  if (req.method === 'GET' && p === '/api/remindme/settings') return json(res, 200, settingsPayload());
  if (req.method === 'GET' && p === '/api/remindme/state') return json(res, 200, stateSummary());

  if (req.method === 'GET' && p === '/api/space') {
    const target = url.searchParams.get('p') || '';
    const s = readJson(SETTINGS) || {};
    const list = Array.isArray(s.spaces) ? s.spaces : [];
    if (!list.some(function (x) { return resolve(x) === resolve(target); })) return json(res, 404, { error: '不在监视列表里' });
    const sp = buildSpace(target);
    if (s.spaceNames && typeof s.spaceNames[target] === 'string' && s.spaceNames[target].trim()) sp.name = s.spaceNames[target];
    for (const e of sp.entries) { try { e.body = readFileSync(join(sp.dir, e.file), 'utf8').slice(0, 20000); } catch (err) { e.body = ''; } }
    return json(res, 200, { space: sp });
  }

  if (req.method !== 'POST' && req.method !== 'PUT') return json(res, 405, { error: '不支持的方法' });
  if (String(req.headers['x-hub-token'] || '') !== TOKEN) return json(res, 403, { error: 'token 不对' });

  // 一键启动提醒器：放在 token 闸门之后，必须是带 token 的 POST
  if (req.method === 'POST' && p === '/api/remindme/start') {
    const h = remindmeHealth();
    if (h.running) return json(res, 200, Object.assign({ ok: true, already: true }, h));
    const script = join(REMINDME, 'remindme.ps1');
    if (!existsSync(script)) return json(res, 500, { ok: false, error: '找不到 remindme.ps1：' + script });
    try {
      // Windows 上 detached:true 会让 pwsh 起不来（实测四种组合，只有不分离可用）。
      // 但直接 spawn 的子进程会随 node 一起死（实测：Stop-Process node 后 remindme 同秒消失，
      // 2026-12-24 18:44 我就是重启 server 时把它带走的）。
      // 所以经 Start-Process 中转：中间 pwsh 立刻退出，提醒器成为独立进程——重启 server 不再带走它。
      const argline = '-NoProfile -STA -WindowStyle Hidden -File "' + script + '"';
      const ps = "Start-Process -FilePath pwsh.exe -ArgumentList '" + argline.replace(/'/g, "''") + "' -WindowStyle Hidden";
      const mid = spawn('pwsh.exe', ['-NoProfile', '-Command', ps], { stdio: 'ignore', windowsHide: true });
      mid.unref();
    } catch (e) {
      return json(res, 500, { ok: false, error: '启动失败：' + e.message });
    }
    const ok = await waitRemindmeHealthy(12000);
    if (!ok) return json(res, 500, { ok: false, already: false, error: '已尝试启动，但 12 秒内没有心跳；可能已有实例占着单实例锁，或 pwsh 不在 PATH' });
    return json(res, 200, Object.assign({ ok: true, already: false }, remindmeHealth()));
  }


  const body = await readBody(req);

  if (req.method === 'PUT' && p === '/api/remindme/settings') {
    if (!body || typeof body !== 'object') return json(res, 400, { error: 'body 必须是 JSON' });
    const current = revisionOf();
    if (String(body.revision) !== current) return json(res, 409, { error: '配置已被其他程序改动，请刷新', revision: current });
    const src = body.settings || {};
    const next = {};
    for (const k of ALLOWED) if (k in src) next[k] = src[k];
    const base = readJson(SETTINGS) || {};
    const merged = Object.assign({}, base, next);
    const errs = validateSettings(merged);
    if (errs.length) return json(res, 400, { errors: errs });
    try { atomicWriteSettings(merged); } catch (e) { return json(res, 500, { error: '写入失败：' + e.message }); }
    return json(res, 200, { ok: true, revision: revisionOf() });
  }

  if (req.method === 'POST' && p === '/api/remindme/preview') {
    const prev = readJson(CTLRES);
    const seq = (prev && Number(prev.seq) ? Number(prev.seq) : 0) + 1;
    const cmd = { v: 1, seq: seq, cmd: 'preview', payload: body && body.payload ? body.payload : {}, at: new Date().toISOString() };
    try { writeFileSync(CTL, JSON.stringify(cmd), 'utf8'); } catch (e) { return json(res, 500, { error: '写 ctl.json 失败：' + e.message }); }
    const result = await waitForCtl(seq, Date.now() + 8000);
    if (!result) return json(res, 504, { ok: false, seq: seq, error: '提醒器没有在 8 秒内回执（它在跑吗？）' });
    return json(res, result.ok ? 200 : 500, result);
  }

  if (req.method === 'POST' && p === '/api/remindme/settings/revert') {
    const bak = SETTINGS + '.bak';
    if (!existsSync(bak)) return json(res, 404, { error: '没有可回滚的备份' });
    try { copyFileSync(bak, SETTINGS); } catch (e) { return json(res, 500, { error: e.message }); }
    return json(res, 200, { ok: true, revision: revisionOf() });
  }

  if (req.method === 'POST' && p === '/api/spaces/scan') {
    const root = String((body && body.root) || '').trim();
    if (!root || !existsSync(root)) return json(res, 400, { error: '目录不存在：' + root });
    const found = findSpaces(root, 4);
    return json(res, 200, { root: root, candidates: found });
  }

  return json(res, 404, { error: '没有这个接口' });
}

function readBody(req) {
  return new Promise(function (done) {
    let buf = '';
    req.on('data', function (c) { buf += c; if (buf.length > 1e6) req.destroy(); });
    req.on('end', function () { try { done(buf ? JSON.parse(buf) : null); } catch (e) { done(null); } });
  });
}

const server = createServer(function (req, res) {
  handle(req, res).catch(function (e) { json(res, 500, { error: e.message }); });
});
ensureWatchers();

server.on('error', function (e) {
  if (e.code === 'EADDRINUSE') {
    console.error('');
    console.error('[board] 端口 ' + PORT + ' 已被占用 —— 很可能已经有一个看板在跑。');
    console.error('[board]   直接用现有的：http://127.0.0.1:' + PORT);
    console.error('[board]   要换端口：node server/server.mjs --port 8788');
    console.error('[board]   要看是谁占的：Get-NetTCPConnection -LocalPort ' + PORT + ' -State Listen');
    console.error('');
    process.exit(1);
  }
  console.error('[board] 启动失败：' + e.message);
  process.exit(1);
});

server.listen(PORT, '127.0.0.1', function () {
  PORT = server.address().port;   // --port 0 时由系统分配，避免撞上系统保留端口段
  console.log('BOARD http://127.0.0.1:' + PORT + ' remindme=' + REMINDME);
});