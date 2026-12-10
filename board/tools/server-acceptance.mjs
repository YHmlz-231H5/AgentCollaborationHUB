#!/usr/bin/env node
// P1 后端验收：token、revision/409、非法值拒绝、原子写+备份、回滚、ctl 预览、通道只读。
import { spawn } from 'node:child_process';
import { readFileSync, writeFileSync, existsSync, mkdtempSync, cpSync, rmSync, statSync, readdirSync, utimesSync } from 'node:fs';
import { join, resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';
import { createHash } from 'node:crypto';

const here = dirname(fileURLToPath(import.meta.url));
const board = resolve(here, '..');
const root = resolve(board, '..');
let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log('[PASS] ' + name); } else { fail++; console.log('[FAIL] ' + name + ' :: ' + (detail || '')); }
}
function hashDir(p) {
  const h = createHash('sha256');
  const walk = function (d) {
    for (const name of readdirSync(d)) {
      const fp = join(d, name);
      const st = statSync(fp);
      if (st.isDirectory()) walk(fp);
      else { h.update(fp.slice(p.length)); h.update(readFileSync(fp)); }
    }
  };
  walk(p);
  return h.digest('hex');
}

const tmp = mkdtempSync(join(tmpdir(), 'board-api-'));
const remind = join(tmp, 'remindme');
const space = join(tmp, 'spaceA');
cpSync(join(root, 'remindme'), remind, { recursive: true });
cpSync(join(root, 'collab-template'), space, { recursive: true });
rmSync(join(remind, 'state.json'), { force: true });
rmSync(join(remind, 'ctl.json'), { force: true });
rmSync(join(remind, 'ctl-result.json'), { force: true });
rmSync(join(remind, 'alive'), { force: true });   // 心跳文件不能带进来，否则健康检查恒为真

const settingsPath = join(remind, 'settings.json');
const initial = JSON.parse(readFileSync(settingsPath, 'utf8'));
initial.spaces = [space];
writeFileSync(settingsPath, JSON.stringify(initial, null, 2) + '\n', 'utf8');

let port = 0;
const child = spawn(process.execPath, [join(board, 'server', 'server.mjs'), '--port', '0', '--remindme', remind], { stdio: ['ignore', 'pipe', 'pipe'] });
let started = false;
child.stdout.on('data', function (d) {
  const m = String(d).match(/BOARD http:\/\/127\.0\.0\.1:(\d+)/);
  if (m) { port = Number(m[1]); started = true; }
});
child.stderr.on('data', function (d) { console.error('[server] ' + String(d).trim()); });

let base = 'http://127.0.0.1:' + port;
function waitStart(n) {
  return new Promise(function (r) { if (started) return r(true); if (n <= 0) return r(false); setTimeout(function () { r(waitStart(n - 1)); }, 100); });
}

