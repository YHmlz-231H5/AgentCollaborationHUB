import { useCallback, useEffect, useRef, useState } from 'react';
import { getSpace, getSettings, listSpaces, remindmeHealth, saveSettings, startRemindme } from './api';
import type { Letter, SpaceDetail, SpaceSummary } from './types';
import ReactMarkdown from 'react-markdown';
import remarkGfm from 'remark-gfm';
import SettingsPanel from './components/SettingsPanel';
import KickoffPanel from './components/KickoffPanel';

// SSE 负责实时刷新；这个间隔只是兜底（EventSource 断线或不支持时）
const FALLBACK_REFRESH_MS = 60000;

// 三栏宽度：可拖、可收起，记在 localStorage
type Layout = { left: number; mid: number; leftHidden: boolean; midHidden: boolean; rightHidden: boolean };
const DEFAULT_LAYOUT: Layout = { left: 264, mid: 520, leftHidden: false, midHidden: false, rightHidden: false };
const LAYOUT_KEY = 'hub.layout.v1';

function loadLayout(): Layout {
  try {
    const raw = localStorage.getItem(LAYOUT_KEY);
    if (!raw) return DEFAULT_LAYOUT;
    const v = JSON.parse(raw);
    return {
      left: Math.max(160, Number(v.left) || DEFAULT_LAYOUT.left),
      mid: Math.max(200, Number(v.mid) || DEFAULT_LAYOUT.mid),
      leftHidden: !!v.leftHidden,
      midHidden: !!v.midHidden,
      rightHidden: !!v.rightHidden,
    };
  } catch { return DEFAULT_LAYOUT; }
}

// 索引行里的时间是 UTC（…Z），展示时转成本机时区
// 角色缩写：取前两个字母；广播保留 all
// 长路径只显示尾部（父目录 + 空间名），完整路径放 title 里
function shortPath(p: string): string {
  if (!p) return '';
  const parts = p.split(/[\\/]+/).filter(Boolean);
  if (parts.length <= 2) return p;
  return '…\\' + parts.slice(-2).join('\\');
}

function shortRole(name: string): string {
  if (!name) return '?';
  if (name === 'all') return 'all';
  return name.slice(0, 2).toLowerCase();
}

function fmtTime(at: string): string {
  const t = Date.parse(at);
  if (Number.isNaN(t)) return at;
  const d = new Date(t);
  const p = (n: number) => String(n).padStart(2, '0');
  return (d.getMonth() + 1) + '-' + p(d.getDate()) + ' ' + p(d.getHours()) + ':' + p(d.getMinutes());
}

function fmtDur(m: number): string {
  if (!m) return '0 分钟';
  if (m < 60) return m + ' 分钟';
  const h = Math.floor(m / 60); const r = m % 60;
  return r ? h + ' 小时 ' + r + ' 分' : h + ' 小时';
}

function IconMail() {
  return (
    <svg className="ico" viewBox="0 0 16 16" aria-hidden="true">
      <rect x="1.6" y="3.4" width="12.8" height="9.2" rx="1.4" />
      <path d="M2.2 4.6 8 8.8l5.8-4.2" />
    </svg>
  );
}

function IconClock() {
  return (
    <svg className="ico" viewBox="0 0 16 16" aria-hidden="true">
      <circle cx="8" cy="8" r="5.9" />
      <path d="M8 4.7V8l2.3 1.4" />
    </svg>
  );
}

function fmtAgo(min: number): string {
  if (min < 1) return '刚刚';
  if (min < 60) return min + ' 分钟前';
  if (min < 1440) return Math.floor(min / 60) + ' 小时前';
  return Math.floor(min / 1440) + ' 天前';
}

function fmtStamp(ms: number | null): string {
  if (!ms) return '—';
  return fmtTime(new Date(ms).toISOString());
}

