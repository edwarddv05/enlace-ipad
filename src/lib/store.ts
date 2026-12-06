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
  /** Modo ventanas: pixeles del PC por punto del iPad, en %. */
  windowScale: number;
  /** Claro, oscuro o lo que diga el sistema. */
  appearance: 'auto' | 'light' | 'dark';
};
type State = { ready: boolean; version: number; pcs: Pc[]; settings: Settings; probe: (Probe & { os: string }) | null };

/** 2: Automático ya incluye TCP; el "TCP" que trajo por defecto una version anterior vuelve a Automático. */
const VERSION = 2;

const KEY = 'enlace.v1';
let state: State = {
  ready: false,
  version: VERSION,
  pcs: [],
  settings: { fps: 0, mbps: 100, transport: 'auto', color: 'auto', capture: true, sensitivity: 1, naturalScroll: true, stats: false, windowScale: 200, appearance: 'auto' },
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
  const settings = { ...state.settings, ...saved.settings };
  if ((saved.version ?? 1) < 2) settings.transport = 'auto';
  update({ pcs: saved.pcs ?? [], probe: saved.probe ?? null, settings, version: VERSION, ready: true });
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
