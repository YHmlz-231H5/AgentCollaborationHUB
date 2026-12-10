import type { RemindSettings, SpaceDetail, SpaceSummary } from './types';

let token = '';

async function jsonFetch<T>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, init);
  const text = await res.text();
  const data = text ? JSON.parse(text) : {};
  if (!res.ok) {
    const err = new Error((data as any).error || ('HTTP ' + res.status));
    (err as any).status = res.status;
    (err as any).payload = data;
    throw err;
  }
  return data as T;
}

export async function getToken(): Promise<string> {
  if (!token) {
    const d = await jsonFetch<{ token: string }>('/api/session');
    token = d.token;
  }
  return token;
}

export function listSpaces() {
  return jsonFetch<{ spaces: SpaceSummary[]; revision: string }>('/api/spaces');
}

export function getSpace(path: string) {
  return jsonFetch<{ space: SpaceDetail }>('/api/space?p=' + encodeURIComponent(path));
}

export function remindmeHealth() {
  return jsonFetch<{ running: boolean; ageSec: number | null }>('/api/remindme/health');
}

export async function startRemindme() {
  return jsonFetch<{ ok: boolean; already?: boolean; error?: string; ageSec?: number | null }>('/api/remindme/start', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-hub-token': await getToken() },
    body: '{}',
  });
}

export function kickoffDefaults() {
  return jsonFetch<{ templateDir: string; templateDirValid: boolean; remindmeDir: string }>('/api/kickoff/defaults');
}

export async function kickoffPrepare(spaceDir: string, createScaffold: boolean) {
  return jsonFetch<{ ok: boolean; spaceDir: string; created: string[]; skipped: string[] }>('/api/kickoff/prepare', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-hub-token': await getToken() },
    body: JSON.stringify({ spaceDir, createScaffold }),
  });
}

export async function kickoffRender(input: { templateDir: string; spaceDir: string; task: string; codeDir?: string }) {
  return jsonFetch<{ ok: boolean; operatorText: string; reviewerText: string }>('/api/kickoff/render', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-hub-token': await getToken() },
    body: JSON.stringify(input),
  });
}

export async function scanSpaces(root: string) {
  return jsonFetch<{ root: string; candidates: string[] }>('/api/spaces/scan', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-hub-token': await getToken() },
    body: JSON.stringify({ root }),
  });
}

export function getSettings() {
  return jsonFetch<{ settings: RemindSettings; revision: string }>('/api/remindme/settings');
}

export async function saveSettings(revision: string, settings: Partial<RemindSettings>) {
  return jsonFetch<{ ok: boolean; revision: string }>('/api/remindme/settings', {
    method: 'PUT',
    headers: { 'content-type': 'application/json', 'x-hub-token': await getToken() },
    body: JSON.stringify({ revision, settings }),
  });
}

export async function revertSettings() {
  return jsonFetch<{ ok: boolean; revision: string }>('/api/remindme/settings/revert', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-hub-token': await getToken() },
    body: '{}',
  });
}

export async function previewAlert(payload: { type: 'ask' | 'blocked'; title: string; detail: string[] }) {
  return jsonFetch<{ ok: boolean; detail?: string; error?: string }>('/api/remindme/preview', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-hub-token': await getToken() },
    body: JSON.stringify({ payload }),
  });
}

export function getStateSummary() {
  return jsonFetch<{ spaces: { space: string; alertedCount: number; baselineCount: number; recent: string[] }[] }>('/api/remindme/state');
}
