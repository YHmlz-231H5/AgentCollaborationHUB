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
