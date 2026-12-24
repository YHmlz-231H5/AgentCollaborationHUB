#!/usr/bin/env node
// P0 静态快照：零依赖。读协作空间 -> 生成 board/out 下的 HTML + JSON。
// 硬约束：本文件只读协作空间，写的只有 --out 目录。
import { readFileSync, writeFileSync, mkdirSync, existsSync, statSync } from 'node:fs';
import { join, resolve, basename } from 'node:path';

const CHDIR = 'agents connection';
const ARROW = '\u2192';

function readIndexLines(logPath) {
  if (!existsSync(logPath)) return [];
  let lines = readFileSync(logPath, 'utf8').split(/\r?\n/).filter(function (l) { return l && !l.startsWith('#'); });
  if (lines.length === 0) return [];
  // 半行：最后一行不以 xxx.md 结尾就丢掉（与 channel/detect 同口径）
  if (!/\|\s*\S+\.md\s*$/.test(lines[lines.length - 1])) {
    if (lines.length === 1) return [];
    lines = lines.slice(0, -1);
  }
  return lines;
}

function parseIndexLine(line) {
  const parts = line.split('|');
  if (parts.length !== 5) return null;
  const id = parts[1].trim();
  if (!/^\d{4,5}$/.test(id)) return null;
  const dir = parts[2].trim().split(ARROW);
  if (dir.length !== 2) return null;
  return { at: parts[0].trim(), id: id, from: dir[0].trim(), to: dir[1].trim(), topic: parts[3].trim(), file: parts[4].trim() };
}