export default function App() {
  const [spaces, setSpaces] = useState<SpaceSummary[]>([]);
  const [revision, setRevision] = useState('');
  const [activePath, setActivePath] = useState<string | null>(null);
  const [detail, setDetail] = useState<SpaceDetail | null>(null);
  const [letter, setLetter] = useState<Letter | null>(null);
  const [cfgOpen, setCfgOpen] = useState(false);
  const [kickOpen, setKickOpen] = useState(false);
  const [connError, setConnError] = useState('');
  const [live, setLive] = useState(false);
  const [rmRunning, setRmRunning] = useState<boolean | null>(null);
  const [rmBusy, setRmBusy] = useState(false);
  const activeRef = useRef<string | null>(null);
  const [layout, setLayout] = useState<Layout>(loadLayout);
  const [dragging, setDragging] = useState<'left' | 'mid' | null>(null);
  const [copiedPath, setCopiedPath] = useState<string | null>(null);
  const [spaceMenu, setSpaceMenu] = useState<{ path: string; left: number; top: number } | null>(null);
  const closeMenuTimer = useRef<number | null>(null);
  const [addOpen, setAddOpen] = useState(false);
  const [addVal, setAddVal] = useState('');
  const [addErr, setAddErr] = useState('');
  const [renameFor, setRenameFor] = useState<string | null>(null);
  const [renameVal, setRenameVal] = useState('');
  const [renameErr, setRenameErr] = useState('');
  const [dragPath, setDragPath] = useState<string | null>(null);
  const dragPathRef = useRef<string | null>(null);
  const dragOrderRef = useRef<string[]>([]);
  const spacesRef = useRef<SpaceSummary[]>([]);
  spacesRef.current = spaces;

  const loadSpaces = useCallback(async () => {
    try {
      const d = await listSpaces();
      setSpaces(d.spaces);
      setRevision(d.revision);
      setConnError('');
      setActivePath((cur) => cur ?? d.spaces[0]?.path ?? null);
    } catch (e: any) {
      setConnError(e.message || '连不上服务');
    }
  }, []);

  const loadDetail = useCallback(async (path: string) => {
    try {
      const d = await getSpace(path);
      setDetail(d.space);
    } catch (e: any) {
      setDetail(null);
      setConnError(e.message || '读空间失败');
    }
  }, []);

  const refreshRemindme = useCallback(async () => {
    try { setRmRunning((await remindmeHealth()).running); } catch { setRmRunning(null); }
  }, []);

  useEffect(() => {
    void loadSpaces();
    void refreshRemindme();
    const t = setInterval(() => void loadSpaces(), FALLBACK_REFRESH_MS);
    const r = setInterval(() => void refreshRemindme(), 10000);
    return () => { clearInterval(t); clearInterval(r); };
  }, [loadSpaces, refreshRemindme]);

  const onStartRemindme = async () => {
    setRmBusy(true);
    try {
      await startRemindme();
    } catch { /* 失败下面统一刷新状态 */ }
    await refreshRemindme();
    setRmBusy(false);
  };

  // SSE：CHANNEL.log / settings / state 一变就刷（合并 150ms，避免抖动）
  useEffect(() => {
    let timer: number | undefined;
    const es = new EventSource('/api/events');
    es.addEventListener('ready', () => setLive(true));
    es.addEventListener('dirty', () => {
      setLive(true);
      window.clearTimeout(timer);
      timer = window.setTimeout(() => {
        void loadSpaces();
        if (activeRef.current) void loadDetail(activeRef.current);
      }, 150);
    });
    es.onerror = () => setLive(false);  // EventSource 会自己重连（服务端 retry: 3000）
    return () => {
      window.clearTimeout(timer);
      es.close();
    };
  }, [loadSpaces, loadDetail]);

  useEffect(() => {
    activeRef.current = activePath;
    if (!activePath) return;
    void loadDetail(activePath);
    setLetter(null);
    const t = setInterval(() => void loadDetail(activePath), FALLBACK_REFRESH_MS);
    return () => clearInterval(t);
  }, [activePath, loadDetail]);

  useEffect(() => {
    try { localStorage.setItem(LAYOUT_KEY, JSON.stringify(layout)); } catch { /* 隐私模式忽略 */ }
  }, [layout]);

  // 拖动分隔条：左右各一条，双击收起/展开
  const beginDrag = (e: React.PointerEvent, col: 'left' | 'mid') => {
    e.preventDefault();
    const startX = e.clientX;
    const startW = col === 'left' ? layout.left : layout.mid;
    setDragging(col);
    const move = (ev: PointerEvent) => {
      const w = Math.max(160, Math.min(window.innerWidth - 360, startW + (ev.clientX - startX)));
      setLayout((l) => (col === 'left' ? { ...l, left: w, leftHidden: false } : { ...l, mid: w, midHidden: false }));
    };
    const up = () => {
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', up);
      setDragging(null);
    };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
  };

  const toggleCol = (col: 'left' | 'mid' | 'right') => {
    setLayout((l) => {
      if (col === 'left') return { ...l, leftHidden: !l.leftHidden };
      if (col === 'mid') return { ...l, midHidden: !l.midHidden };
      return { ...l, rightHidden: !l.rightHidden };
    });
  };

  // 右栏收起时，中间栏吃掉剩余宽度
  const midCol = layout.rightHidden ? 'minmax(0, 1fr)' : (layout.midHidden ? '0' : layout.mid + 'px');
  const rightCol = layout.rightHidden ? '0' : 'minmax(0, 1fr)';

  const gridCols =
    (layout.leftHidden ? 0 : layout.left) + 'px 6px ' + midCol + ' 6px ' + rightCol;

  // 从列表移除：只改 remindme/settings.json 的 spaces，不动磁盘文件
  const onRemoveSpace = async (path: string, name: string) => {
    const ok = window.confirm(
      '从看板移除「' + name + '」？\n\n' +
      '只从提醒器监听列表（settings.spaces）移除，不删除磁盘上的任何文件；之后可在「提醒器设置 → 监听空间」里重新加回。'
    );
    if (!ok) return;
    try {
      const cfg = await getSettings();
      const next = cfg.settings.spaces.filter((p) => p !== path);
      if (next.length === cfg.settings.spaces.length) { void loadSpaces(); return; }
      await saveSettings(cfg.revision, { spaces: next });
      if (activePath === path) { setActivePath(null); setDetail(null); setLetter(null); }
      await loadSpaces();
    } catch (e: any) {
      if (e.status === 409) alert('配置刚被别的程序改了，请再点一次移除。');
      else alert('移除失败：' + (e.payload?.error || e.message));
      void loadSpaces();
    }
  };

  // 三点「⋯」悬浮弹窗：固定定位（不被 aside 的滚动裁掉）
  const holdSpaceMenu = () => {
    if (closeMenuTimer.current) { window.clearTimeout(closeMenuTimer.current); closeMenuTimer.current = null; }
  };
  const openSpaceMenu = (el: HTMLElement, path: string) => {
    holdSpaceMenu();
    if (renameFor && renameFor !== path) setRenameFor(null);
    const r = el.getBoundingClientRect();
    const W = 248; const H = 232;
    const left = Math.max(8, Math.min(r.right - W, window.innerWidth - W - 8));
    let top = r.bottom + 4;
    if (top + H > window.innerHeight - 8) top = Math.max(8, r.top - H - 4);
    setSpaceMenu({ path, left, top });
  };
  const closeSpaceMenuSoon = () => {
    if (renameFor) return; // 重命名进行中：别因鼠标移出把输入框关了
    holdSpaceMenu();
    closeMenuTimer.current = window.setTimeout(() => setSpaceMenu(null), 160);
  };
  const copyPath = async (p: string) => {
    try {
      await navigator.clipboard.writeText(p);
      setCopiedPath(p);
      window.setTimeout(() => setCopiedPath((c) => (c === p ? null : c)), 1500);
    } catch {
      window.prompt('复制路径：', p);
    }
  };

  // 重命名：在 ⋯ 悬浮窗内直接输入（不再用浏览器 prompt）；留空 = 恢复目录名
  const beginRename = (path: string, current: string) => {
    setRenameFor(path);
    setRenameVal(current);
    setRenameErr('');
  };
  const submitRename = async (path: string) => {
    const name = renameVal.trim().slice(0, 40);
    try {
      const cfg = await getSettings();
      const map: Record<string, string> = Object.assign({}, cfg.settings.spaceNames || {});
      if (name) map[path] = name; else delete map[path];
      await saveSettings(cfg.revision, { spaceNames: map });
      setRenameFor(null); setRenameVal(''); setRenameErr('');
      setSpaceMenu(null);
      await loadSpaces();
      if (activePath === path) void loadDetail(path);
    } catch (e: any) {
      setRenameErr(e.status === 409 ? '配置刚被别的程序改了，请再点一次确定。' : ('重命名失败：' + (e.payload?.error || e.message)));
    }
  };

  // 左栏「＋ 添加空间」：粘贴路径 → 同一份 settings.spaces（服务端会校验有没有 CHANNEL.log）
  const submitAddSpace = async () => {
    const p = addVal.trim().replace(/^"|"$/g, '').replace(/[\\/]+$/, '');
    if (!p) { setAddErr('路径不能为空'); return; }
    try {
      const cfg = await getSettings();
      if (cfg.settings.spaces.includes(p)) { setAddErr('这个空间已经在列表里了。'); return; }
      await saveSettings(cfg.revision, { spaces: [...cfg.settings.spaces, p] });
      setAddOpen(false); setAddVal(''); setAddErr('');
      await loadSpaces();
      setActivePath(p);
    } catch (e: any) {
      setAddErr(e.payload?.errors?.join('；') || e.payload?.error || e.message || '添加失败');
    }
  };
  // 拖拽换位：拖动中即时 reorder，松手才落盘（PUT spaces 顺序）
  const onCardDragStart = (e: React.DragEvent, path: string) => {
    if (renameFor) { e.preventDefault(); return; }
    if ((e.target as HTMLElement).closest('button, .space-more-wrap')) { e.preventDefault(); return; }
    dragPathRef.current = path;
    dragOrderRef.current = spacesRef.current.map((x) => x.path);
    setDragPath(path);
    e.dataTransfer.effectAllowed = 'move';
    e.dataTransfer.setData('text/plain', path);
  };
  const onCardDragOver = (e: React.DragEvent, overPath: string) => {
    e.preventDefault();
    const from = dragPathRef.current;
    if (!from || from === overPath) return;
    setSpaces((list) => {
      const i = list.findIndex((x) => x.path === from);
      const j = list.findIndex((x) => x.path === overPath);
      if (i < 0 || j < 0 || i === j) return list;
      const next = list.slice();
      const [it] = next.splice(i, 1);
      next.splice(j, 0, it);
      spacesRef.current = next;
      return next;
    });
  };
  const onCardDragEnd = () => {
    const from = dragPathRef.current;
    dragPathRef.current = null;
    setDragPath(null);
    if (!from) return;
    const before = dragOrderRef.current.join('\n');
    const after = spacesRef.current.map((x) => x.path).join('\n');
    if (before === after) return;
    void (async () => {
      try {
        await saveSettings(revision, { spaces: spacesRef.current.map((x) => x.path) });
        await loadSpaces();
      } catch (e: any) {
        if (e.status === 409) alert('配置刚被别的程序改了，请再拖一次。');
        else alert('保存排序失败：' + (e.payload?.error || e.message));
        void loadSpaces();
      }
    })();
  };

  const entries = detail ? detail.entries.slice().reverse() : [];

  return (
    <div className="app">
      <header>
        <div className="hdr-left">
          <h1>协作看板</h1>
          <span className="meta">
            {connError ? connError : '空间 ' + spaces.length + ' 个 · 只读 · revision ' + revision}
          </span>
        </div>
        <div className="hdr-center">
        <div className="col-toggles" role="group" aria-label="分栏显示">
          <button
            className={'col-toggle' + (layout.leftHidden ? '' : ' on')}
            aria-pressed={!layout.leftHidden}
            onClick={() => toggleCol('left')}
            title={layout.leftHidden ? '显示空间栏' : '隐藏空间栏'}
          >空间</button>
          <button
            className={'col-toggle' + (layout.midHidden ? '' : ' on')}
            aria-pressed={!layout.midHidden}
            onClick={() => toggleCol('mid')}
            title={layout.midHidden ? '显示流水栏' : '隐藏流水栏'}
          >流水</button>
          <button
            className={'col-toggle' + (layout.rightHidden ? '' : ' on')}
            aria-pressed={!layout.rightHidden}
            onClick={() => toggleCol('right')}
            title={layout.rightHidden ? '显示信件栏' : '隐藏信件栏'}
          >信件</button>
        </div>
        </div>
        <div className="hdr-right">
        <span className={'live' + (live ? ' on' : '')} title={live ? 'SSE 实时刷新中' : 'SSE 未连上，退回 60 秒轮询'}>
          <i />{live ? '实时' : '轮询'}
        </span>
        {rmRunning === null ? (
          <span className="live" title="查不到提醒器状态"><i />提醒器 ?</span>
        ) : rmRunning ? (
          <span className="live on" title="提醒器在跑（心跳正常）"><i />提醒器运行中</span>
        ) : (
          <span className="live off" title="提醒器没在跑：ask/blocked 不会全屏">
            <i />提醒器未运行
            <button className="mini" onClick={onStartRemindme} disabled={rmBusy}>{rmBusy ? '启动中…' : '启动'}</button>
          </span>
        )}
        <button className="primary" onClick={() => setKickOpen(true)}>开一轮协作</button>
        <button onClick={() => setCfgOpen(true)}>提醒器设置</button>
        </div>
      </header>

      <main style={{ gridTemplateColumns: gridCols }}>
        <aside className={layout.leftHidden ? 'hidden' : ''}>
          {spaces.length === 0 && (
            <div className="empty">
              <div>还没有空间。</div>
              <button onClick={() => setKickOpen(true)}>开一轮协作</button>
              <div className="sub">或到「提醒器设置 → 监听空间」粘贴路径 / 扫描添加</div>
            </div>
          )}
          {spaces.map((s) => (
            <div
              key={s.path}
              className={'space' + (s.path === activePath ? ' on' : '') + (dragPath === s.path ? ' dragging' : '')}
              role="button"
              tabIndex={0}
              draggable
              onDragStart={(e) => onCardDragStart(e, s.path)}
              onDragOver={(e) => onCardDragOver(e, s.path)}
              onDragEnd={onCardDragEnd}
              onClick={() => setActivePath(s.path)}
              onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setActivePath(s.path); } }}
            >
              <div className="space-head">
                <span
                  className="n"
                  title={s.path + ' · 双击改名'}
                  onDoubleClick={(e) => {
                    e.stopPropagation();
                    const wrap = (e.currentTarget.parentElement as HTMLElement | null)?.querySelector('.space-more-wrap') as HTMLElement | null;
                    if (wrap) openSpaceMenu(wrap, s.path);
                    beginRename(s.path, s.name);
                  }}
                >{s.name}</span>
                <span
                  className="space-more-wrap"
                  onClick={(ev) => ev.stopPropagation()}
                  onMouseEnter={(ev) => openSpaceMenu(ev.currentTarget as HTMLElement, s.path)}
                  onMouseLeave={closeSpaceMenuSoon}
                >
                  <button
                    className="space-more"
                    type="button"
                    title="更多信息"
                    aria-label={'更多信息：' + s.name}
                    onClick={(ev) => { ev.stopPropagation(); if (spaceMenu?.path === s.path) setSpaceMenu(null); else openSpaceMenu(ev.currentTarget.parentElement as HTMLElement, s.path); }}
                  >⋯</button>
                </span>
              </div>
              <div className="s">
                <span className={'badge b-' + s.status.key}>{s.status.label}</span>
                <span className="cnt" title={'来信 ' + s.count + ' 封'} aria-label={'来信 ' + s.count + ' 封'}><IconMail /><b>{s.count}</b></span>
                <span
                  className="ago"
                  title={s.activeMin === null ? '无来信' : '上一封 ' + fmtAgo(s.activeMin) + (s.lastAt ? '（' + fmtStamp(s.lastAt) + '）' : '')}
                  aria-label={s.activeMin === null ? '无来信' : '上一封 ' + fmtAgo(s.activeMin)}
                ><IconClock />{s.activeMin === null ? '—' : fmtAgo(s.activeMin)}</span>
              </div>
            </div>
          ))}
          <div className="space-addbox">
            {addOpen ? (
              <>
                <input
                  className="space-addinput"
                  autoFocus
                  value={addVal}
                  placeholder="粘贴协作空间路径（含 agents connection）"
                  aria-label="新协作空间路径"
                  onChange={(e) => setAddVal(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter') { e.preventDefault(); void submitAddSpace(); }
                    if (e.key === 'Escape') { setAddOpen(false); setAddErr(''); }
                  }}
                />
                {addErr && <div className="space-adderr">{addErr}</div>}
                <div className="space-addrow">
                  <button type="button" className="space-addbtn" onClick={() => void submitAddSpace()}>添加</button>
                  <button type="button" className="space-addbtn" onClick={() => { setAddOpen(false); setAddErr(''); }}>取消</button>
                </div>
              </>
            ) : (
              <button type="button" className="space-addbtn" onClick={() => { setAddOpen(true); setAddVal(''); setAddErr(''); }}>＋ 添加空间</button>
            )}
          </div>
        </aside>

        <div
          className={'splitter' + (dragging === 'left' ? ' on' : '')}
          role="separator"
          aria-orientation="vertical"
          title="拖动调整宽度 · 双击收起/展开"
          onPointerDown={(e) => beginDrag(e, 'left')}
          onDoubleClick={() => toggleCol('left')}
        />

        <section className={'col' + (layout.midHidden ? ' hidden' : '')}>
          {detail ? (
            <>
              <h2>
                {detail.name}
                <span className={'badge b-' + detail.status.key}>{detail.status.label}</span>
              </h2>
              <div className="detail-path" title="协作空间路径">{detail.path}</div>
              <div className="kv">
                <span>信件 <b>{detail.entries.length}</b></span>
                <span>本单时长 <b>{detail.durationMin} 分钟</b></span>
                <span>上一封 <b>{detail.activeMin === null ? '-' : fmtAgo(detail.activeMin)}</b></span>
              </div>
              {entries.map((e) => (
                <div
                  key={e.file}
                  className={'row from-' + String(e.from).toLowerCase() + (letter?.file === e.file ? ' on' : '')}
                  role="button"
                  tabIndex={0}
                  title={e.from + ' → ' + e.to + ' · ' + fmtTime(e.at) + '（UTC ' + e.at + '）'}
                  onClick={() => { setLetter(e); setLayout((l) => (l.rightHidden ? { ...l, rightHidden: false } : l)); }}
                  onKeyDown={(ev) => { if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); setLetter(e); setLayout((l) => (l.rightHidden ? { ...l, rightHidden: false } : l)); } }}
                >
                  <span className="id">{e.id}</span>
                  <span className={'dir' + (String(e.to).toLowerCase() === 'all' ? ' dir-all' : '')}>
                    {shortRole(e.from)}<i>{String(e.to).toLowerCase() === 'all' ? '⇢' : '→'}</i>{shortRole(e.to)}
                  </span>
                  <span className={'type t-' + e.type}>{e.type}</span>
                  <span className="title">{e.title}</span>
                  <span className="time" title={e.at}>{fmtTime(e.at)}</span>
                </div>
              ))}
            </>
          ) : (
            <div className="empty">选一个空间</div>
          )}
        </section>

        <div
          className={'splitter' + (dragging === 'mid' ? ' on' : '')}
          role="separator"
          aria-orientation="vertical"
          title="拖动调整宽度 · 双击收起/展开"
          onPointerDown={(e) => beginDrag(e, 'mid')}
          onDoubleClick={() => toggleCol('mid')}
        />

        <section className={'col letter-col' + (layout.rightHidden ? ' hidden' : '') + (letter ? ' has-letter' : '')}>
          {letter ? (
            <>
              <div className="letter-head">
                <span className="id">{letter.id}</span>
                <span className={'type t-' + letter.type}>{letter.type}</span>
                <span className="title">{letter.title}</span>
                <button className="ghost" onClick={() => setLetter(null)} title="关闭这封信（回到未选状态）">×</button>
              </div>
              <article className="md">
                <ReactMarkdown remarkPlugins={[remarkGfm]}>{letter.body || '（空）'}</ReactMarkdown>
              </article>
            </>
          ) : (
            <div className="empty">选一封信</div>
          )}
        </section>
      </main>

      {spaceMenu && (() => {
        const s = spaces.find((x) => x.path === spaceMenu.path);
        if (!s) return null;
        return (
          <div
            className="space-pop"
            style={{ left: spaceMenu.left, top: spaceMenu.top }}
            onClick={(ev) => ev.stopPropagation()}
            onMouseEnter={holdSpaceMenu}
            onMouseLeave={closeSpaceMenuSoon}
          >
            <div className="pop-path">{s.path}</div>
            {renameFor === s.path ? (
              <div className="pop-rename">
                <input
                  className="pop-rename-input"
                  autoFocus
                  value={renameVal}
                  maxLength={40}
                  placeholder="输入新名字（留空 = 恢复原名）"
                  aria-label="空间新名字"
                  onChange={(ev) => setRenameVal(ev.target.value)}
                  onKeyDown={(ev) => {
                    if (ev.key === 'Enter') { ev.preventDefault(); void submitRename(s.path); }
                    if (ev.key === 'Escape') { ev.preventDefault(); setRenameFor(null); setRenameErr(''); setSpaceMenu(null); }
                  }}
                />
                {renameErr && <div className="pop-rename-err">{renameErr}</div>}
                <div className="pop-actions">
                  <button type="button" className="pop-btn" onClick={() => void submitRename(s.path)}>确定</button>
                  <button type="button" className="pop-btn" onClick={() => { setRenameFor(null); setRenameErr(''); setSpaceMenu(null); }}>取消</button>
                </div>
                <div className="pop-hint">留空 = 恢复目录名 · Enter 确定 · Esc 取消</div>
              </div>
            ) : (
              <>
                <div className="pop-actions">
                  <button type="button" className="pop-btn" onClick={() => beginRename(s.path, s.name)}>
                    重命名
                  </button>
                  <button type="button" className="pop-btn" onClick={() => void copyPath(s.path)}>
                    {copiedPath === s.path ? '已复制' : '复制路径'}
                  </button>
                  <button type="button" className="pop-btn danger" onClick={() => { setSpaceMenu(null); void onRemoveSpace(s.path, s.name); }}>
                    移出列表
                  </button>
                </div>
                <div className="pop-rows">
                  <div><span>本单时长</span><b>{fmtDur(s.durationMin)}</b></div>
                  <div><span>首封</span><b>{fmtStamp(s.firstAt)}</b></div>
                  <div><span>上一封</span><b>{fmtStamp(s.lastAt)}</b></div>
                  <div><span>最近编号</span><b>{s.last || '—'}</b></div>
                  <div><span>求助/阻塞</span><b>{s.pending} 封</b></div>
                </div>
              </>
            )}
          </div>
        );
      })()}

      {cfgOpen && <SettingsPanel onClose={() => setCfgOpen(false)} />}
      {kickOpen && (
        <KickoffPanel
          onClose={() => setKickOpen(false)}
          onCreated={() => { void loadSpaces(); }}
          defaultSpace={activePath}
        />
      )}
    </div>
  );
}