try {
  const okStart = await waitStart(50);
  base = 'http://127.0.0.1:' + port;
  check('C0 服务启动并监听 127.0.0.1', okStart, 'no BOARD line');

  const page = await fetch(base + '/');
  const pageText = await page.text();
  const isBuilt = pageText.includes('id="root"');
  check('C0b 首页可打开（构建产物或过渡页）', page.status === 200 && pageText.includes('协作看板'), String(page.status));
  if (isBuilt) {
    const m = pageText.match(/\/assets\/[A-Za-z0-9._-]+\.js/);
    check('C0c 构建产物 HTML 引用了 JS 资源', !!m, 'no asset ref');
    if (m) {
      const asset = await fetch(base + m[0]);
      const ct = asset.headers.get('content-type') || '';
      check('C0d /assets 返回 JS 且类型正确', asset.status === 200 && ct.includes('javascript'), String(asset.status) + ' ' + ct);
      const assetText = await asset.text();
      check('C0f 前端产物含 SSE 订阅（/api/events）', assetText.indexOf('/api/events') >= 0, 'bundle missing /api/events');
      check('C0g 前端产物含开协作入口（/api/kickoff/render）', assetText.indexOf('/api/kickoff/render') >= 0, 'bundle missing kickoff');
    }
  } else {
    check('C0c 过渡页含设置面板', pageText.includes('提醒器设置'), 'legacy page missing panel');
  }
  check('C0e 路径穿越被拒', (await fetch(base + '/assets/..%2F..%2Fpackage.json')).status >= 400, 'traversal allowed');

  const sk = await (await fetch(base + '/api/session')).json();
  const token = sk.token;
  check('C1 下发一次性 token', typeof token === 'string' && token.length === 32, JSON.stringify(sk));

  const sp = await (await fetch(base + '/api/spaces')).json();
  check('C2 空间列表来自 settings.spaces', Array.isArray(sp.spaces) && sp.spaces.length === 1 && sp.spaces[0].name === 'spaceA', JSON.stringify(sp.spaces));

  const g1 = await fetch(base + '/api/remindme/settings');
  const cfg = await g1.json();
  check('C3 GET settings 带 revision', g1.status === 200 && typeof cfg.revision === 'string' && cfg.settings.spaces.length === 1, JSON.stringify(cfg.revision));

  const noTok = await fetch(base + '/api/remindme/settings', { method: 'PUT', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ revision: cfg.revision, settings: { soundSeconds: 1 } }) });
  check('C4 无 token 的写请求被拒 403', noTok.status === 403, String(noTok.status));

  const stale = await fetch(base + '/api/remindme/settings', { method: 'PUT', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ revision: 'stale-0', settings: { soundSeconds: 1 } }) });
  check('C5 revision 不匹配 -> 409', stale.status === 409, String(stale.status));

  const beforeBytes = readFileSync(settingsPath);
  const bad = await fetch(base + '/api/remindme/settings', { method: 'PUT', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ revision: cfg.revision, settings: { volumePercent: 999 } }) });
  const badBody = await bad.json();
  const afterBytes = readFileSync(settingsPath);
  check('C6 非法值 400 且文件字节不变', bad.status === 400 && Buffer.compare(beforeBytes, afterBytes) === 0, JSON.stringify(badBody));

  const good = await fetch(base + '/api/remindme/settings', { method: 'PUT', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ revision: cfg.revision, settings: { soundSeconds: 0 } }) });
  const goodBody = await good.json();
  const written = JSON.parse(readFileSync(settingsPath, 'utf8'));
  check('C7 合法写入生效并生成 .bak', good.status === 200 && written.soundSeconds === 0 && existsSync(settingsPath + '.bak'), JSON.stringify(goodBody));

  const previewPromise = fetch(base + '/api/remindme/preview', { method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ payload: { type: 'ask', title: '验收预览' } }) });
  await new Promise(function (r) { setTimeout(r, 400); });
  writeFileSync(join(remind, 'ctl-result.json'), JSON.stringify({ v: 1, seq: 1, ok: true, detail: '已弹 2 屏', at: new Date().toISOString() }), 'utf8');
  const pv = await previewPromise;
  const pvBody = await pv.json();
  check('C8 预览写 ctl.json 并等到回执', pv.status === 200 && pvBody.ok === true && JSON.parse(readFileSync(join(remind, 'ctl.json'), 'utf8')).cmd === 'preview', JSON.stringify(pvBody));

  const st0 = await (await fetch(base + '/api/remindme/state')).json();
  check('C9 state 只给汇总（空 state 也能返回数组）', st0 && Array.isArray(st0.spaces), JSON.stringify(st0).slice(0, 80));

  // 夹具：真实 state 形态——alerted / pushed 是按 id 的对象，baseline 是数组
  const spaceKey = resolve(space).replace(/\\+$/, '').toLowerCase();
  const fixture = { version: 1, spaces: {} };
  fixture.spaces[spaceKey] = {
    alerted: { '0001': '2026-12-08T10:00:00Z', '0003': '2026-12-08T10:05:00Z' },
    baseline: ['0001'],
    lastTotal: 3,
    pushed: { '0003': '2026-12-08T10:05:01Z' },
  };
  writeFileSync(join(remind, 'state.json'), JSON.stringify(fixture, null, 2), 'utf8');
  const st = await (await fetch(base + '/api/remindme/state')).json();
  const row = (st.spaces || []).find((x) => x.space === spaceKey);
  check('C9b 对象形态的 alerted 计数非零', !!row && row.alertedCount === 2, JSON.stringify(st).slice(0, 120));
  check('C9c baseline 按数组计数', !!row && row.baselineCount === 1, JSON.stringify(row));
  check('C9d recent 取到已提醒编号', !!row && row.recent.includes('0003'), JSON.stringify(row && row.recent));
  check('C9e 不泄漏大表（无 alerted 原对象）', !!row && !('alerted' in row) && !('pushed' in row), 'raw table leaked');

  const hashBefore = hashDir(space);
  await fetch(base + '/api/space?p=' + encodeURIComponent(space));
  await fetch(base + '/api/spaces');
  const hashAfter = hashDir(space);
  check('C10 通道只读：调用前后空间指纹一致', hashBefore === hashAfter, hashBefore.slice(0, 12) + ' vs ' + hashAfter.slice(0, 12));

  const rv = await fetch(base + '/api/remindme/settings/revert', { method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: '{}' });
  const reverted = JSON.parse(readFileSync(settingsPath, 'utf8'));
  check('C11 回滚恢复到上一版', rv.status === 200 && reverted.soundSeconds === 6, String(reverted.soundSeconds));

  // ---- 页面加空间：扫描 + 校验 ----
  const scan = await fetch(base + '/api/spaces/scan', { method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ root: tmp }) });
  const scanBody = await scan.json();
  check('C12 扫描找到协作空间', scan.status === 200 && (scanBody.candidates || []).some((c) => c.endsWith('spaceA')), JSON.stringify(scanBody).slice(0, 120));

  const cfg2 = await (await fetch(base + '/api/remindme/settings')).json();
  const addOk = await fetch(base + '/api/remindme/settings', { method: 'PUT', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ revision: cfg2.revision, settings: { spaces: [space] } }) });
  check('C13 保存空间列表成功', addOk.status === 200, String(addOk.status));

  const cfg3 = await (await fetch(base + '/api/remindme/settings')).json();
  const addBad = await fetch(base + '/api/remindme/settings', { method: 'PUT', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ revision: cfg3.revision, settings: { spaces: [space, join(tmp, 'nope')] } }) });
  const addBadBody = await addBad.json();
  const stillOne = JSON.parse(readFileSync(settingsPath, 'utf8')).spaces.length === 1;
  check('C14 不可达空间被拒且文件未变', addBad.status === 400 && stillOne && JSON.stringify(addBadBody).includes('CHANNEL.log'), JSON.stringify(addBadBody).slice(0, 120));

  // ---- SSE 实时推送 ----
  const sse = await (async () => {
    const res = await fetch(base + '/api/events');
    const ct = res.headers.get('content-type') || '';
    const reader = res.body.getReader();
    const dec = new TextDecoder();
    let buf = '';
    let triggered = false;
    const deadline = Date.now() + 8000;
    while (Date.now() < deadline) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += dec.decode(value, { stream: true });
      if (!triggered && buf.indexOf('event: ready') >= 0) {
        triggered = true;
        writeFileSync(join(space, 'agents connection', 'CHANNEL.log'),
          '2026-12-08T11:00:00Z | 0011 | operator' + String.fromCharCode(0x2192) + 'reviewer | sse | sse-test.md' + '\n',
          { flag: 'a' });
      }
      if (buf.indexOf('event: dirty') >= 0) break;
    }
    try { await reader.cancel(); } catch (e) { }
    return { ct: ct, buf: buf, triggered: triggered };
  })();
  check('C15 SSE 头与 ready 事件', sse.ct.includes('text/event-stream') && sse.buf.indexOf('event: ready') >= 0, sse.ct);
  check('C16 CHANNEL.log 变更推送 dirty', sse.buf.indexOf('event: dirty') >= 0 && sse.buf.indexOf('spaceA') >= 0, sse.buf.slice(0, 160));

  // ---- M1：开协作向导 K1–K5 ----
  const templateDir = join(root, 'collab-template');
  const newSpace = join(tmp, 'newspace');
  const fingerprintPreset = hashDir(space);

  const r1 = await fetch(base + '/api/kickoff/render', {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token },
    body: JSON.stringify({ templateDir: templateDir, spaceDir: newSpace, task: '把 X 做成 Y', codeDir: join(tmp, 'code') }),
  });
  const k1 = await r1.json();
  const both = (k1.operatorText || '') + '\n' + (k1.reviewerText || '');
  const noPlaceholder = both.indexOf('{templateDir}') < 0 && both.indexOf('{spaceDir}') < 0 && both.indexOf('{task}') < 0 && both.indexOf('这次要放协作的空目录') < 0;
  check('K1 两段文本填实占位且无残留', r1.status === 200 && both.includes(templateDir) && both.includes(newSpace) && both.includes('把 X 做成 Y') && noPlaceholder, JSON.stringify(k1).slice(0, 160));
  check('K1b 代码目录写进操作员段', (k1.operatorText || '').includes('代码目录：' + join(tmp, 'code')), 'missing codeDir line');

  const p1 = await fetch(base + '/api/kickoff/prepare', {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token },
    body: JSON.stringify({ spaceDir: newSpace, createScaffold: true }),
  });
  const k2 = await p1.json();
  const chan = join(newSpace, 'agents connection', 'CHANNEL.log');
  const p1files = existsSync(join(newSpace, 'agents connection', 'channel.ps1'));
  check('K2 prepare 建通道脚手架', p1.status === 200 && existsSync(chan) && p1files && (k2.created || []).length > 0, JSON.stringify(k2).slice(0, 160));
  const noRunState = !existsSync(join(newSpace, 'agents connection', '.channel.lock')) && !existsSync(join(newSpace, 'agents connection', '.offset-operator'));
  check('K2b 不复制锁/游标/心跳', noRunState, 'run-state copied');

  const p2 = await fetch(base + '/api/kickoff/prepare', {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token },
    body: JSON.stringify({ spaceDir: space, createScaffold: true }),
  });
  check('K2c 已有信件的空间拒绝脚手架覆盖（409）', p2.status === 409, String(p2.status));

  const r2 = await fetch(base + '/api/kickoff/render', {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token },
    body: JSON.stringify({ templateDir: templateDir, spaceDir: space, task: '仅生成话术' }),
  });
  check('K3 render 不改动已有空间', r2.status === 200 && hashDir(space) === fingerprintPreset, 'fingerprint changed');

  const cfg4 = await (await fetch(base + '/api/remindme/settings')).json();
  const addBoth = await fetch(base + '/api/remindme/settings', { method: 'PUT', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ revision: cfg4.revision, settings: { spaces: [space, newSpace] } }) });
  const cfg5 = await (await fetch(base + '/api/remindme/settings')).json();
  check('K4 新空间可加入监听（同一 settings）', addBoth.status === 200 && cfg5.settings.spaces.length === 2, JSON.stringify(cfg5.settings.spaces));

  const guard1 = await fetch(base + '/api/kickoff/prepare', { method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ spaceDir: templateDir, createScaffold: true }) });
  const guard2 = await fetch(base + '/api/kickoff/render', { method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: JSON.stringify({ templateDir: templateDir, spaceDir: 'relative/path', task: 'x' }) });
  check('K5 路径守卫：模板目录 / 相对路径都被拒', guard1.status === 400 && guard2.status === 400, String(guard1.status) + '/' + String(guard2.status));

  // ---- 提醒器健康 / 一键启动 ----
  const alive = join(remind, 'alive');
  const h0 = await (await fetch(base + '/api/remindme/health')).json();
  check('D1 没有心跳文件 -> 未运行', h0.running === false, JSON.stringify(h0));

  writeFileSync(alive, new Date().toISOString(), 'utf8');
  const h1 = await (await fetch(base + '/api/remindme/health')).json();
  check('D2 心跳新鲜 -> 运行中', h1.running === true && h1.ageSec <= 2, JSON.stringify(h1));

  const old = new Date(Date.now() - 60000);
  utimesSync(alive, old, old);
  const h2 = await (await fetch(base + '/api/remindme/health')).json();
  check('D3 心跳过期（60 秒前）-> 未运行', h2.running === false && h2.ageSec >= 55, JSON.stringify(h2));

  writeFileSync(alive, new Date().toISOString(), 'utf8');
  const s1 = await fetch(base + '/api/remindme/start', { method: 'POST', headers: { 'content-type': 'application/json', 'x-hub-token': token }, body: '{}' });
  const s1j = await s1.json();
  check('D4 已在跑时不重复启动', s1.status === 200 && s1j.already === true, JSON.stringify(s1j).slice(0, 120));

  const s2 = await fetch(base + '/api/remindme/start', { method: 'POST', headers: { 'content-type': 'application/json' }, body: '{}' });
  check('D5 启动接口要 token', s2.status === 403, String(s2.status));
} catch (e) {
  fail++; console.log('[FAIL] 异常 :: ' + e.message);
} finally {
  child.kill();
  rmSync(tmp, { recursive: true, force: true });
}

console.log('SUMMARY pass=' + pass + ' fail=' + fail);
process.exit(fail > 0 ? 1 : 0);