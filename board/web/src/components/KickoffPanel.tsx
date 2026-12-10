import { useEffect, useState } from 'react';
import { getSettings, kickoffDefaults, kickoffPrepare, kickoffRender, saveSettings } from '../api';

type Msg = { text: string; ok: boolean } | null;

export default function KickoffPanel({ onClose, onCreated, defaultSpace }: { onClose: () => void; onCreated?: (space: string) => void; defaultSpace?: string | null }) {
  const [templateDir, setTemplateDir] = useState('');
  const [templateOk, setTemplateOk] = useState(false);
  const [spaceDir, setSpaceDir] = useState('');
  const [task, setTask] = useState('');
  const [codeDir, setCodeDir] = useState('');
  const [createScaffold, setCreateScaffold] = useState(true);
  const [joinWatch, setJoinWatch] = useState(true);
  const [operatorText, setOperatorText] = useState('');
  const [reviewerText, setReviewerText] = useState('');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const [collapsed, setCollapsed] = useState(false);

  useEffect(() => {
    if (defaultSpace) setSpaceDir(defaultSpace);   // 只预填；脚手架仍默认勾上，撞到已有通道会走 409 降级
    void (async () => {
      try {
        const d = await kickoffDefaults();
        setTemplateDir(d.templateDir);
        setTemplateOk(d.templateDirValid);
        if (!d.templateDirValid) setMsg({ text: '没探测到模板目录（缺 提示词-操作员.md），请手动填。', ok: false });
      } catch (e: any) {
        setMsg({ text: '读默认值失败：' + e.message, ok: false });
      }
    })();
  }, [defaultSpace]);

  const copy = async (text: string, label: string) => {
    try {
      await navigator.clipboard.writeText(text);
      setMsg({ text: label + '已复制。', ok: true });
    } catch {
      setMsg({ text: '浏览器拒绝剪贴板，请手动全选复制。', ok: false });
    }
  };

  const onGenerate = async () => {
    setBusy(true);
    setMsg(null);
    try {
      if (!spaceDir.trim()) throw new Error('协作空间路径不能为空');
      if (!task.trim()) throw new Error('任务不能为空');

      let scaffoldNote = '';
      if (createScaffold) {
        try {
          const p = await kickoffPrepare(spaceDir.trim(), true);
          if (p.created && p.created.length) {
            scaffoldNote = '已建通道脚手架：' + p.created.slice(0, 4).join('、') + (p.created.length > 4 ? ' 等' : '') + '。';
          }
        } catch (e: any) {
          if (e.status === 409) scaffoldNote = '该空间已有通道，已跳过复制。';
          else throw e;
        }
      }

      const r = await kickoffRender({ templateDir: templateDir.trim(), spaceDir: spaceDir.trim(), task: task.trim(), codeDir: codeDir.trim() });
      setOperatorText(r.operatorText);
      setReviewerText(r.reviewerText);
      setCollapsed(true);

      if (joinWatch) {
        const cfg = await getSettings();
        if (!cfg.settings.spaces.includes(spaceDir.trim())) {
          await saveSettings(cfg.revision, { spaces: [...cfg.settings.spaces, spaceDir.trim()] });
          onCreated?.(spaceDir.trim());
          setMsg({ text: [scaffoldNote, '已生成并写入监听。先监听再发 ask，历史信不会弹。'].filter(Boolean).join(' '), ok: true });
        } else {
          setMsg({ text: [scaffoldNote, '已生成（该空间已在监听里）。'].filter(Boolean).join(' '), ok: true });
        }
      } else {
        setMsg({ text: [scaffoldNote, '已生成，未改 settings（仅生成话术）。'].filter(Boolean).join(' '), ok: true });
      }
    } catch (e: any) {
      setMsg({ text: '失败：' + (e.payload?.error || e.message), ok: false });
    } finally {
      setBusy(false);
    }
  };

  const hasOutput = !!(operatorText || reviewerText);
  const wid = hasOutput && collapsed;

  return (
    <div className="overlay" onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div className={'card kick-card' + (wid ? ' wide' : '')}>
        <div className="kick-top">
          <h2>开一轮协作</h2>
          <span className="hint inline">选/建空间 → 写任务 → 生成两段开场话，一键复制贴进两个会话。</span>
        </div>

        {wid ? (
          <div className="kick-summary">
            <div className="line"><span className="k">空间</span><span className="v">{spaceDir}</span></div>
            <div className="line"><span className="k">任务</span><span className="v">{task}</span></div>
            <button onClick={() => setCollapsed(false)}>修改</button>
          </div>
        ) : (
          <div className="grid">
            <label htmlFor="k-tpl">协作模板目录</label>
            <div className="kick-row">
              <input id="k-tpl" type="text" value={templateDir} onChange={(e) => setTemplateDir(e.target.value)} />
              <span className={'tag ' + (templateOk ? 'ok' : 'bad')}>{templateOk ? '已探测' : '未校验'}</span>
            </div>

            <label htmlFor="k-space">协作空间</label>
            <input id="k-space" type="text" value={spaceDir} placeholder="绝对路径；已有空间或要新建的目录" onChange={(e) => setSpaceDir(e.target.value)} />

            <label htmlFor="k-task">任务</label>
            <textarea id="k-task" value={task} rows={2} placeholder="一两句话：这次要做成什么" onChange={(e) => setTask(e.target.value)} />

            <label htmlFor="k-code">代码目录（可选）</label>
            <input id="k-code" type="text" value={codeDir} placeholder="不填就写在协作空间里" onChange={(e) => setCodeDir(e.target.value)} />

            <label>选项</label>
            <div className="kick-checks">
              <label><input type="checkbox" checked={createScaffold} onChange={(e) => setCreateScaffold(e.target.checked)} /> 空间还没有通道时，复制一份脚手架</label>
              <label><input type="checkbox" checked={joinWatch} onChange={(e) => setJoinWatch(e.target.checked)} /> 生成后加入提醒器监听</label>
            </div>
          </div>
        )}

        {hasOutput && (
          <div className="kick-out">
            <section className="kick-block">
              <div className="kick-head">
                <span>发给操作员</span>
                <button onClick={() => void copy(operatorText, '操作员段')}>复制</button>
              </div>
              <div className="kick-body"><pre>{operatorText}</pre></div>
            </section>
            <section className="kick-block">
              <div className="kick-head">
                <span>发给审核员</span>
                <button onClick={() => void copy(reviewerText, '审核员段')}>复制</button>
              </div>
              <div className="kick-body"><pre>{reviewerText}</pre></div>
            </section>
          </div>
        )}

        <div className="kick-foot">
          <span className={'msg inline' + (msg && !msg.ok ? ' bad' : msg ? ' ok' : '')}>{msg?.text || ''}</span>
          <span className="hint inline">先加入监听再让 Agent 发 ask；中途才加的历史信不会弹。</span>
          <button onClick={onClose}>关闭</button>
          <button className="primary" onClick={onGenerate} disabled={busy}>{busy ? '生成中…' : (hasOutput ? '重新生成' : '生成开场话')}</button>
        </div>
      </div>
    </div>
  );
}