function letterMeta(dir, file) {
  const p = join(dir, file);
  if (!existsSync(p)) return null;
  const lines = readFileSync(p, 'utf8').split(/\r?\n/).slice(0, 100);
  let type = '', title = '', collecting = false;
  const detail = [];
  for (const l of lines) {
    if (!type) { const m = l.match(/type=([a-z][a-z0-9-]*)/i); if (m) type = m[1].toLowerCase(); }
    if (!title && l.startsWith('# ')) title = l.slice(2).trim();
    if (/^##\s*(问题|卡在哪)/.test(l)) { collecting = true; continue; }
    if (collecting) {
      if (/^##\s/.test(l)) break;
      if (l.trim()) detail.push(l.trim());
      if (detail.length >= 2) break;
    }
  }
  return { type: type, title: title, detail: detail, path: p };
}

function heartbeatAge(spacePath, agent) {
  const p = join(spacePath, CHDIR, '.heartbeat-' + agent);
  if (!existsSync(p)) return null;
  return (Date.now() - statSync(p).mtimeMs) / 1000;
}

function buildSpace(spacePath) {
  const dir = join(spacePath, CHDIR);
  const raw = readIndexLines(join(dir, 'CHANNEL.log'));
  const entries = [];
  for (const line of raw) {
    const e = parseIndexLine(line);
    if (!e) continue;
    const meta = letterMeta(dir, e.file);
    entries.push({ id: e.id, at: e.at, from: e.from, to: e.to, topic: e.topic, file: e.file,
      type: meta ? meta.type : 'missing',
      // md 没写 `# ` 标题行（常见于只有元信息行的 ack）→ 用索引 topic 兜底，别显示空标题
      title: meta ? (meta.title || ('（无标题）' + (e.topic ? ' · ' + e.topic : ''))) : '无法解析（md 缺失）',
      detail: meta ? meta.detail : [], exists: !!meta });
  }
  const last = entries.length ? entries[entries.length - 1] : null;
  const firstAt = entries.length ? Date.parse(entries[0].at) : null;
  const lastAt = entries.length ? Date.parse(entries[entries.length - 1].at) : null;
  let status = { key: 'idle', label: '空闲中' };
  if (last) {
    if (last.type === 'ask' || last.type === 'blocked') status = { key: 'waiting', label: '待拍板' };
    else if (last.type === 'review') status = { key: 'review', label: '等审核' };
    else {
      const ages = [heartbeatAge(spacePath, 'operator'), heartbeatAge(spacePath, 'reviewer')].filter(function (x) { return x !== null; });
      if (ages.length === 0) status = { key: 'active', label: '进行中' };
      else if (ages.every(function (a) { return a > 600; })) status = { key: 'stale', label: '断线中' };
      else status = { key: 'active', label: '进行中' };
    }
  }
  return {
    path: spacePath, name: basename(spacePath), dir: dir,
    entries: entries, status: status,
    firstAt: firstAt, lastAt: lastAt,
    durationMin: (firstAt && lastAt) ? Math.max(0, Math.round((lastAt - firstAt) / 60000)) : 0,
    activeMin: lastAt ? Math.max(0, Math.round((Date.now() - lastAt) / 60000)) : null,
    pending: entries.filter(function (e) { return e.type === 'ask' || e.type === 'blocked'; }).length
  };
}

function esc(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function stamp(ms) {
  if (!ms) return '-';
  const d = new Date(ms);
  const p = function (n) { return String(n).padStart(2, '0'); };
  return d.getFullYear() + '-' + p(d.getMonth() + 1) + '-' + p(d.getDate()) + ' ' + p(d.getHours()) + ':' + p(d.getMinutes());
}

const CSS = [
  ':root{--bg:#141414;--panel:#1c1c1c;--line:#2e2e2e;--fg:#e8e8e8;--dim:#9a9a9a;--accent:#f0a03c;--ok:#4caf7d;--warn:#e05a5a;--info:#5b9bd5}',
  '*{box-sizing:border-box}',
  'body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.6 "Segoe UI",system-ui,sans-serif}',
  'header{padding:16px 24px;border-bottom:1px solid var(--line);display:flex;gap:16px;align-items:baseline}',
  'header h1{font-size:16px;margin:0;font-weight:600}',
  'header .meta{color:var(--dim);font-size:12px}',
  'main{padding:16px 24px;max-width:1200px}',
  'section{margin-bottom:24px}',
  'h2{font-size:14px;color:var(--dim);font-weight:600;margin:0 0 8px}',
  '.badge{display:inline-block;padding:2px 8px;border-radius:10px;font-size:12px;margin-left:8px}',
  '.b-waiting{background:rgba(224,90,90,.14);color:#e05a5a}',
  '.b-review{background:rgba(91,155,213,.14);color:#5b9bd5}',
  '.b-active{background:rgba(76,175,125,.14);color:#4caf7d}',
  '.b-stale{background:rgba(154,154,154,.14);color:#9a9a9a}',
  '.b-idle{background:rgba(154,154,154,.14);color:#9a9a9a}',
  '.kv{display:flex;gap:24px;flex-wrap:wrap;color:var(--dim);font-size:13px;margin:8px 0 12px}',
  '.kv b{color:var(--fg);font-weight:600}',
  'details{border:1px solid var(--line);border-radius:8px;margin-bottom:8px;background:var(--panel)}',
  'summary{cursor:pointer;padding:10px 12px;display:flex;gap:12px;align-items:center;list-style:none}',
  'summary::-webkit-details-marker{display:none}',
  '.id{font-family:Consolas,monospace;color:var(--accent)}',
  '.type{font-size:12px;padding:1px 6px;border-radius:6px;background:#2a2a2a;color:var(--dim)}',
  '.t-ask,.t-blocked{background:rgba(224,90,90,.16);color:#e88}',
  '.t-verdict,.t-review{background:rgba(91,155,213,.16);color:#8bd}',
  '.dir{color:var(--dim);font-size:12px}',
  '.title{flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}',
  '.time{color:var(--dim);font-size:12px;font-family:Consolas,monospace}',
  'pre{margin:0;padding:12px;border-top:1px solid var(--line);white-space:pre-wrap;word-break:break-word;font:13px/1.6 Consolas,monospace;color:#cfcfcf}',
  '.empty{color:var(--dim);border:1px dashed var(--line);border-radius:8px;padding:24px;text-align:center}'
].join('\n');

function render(spaces, generatedAt) {
  const h = [];
  h.push('<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">');
  h.push('<title>协作看板 · 快照</title><style>' + CSS + '</style></head><body>');
  h.push('<header><h1>协作看板 · P0 静态快照</h1><span class="meta">生成于 ' + esc(generatedAt) + ' · 只读</span></header>');
  h.push('<main>');
  for (const s of spaces) {
    h.push('<section>');
    h.push('<h2>' + esc(s.name) + '<span class="badge b-' + s.status.key + '">' + esc(s.status.label) + '</span></h2>');
    h.push('<div class="kv"><span>路径 <b>' + esc(s.path) + '</b></span>' +
      '<span>信件 <b>' + s.entries.length + '</b></span>' +
      '<span>本单时长 <b>' + s.durationMin + ' 分钟</b></span>' +
      '<span>最近活动 <b>' + (s.activeMin === null ? '-' : s.activeMin + ' 分钟前') + '</b></span></div>');
    if (s.entries.length === 0) { h.push('<div class="empty">还没有信件。通道文件在，但没有完整索引行。</div>'); }
    for (const e of s.entries.slice().reverse()) {
      h.push('<details><summary><span class="id">' + esc(e.id) + '</span>' +
        '<span class="type t-' + esc(e.type) + '">' + esc(e.type) + '</span>' +
        '<span class="dir">' + esc(e.from) + ' > ' + esc(e.to) + '</span>' +
        '<span class="title">' + esc(e.title) + '</span>' +
        '<span class="time">' + esc(e.at) + '</span></summary>');
      h.push('<pre>' + esc(e.exists ? e.body : '（md 缺失）') + '</pre></details>');
    }
    h.push('</section>');
  }
  h.push('</main></body></html>');
  return h.join('\n');
}

// 把正文塞进条目（渲染前读一次全文；缺失时给占位）
function attachBodies(space) {
  for (const e of space.entries) {
    try { e.body = readFileSync(join(space.dir, e.file), 'utf8').slice(0, 20000); } catch (err) { e.body = ''; e.exists = false; }
  }
}

function main() {
  const args = process.argv.slice(2);
  const spaces = [];
  let outDir = 'board/out';
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--out') { outDir = args[++i]; } else { spaces.push(resolve(args[i])); }
  }
  if (spaces.length === 0) { console.error('用法: node board/tools/snapshot.mjs <协作空间> [...] [--out 目录]'); process.exit(2); }
  const built = spaces.map(buildSpace);
  built.forEach(attachBodies);
  mkdirSync(outDir, { recursive: true });
  const generatedAt = stamp(Date.now());
  writeFileSync(join(outDir, 'snapshot.json'), JSON.stringify({ generatedAt: generatedAt, spaces: built }, null, 2), 'utf8');
  writeFileSync(join(outDir, 'index.html'), render(built, generatedAt), 'utf8');
  console.log('SNAPSHOT ok spaces=' + built.length + ' out=' + outDir);
  for (const s of built) console.log('  ' + s.name + ' entries=' + s.entries.length + ' status=' + s.status.key + ' duration=' + s.durationMin + 'm active=' + s.activeMin + 'm');
}

const invokedDirectly = process.argv[1] && process.argv[1].endsWith('snapshot.mjs');
if (invokedDirectly) main();

export { buildSpace, readIndexLines, parseIndexLine, letterMeta, render };