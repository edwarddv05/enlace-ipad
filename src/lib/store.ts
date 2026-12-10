import AsyncStorage from '@react-native-async-storage/async-storage';
import { useSyncExternalStore } from 'react';

import type { App, Probe, Transmission } from '../../modules/enlace';

export type Pc = { id: string; name: string; url: string; hostId: string; apps: App[]; transmission?: Transmission };
/** Lo que gasta como mucho el modo ahorro. */
export type Saver = {
  mode: 'manual' | 'auto' | 'always';
  mbps: number;
  fps: number;
  /** QP minimo del codificador: mas alto, mas compresion. */
  qp: number;
  color: '444' | '420';
  windowScale: number;
  audio: number;
};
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
  saver: Saver;
};
type State = { ready: boolean; version: number; pcs: Pc[]; settings: Settings; probe: (Probe & { os: string }) | null };

/** 2: Automático ya incluye TCP; el "TCP" que trajo por defecto una version anterior vuelve a Automático. */
const VERSION = 2;

const SAVER: Saver = { mode: 'auto', mbps: 8, fps: 30, qp: 24, color: '444', windowScale: 200, audio: 96 };

const KEY = 'enlace.v1';
let state: State = {
  ready: false,
  version: VERSION,
  pcs: [],
  settings: { fps: 0, mbps: 100, transport: 'auto', color: 'auto', capture: true, sensitivity: 1, naturalScroll: true, stats: false, windowScale: 200, appearance: 'auto', saver: SAVER },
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
  const settings = { ...state.settings, ...saved.settings, saver: { ...SAVER, ...saved.settings?.saver } };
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
