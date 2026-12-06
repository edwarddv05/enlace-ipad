import AsyncStorage from '@react-native-async-storage/async-storage';
import { useSyncExternalStore } from 'react';

import Enlace, { type App, type PcApp, type PcWindow, type WindowsState } from '../../modules/enlace';
import { probe } from './connect';
import { get as getStore, type Pc } from './store';

/**
 * El modo ventanas visto desde la app. Las peticiones al PC son pocas y solo
 * cuando hacen falta: la lista de ventanas al conectar y al refrescar a mano;
 * los programas, una vez (quedan guardados en el iPad) y al refrescar.
 */
type W = {
  pcId: string | null;
  hub: WindowsState;
  windows: PcWindow[];
  /** La lista ya llego al menos una vez en esta conexion. */
  listed: boolean;
  listing: boolean;
  thumbs: Record<number, string>;
  apps: PcApp[] | null;
  appsLoading: boolean;
};

let w: W = {
  pcId: null,
  hub: { state: 'idle', message: '' },
  windows: [],
  listed: false,
  listing: false,
  thumbs: {},
  apps: null,
  appsLoading: false,
};
const listeners = new Set<() => void>();
const set = (patch: Partial<W>) => {
  w = { ...w, ...patch };
  listeners.forEach((l) => l());
};

let appsBuffer: PcApp[] = [];
let wasReady = false;

Enlace.addListener('onWindowsState', (e) => {
  const ready = e.state === 'ready';
  set({ hub: e });
  // Cada conexion lista pide las ventanas una vez.
  if (ready && !wasReady) {
    set({ listing: true });
    Enlace.windowsList(true).catch(() => set({ listing: false }));
  }
  if (!ready && e.state !== 'connecting') set({ listing: false, appsLoading: false });
  wasReady = ready;
});
Enlace.addListener('onWindowsList', (e) => set({ windows: e.windows, listed: true, listing: false }));
Enlace.addListener('onWindowsThumb', (e) => {
  if (e.jpeg) set({ thumbs: { ...w.thumbs, [e.id]: e.jpeg } });
});
Enlace.addListener('onWindowsGone', (e) => {
  const { [e.id]: _, ...thumbs } = w.thumbs;
  set({ windows: w.windows.filter((x) => x.id !== e.id), thumbs });
});
Enlace.addListener('onWindowsApps', (e) => {
  appsBuffer = appsBuffer.concat(e.apps);
  if (!e.done) return;
  const apps = appsBuffer.sort((a, b) => a.name.localeCompare(b.name, 'es'));
  appsBuffer = [];
  set({ apps, appsLoading: false });
  if (w.pcId) AsyncStorage.setItem(appsKey(w.pcId), JSON.stringify(apps)).catch(() => {});
});

const appsKey = (pcId: string) => `enlace.apps.${pcId}`;

const pick = (apps: App[]) => apps.find((a) => /virtual display/i.test(a.name)) ?? apps.find((a) => a.name.toLowerCase() === 'desktop');
const nativeKey = (pcId: string) => `enlace.native.${pcId}`;
const nativeApps = new Map<string, App>();

/**
 * La pantalla virtual del host nativo de MoonlightWeb (el lienzo), aunque el
 * PC use Apollo para el escritorio. Se pregunta una vez y queda guardada.
 */
async function canvasApp(pc: Pc, fresh = false): Promise<App> {
  if (!fresh) {
    const mem = nativeApps.get(pc.id);
    if (mem) return mem;
    const disk = await AsyncStorage.getItem(nativeKey(pc.id)).catch(() => null);
    if (disk) {
      const a = JSON.parse(disk) as App;
      nativeApps.set(pc.id, a);
      return a;
    }
    if (pc.transmission === 'moonlightweb') {
      const a = pick(pc.apps);
      if (a) return a;
    }
  }
  const a = pick(await Enlace.apps(pc.url, 'moonlightweb'));
  if (!a) throw new Error('MoonlightWeb no ofrece su pantalla virtual en este PC.');
  nativeApps.set(pc.id, a);
  AsyncStorage.setItem(nativeKey(pc.id), JSON.stringify(a)).catch(() => {});
  return a;
}

/** Tras un error, la siguiente conexion vuelve a preguntar por la pantalla virtual. */
export function forgetCanvas(pcId: string) {
  nativeApps.delete(pcId);
  AsyncStorage.removeItem(nativeKey(pcId)).catch(() => {});
}

export async function connect(pc: Pc, fresh = false) {
  const app = await canvasApp(pc, fresh);
  if (w.pcId !== pc.id) {
    set({ pcId: pc.id, windows: [], thumbs: {}, listed: false, apps: null });
    AsyncStorage.getItem(appsKey(pc.id))
      .then((v) => {
        if (v && w.pcId === pc.id && !w.apps) set({ apps: JSON.parse(v) });
      })
      .catch(() => {});
  }
  const s = getStore().settings;
  let chroma444 = s.color === '444';
  if (s.color === 'auto') {
    const p = await probe();
    chroma444 = p.ok && p.hardware;
  }
  await Enlace.windowsConnect({
    url: pc.url,
    hostId: pc.hostId,
    host: app.host,
    hostOs: app.hostOs ?? '',
    appId: app.id,
    fps: s.fps,
    kbps: s.mbps * 1000,
    tcpOnly: s.transport === 'tcp',
    chroma444,
    scale: s.windowScale,
    sensitivity: s.sensitivity,
    naturalScroll: s.naturalScroll,
  });
}

export const disconnect = () => Enlace.windowsDisconnect();

export function refreshList() {
  if (w.hub.state !== 'ready' || w.listing) return;
  set({ listing: true });
  Enlace.windowsList(true).catch(() => set({ listing: false }));
}

/** Los programas: los guardados si los hay; al PC solo si faltan o se pide. */
export function loadApps(force = false) {
  if (w.appsLoading || (w.apps && !force) || w.hub.state !== 'ready') return;
  appsBuffer = [];
  set({ appsLoading: true });
  Enlace.windowsApps().catch(() => set({ appsLoading: false }));
}

export const open = (win: PcWindow) => Enlace.windowsOpen(win);
export const launch = (app: PcApp) => Enlace.windowsLaunch(app.path);
export const quit = (id: number) => Enlace.windowsQuit(id);

export function useWindows(): W {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => w,
    () => w,
  );
}

export const getWindows = () => w;

/** Al abrir la app, el estado real del modo ventanas (puede seguir abierto). */
Enlace.windowsState()
  .then((st) => set({ hub: st }))
  .catch(() => {});
