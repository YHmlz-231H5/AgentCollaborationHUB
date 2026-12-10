import { useCallback, useEffect, useRef, useState } from 'react';
import { getSpace, listSpaces, remindmeHealth, startRemindme } from './api';
import type { Letter, SpaceDetail, SpaceSummary } from './types';
import SettingsPanel from './components/SettingsPanel';
import KickoffPanel from './components/KickoffPanel';

// SSE 负责实时刷新；这个间隔只是兜底（EventSource 断线或不支持时）
const FALLBACK_REFRESH_MS = 60000;

// 索引行里的时间是 UTC（…Z），展示时转成本机时区
function fmtTime(at: string): string {
  const t = Date.parse(at);
  if (Number.isNaN(t)) return at;
  const d = new Date(t);
  const p = (n: number) => String(n).padStart(2, '0');
  return (d.getMonth() + 1) + '-' + p(d.getDate()) + ' ' + p(d.getHours()) + ':' + p(d.getMinutes());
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

  const entries = detail ? detail.entries.slice().reverse() : [];

  return (
    <div className="app">
      <header>
        <h1>协作看板</h1>
        <span className="meta">
          {connError ? connError : '空间 ' + spaces.length + ' 个 · 只读 · revision ' + revision}
        </span>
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
      </header>

      <main>
        <aside>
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
              className={'space' + (s.path === activePath ? ' on' : '')}
              role="button"
              tabIndex={0}
              onClick={() => setActivePath(s.path)}
              onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setActivePath(s.path); } }}
            >
              <div className="n">{s.name}</div>
              <div className="s">
                <span className={'badge b-' + s.status.key}>{s.status.label}</span>
                <span> {s.count} 封 · {s.activeMin === null ? '-' : s.activeMin + ' 分钟前'}</span>
              </div>
            </div>
          ))}
        </aside>

        <section className="col">
          {detail ? (
            <>
              <h2>
                {detail.name}
                <span className={'badge b-' + detail.status.key}>{detail.status.label}</span>
              </h2>
              <div className="kv">
                <span>信件 <b>{detail.entries.length}</b></span>
                <span>本单时长 <b>{detail.durationMin} 分钟</b></span>
                <span>最近活动 <b>{detail.activeMin === null ? '-' : detail.activeMin + ' 分钟前'}</b></span>
              </div>
              {entries.map((e) => (
                <div
                  key={e.file}
                  className={'row' + (letter?.file === e.file ? ' on' : '')}
                  role="button"
                  tabIndex={0}
                  onClick={() => setLetter(e)}
                  onKeyDown={(ev) => { if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); setLetter(e); } }}
                >
                  <span className="id">{e.id}</span>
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

        <section className="col">
          {letter ? <pre>{letter.body || '（空）'}</pre> : <div className="empty">选一封信</div>}
        </section>
      </main>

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
