import { useCallback, useEffect, useState } from 'react';
import { getSpace, listSpaces } from './api';
import type { Letter, SpaceDetail, SpaceSummary } from './types';
import SettingsPanel from './components/SettingsPanel';

const REFRESH_MS = 15000;

export default function App() {
  const [spaces, setSpaces] = useState<SpaceSummary[]>([]);
  const [revision, setRevision] = useState('');
  const [activePath, setActivePath] = useState<string | null>(null);
  const [detail, setDetail] = useState<SpaceDetail | null>(null);
  const [letter, setLetter] = useState<Letter | null>(null);
  const [cfgOpen, setCfgOpen] = useState(false);
  const [connError, setConnError] = useState('');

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

  useEffect(() => {
    void loadSpaces();
    const t = setInterval(() => void loadSpaces(), REFRESH_MS);
    return () => clearInterval(t);
  }, [loadSpaces]);

  useEffect(() => {
    if (!activePath) return;
    void loadDetail(activePath);
    setLetter(null);
    const t = setInterval(() => void loadDetail(activePath), REFRESH_MS);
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
        <button onClick={() => setCfgOpen(true)}>提醒器设置</button>
      </header>

      <main>
        <aside>
          {spaces.length === 0 && <div className="empty">还没有空间：点右上角「提醒器设置」→ 监听空间 → 粘贴路径或扫描添加</div>}
          {spaces.map((s) => (
            <div
              key={s.path}
              className={'space' + (s.path === activePath ? ' on' : '')}
              onClick={() => setActivePath(s.path)}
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
                  onClick={() => setLetter(e)}
                >
                  <span className="id">{e.id}</span>
                  <span className={'type t-' + e.type}>{e.type}</span>
                  <span className="title">{e.title}</span>
                  <span className="time">{e.at}</span>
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
    </div>
  );
}
