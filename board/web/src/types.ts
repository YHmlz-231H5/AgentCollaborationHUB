export type LetterType = 'task' | 'progress' | 'review' | 'verdict' | 'proposal' | 'ask' | 'decision' | 'ack' | 'blocked' | 'missing' | string;

export interface Letter {
  id: string;
  at: string;
  from: string;
  to: string;
  topic: string;
  file: string;
  type: LetterType;
  title: string;
  detail: string[];
  exists: boolean;
  body?: string;
}

export interface SpaceStatus {
  key: 'waiting' | 'review' | 'active' | 'stale' | 'idle';
  label: string;
}

export interface SpaceSummary {
  path: string;
  name: string;
  status: SpaceStatus;
  count: number;
  durationMin: number;
  activeMin: number | null;
  pending: number;
  last: string | null;
  firstAt: number | null;
  lastAt: number | null;
}

export interface SpaceDetail extends Omit<SpaceSummary, 'count' | 'last'> {
  entries: Letter[];
  firstAt: number | null;
  lastAt: number | null;
}

export interface RemindSettings {
  version: number;
  spaces: string[];
  screens: 'all' | 'current';
  soundSeconds: number;
  chimeIntervalMs: number;
  volumePercent: number;
  alertTypes: string[];
  snoozeMinutes: number;
  quietHours: string;
  autoStart: boolean;
  pausedUntil: string;
  pushProvider: 'none' | 'ntfy' | 'bark';
  pushUrl: string;
  pushKey: string;
  pollSeconds: number;
  /** 自定义空间名：path -> 显示名（可选，旧 settings 没有这个键） */
  spaceNames?: Record<string, string>;
}
