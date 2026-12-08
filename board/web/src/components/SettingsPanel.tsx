import { useEffect, useState } from 'react';
import { getSettings, getStateSummary, previewAlert, revertSettings, saveSettings, scanSpaces } from '../api';
import type { RemindSettings } from '../types';

type Msg = { text: string; ok: boolean } | null;

export default function SettingsPanel({ onClose }: { onClose: () => void }) {
  const [settings, setSettings] = useState<RemindSettings | null>(null);
  const [revision, setRevision] = useState('');
  const [msg, setMsg] = useState<Msg>(null);
  const [busy, setBusy] = useState(false);
  const [summary, setSummary] = useState<{ space: string; alertedCount: number; baselineCount: number; recent: string[] }[]>([]);
  const [spaceInput, setSpaceInput] = useState('');
  const [scanList, setScanList] = useState<string[]>([]);
  const [picked, setPicked] = useState<string[]>([]);
  const [scanBusy, setScanBusy] = useState(false);

  const load = async () => {
    try {
      const d = await getSettings();
      setSettings(d.settings);
      setRevision(d.revision);
      setMsg(null);
      try { setSummary((await getStateSummary()).spaces); } catch { /* 汇总拿不到不影响主流程 */ }
    } catch (e: any) {
      setMsg({ text: '读配置失败：' + e.message, ok: false });
    }
  };

  useEffect(() => { void load(); }, []);

  const patch = (p: Partial<RemindSettings>) =>
    setSettings((s) => (s ? { ...s, ...p } : s));

  const setSpaces = (list: string[]) => setSettings((s) => (s ? { ...s, spaces: list } : s));

  const addSpace = (p: string) => {
    const path = p.trim();
    if (!path || !settings) return;
    if (settings.spaces.includes(path)) { setMsg({ text: '这个空间已经在列表里了。', ok: false }); return; }
    setSpaces([...settings.spaces, path]);
    setMsg({ text: '已加入列表，记得点「保存」生效（保存时服务端会校验 CHANNEL.log 可达）。', ok: true });
  };

  const removeSpace = (p: string) => {
    if (!settings) return;
    setSpaces(settings.spaces.filter((x) => x !== p));
    setMsg({ text: '已从列表移除，保存后生效。', ok: true });
  };

  const doScan = async () => {
    setScanBusy(true);
    try {
      const d = await scanSpaces(spaceInput.trim());
      setScanList(d.candidates);
      setPicked(d.candidates);
      setMsg({ text: d.candidates.length ? '找到 ' + d.candidates.length + ' 个，勾选后加入。' : '这个目录下 4 层内没找到协作空间。', ok: d.candidates.length > 0 });
    } catch (e: any) {
      setMsg({ text: '扫描失败：' + e.message, ok: false });
    } finally {
      setScanBusy(false);
    }
  };

  const addPicked = () => {
    if (!settings) return;
    const merged = [...settings.spaces];
    for (const p of picked) if (!merged.includes(p)) merged.push(p);
    setSpaces(merged);
    setScanList([]);
    setPicked([]);
    setMsg({ text: '已加入 ' + picked.length + ' 个，保存后生效。', ok: true });
  };

  const onSave = async () => {
    if (!settings) return;
    setBusy(true);
    try {
      const d = await saveSettings(revision, settings);
      setRevision(d.revision);
      setMsg({ text: '已保存，提醒器 0.5 秒内生效。', ok: true });
    } catch (e: any) {
      if (e.status === 409) setMsg({ text: '配置已被其他程序（托盘菜单？）改动，关掉重开再改。', ok: false });
      else if (e.status === 400) setMsg({ text: '校验失败：' + ((e.payload?.errors || [e.message]).join('；')), ok: false });
      else setMsg({ text: '保存失败：' + e.message, ok: false });
    } finally {
      setBusy(false);
    }
  };

  const onPreview = async () => {
    setBusy(true);
    setMsg({ text: '正在请求预览…', ok: true });
    try {
      const d = await previewAlert({ type: 'ask', title: '预览：这是一条假数据', detail: ['用来看字号、配色与多屏'] });
      setMsg({ text: '预览已弹出（' + (d.detail || 'ok') + '）。按 Esc 关闭。', ok: true });
    } catch (e: any) {
      setMsg({ text: '预览失败：' + (e.payload?.error || e.message) + '（提醒器在跑吗？）', ok: false });
    } finally {
      setBusy(false);
    }
  };

  const onRevert = async () => {
    setBusy(true);
    try {
      await revertSettings();
      await load();
      setMsg({ text: '已回滚到上一版。', ok: true });
    } catch (e: any) {
      setMsg({ text: '回滚失败：' + e.message, ok: false });
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="overlay" onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div className="card">
        <h2>提醒器设置</h2>
        <p className="hint">写入 remindme/settings.json（唯一事实源）。保存后提醒器热重载，无需重启。</p>
        {!settings ? (
          <div className="empty">读取中…</div>
        ) : (
          <div className="grid">
            <label>监听空间</label>
            <div className="spaces-edit">
              {settings.spaces.length === 0 && <div className="hint">还没有空间。直接粘贴路径添加，或用「扫描」在某个根目录下找。</div>}
              {settings.spaces.map((p) => (
                <div className="spacerow" key={p}>
                  <span className="path">{p}</span>
                  <button onClick={() => removeSpace(p)}>移除</button>
                </div>
              ))}
              <div className="addrow">
                <input type="text" value={spaceInput} placeholder="协作空间绝对路径（含 agents connection 的目录）"
                  onChange={(e) => setSpaceInput(e.target.value)} />
                <button onClick={() => addSpace(spaceInput)}>添加</button>
                <button onClick={doScan} disabled={scanBusy || !spaceInput.trim()}>扫描</button>
              </div>
              {scanList.length > 0 && (
                <div className="scanlist">
                  {scanList.map((p) => (
                    <label key={p}>
                      <input type="checkbox" checked={picked.includes(p)}
                        onChange={(e) => setPicked(e.target.checked ? [...picked, p] : picked.filter((x) => x !== p))} />
                      <span>{p}</span>
                    </label>
                  ))}
                  <button className="primary" onClick={addPicked}>加入选中</button>
                </div>
              )}
            </div>

            <label htmlFor="f-screens">屏幕</label>
            <select id="f-screens" value={settings.screens} onChange={(e) => patch({ screens: e.target.value as RemindSettings['screens'] })}>
              <option value="all">所有屏幕</option>
              <option value="current">当前屏幕</option>
            </select>

            <label htmlFor="f-sound">响铃秒数</label>
            <input id="f-sound" type="number" min={0} max={60} value={settings.soundSeconds}
              onChange={(e) => patch({ soundSeconds: Number(e.target.value) })} />

            <label htmlFor="f-vol">音量 %</label>
            <input id="f-vol" type="number" min={0} max={200} value={settings.volumePercent}
              onChange={(e) => patch({ volumePercent: Number(e.target.value) })} />

            <label>提醒类型</label>
            <div className="checks">
              {(['ask', 'blocked'] as const).map((t) => (
                <label key={t}>
                  <input type="checkbox" checked={settings.alertTypes.includes(t)}
                    onChange={(e) => patch({
                      alertTypes: e.target.checked
                        ? [...settings.alertTypes, t]
                        : settings.alertTypes.filter((x) => x !== t),
                    })} />
                  {' '}{t}
                </label>
              ))}
            </div>

            <label htmlFor="f-snooze">稍后分钟</label>
            <input id="f-snooze" type="number" min={0} max={1440} value={settings.snoozeMinutes}
              onChange={(e) => patch({ snoozeMinutes: Number(e.target.value) })} />

            <label htmlFor="f-quiet">安静时段</label>
            <input id="f-quiet" type="text" placeholder="12:00-13:00 或留空" value={settings.quietHours}
              onChange={(e) => patch({ quietHours: e.target.value })} />

            <label htmlFor="f-poll">兜底轮询秒</label>
            <input id="f-poll" type="number" min={5} max={300} value={settings.pollSeconds}
              onChange={(e) => patch({ pollSeconds: Number(e.target.value) })} />

            <label htmlFor="f-push">推送</label>
            <select id="f-push" value={settings.pushProvider} onChange={(e) => patch({ pushProvider: e.target.value as RemindSettings['pushProvider'] })}>
              <option value="none">不推送</option>
              <option value="ntfy">ntfy</option>
              <option value="bark">Bark</option>
            </select>

            <label htmlFor="f-pushurl">推送地址</label>
            <input id="f-pushurl" type="text" placeholder="https://…" value={settings.pushUrl}
              onChange={(e) => patch({ pushUrl: e.target.value })} />

            <label htmlFor="f-pushkey">推送 key</label>
            <input id="f-pushkey" type="password" placeholder="Bark 的 key，可留空" value={settings.pushKey}
              onChange={(e) => patch({ pushKey: e.target.value })} />
          </div>
        )}

        <details className="summary">
          <summary>提醒器状态（汇总）</summary>
          {summary.length === 0 ? (
            <div className="hint">还没有已提醒记录。</div>
          ) : (
            summary.map((s) => (
              <div key={s.space} className="sumrow">
                <div className="path">{s.space}</div>
                <div className="cnt">已提醒 {s.alertedCount} · 基线 {s.baselineCount}</div>
                <div className="recent">最近：{s.recent.length ? s.recent.join('、') : '—'}</div>
              </div>
            ))
          )}
        </details>

        {msg && <div className={'msg' + (msg.ok ? ' ok' : ' bad')}>{msg.text}</div>}

        <div className="foot">
          <button onClick={onRevert} disabled={busy || !settings}>恢复上一次</button>
          <button onClick={onPreview} disabled={busy}>预览全屏提醒</button>
          <button onClick={onClose}>关闭</button>
          <button className="primary" onClick={onSave} disabled={busy || !settings}>保存</button>
        </div>
      </div>
    </div>
  );
}
