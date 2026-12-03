import AsyncStorage from '@react-native-async-storage/async-storage';
import { useSyncExternalStore } from 'react';

import type { App, Probe, Transmission } from '../../modules/enlace';

export type Pc = { id: string; name: string; url: string; hostId: string; apps: App[]; transmission?: Transmission };
export type Settings = {
  fps: number;
  mbps: number;
  transport: 'auto' | 'tcp';
  color: 'auto' | '444' | '420';
  capture: boolean;
  sensitivity: number;
  naturalScroll: boolean;
  stats: boolean;
};
type State = { ready: boolean; pcs: Pc[]; settings: Settings; probe: (Probe & { os: string }) | null };

const KEY = 'enlace.v1';
let state: State = {
  ready: false,
  pcs: [],
  settings: { fps: 0, mbps: 100, transport: 'tcp', color: 'auto', capture: true, sensitivity: 1, naturalScroll: true, stats: false },
  probe: null,
};
const listeners = new Set<() => void>();

export function update(patch: Partial<State>) {
  state = { ...state, ...patch };
  listeners.forEach((l) => l());
  const { ready, ...saved } = state;
  if (ready) AsyncStorage.setItem(KEY, JSON.stringify(saved)).catch(() => {});
}

export const get = () => state;
export const setSettings = (s: Partial<Settings>) => update({ settings: { ...state.settings, ...s } });

export function savePc(pc: Pc) {
  const known = state.pcs.some((p) => p.id === pc.id);
  update({ pcs: known ? state.pcs.map((p) => (p.id === pc.id ? pc : p)) : [...state.pcs, pc] });
}

export const removePc = (id: string) => update({ pcs: state.pcs.filter((p) => p.id !== id) });

export async function load() {
  let saved: Partial<State> = {};
  try {
    saved = JSON.parse((await AsyncStorage.getItem(KEY)) ?? '{}');
  } catch {
    // Datos ilegibles: se empieza de cero.
  }
  update({ pcs: saved.pcs ?? [], probe: saved.probe ?? null, settings: { ...state.settings, ...saved.settings }, ready: true });
}

export function useStore(): State {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    get,
    get,
  );
}
