import { NativeModule, requireNativeModule } from 'expo';

export type App = { id: number; name: string; host: string; hostName: string; hostOs?: string };
export type Transmission = 'auto' | 'apollo' | 'moonlightweb';
export type End = {
  reason: 'user' | 'background' | 'error' | 'pin' | 'identity' | 'takeover' | 'revoked' | 'host-ended' | 'lost';
  message: string;
};
export type Probe = { ok: boolean; contrast: number; format: string; hardware: boolean; error: string };
/** El modo ahorro: lo que gasta como mucho mientras esta activo. */
export type SaverOptions = { mode: 'manual' | 'auto' | 'always'; kbps: number; fps: number; qp: number; audioKbps: number };
export type StartOptions = {
  url: string;
  hostId: string;
  host: string;
  hostOs: string;
  appId: number;
  quitDesktopOnExit: boolean;
  /** 0 = lo que admita la pantalla. */
  fps: number;
  kbps: number;
  tcpOnly: boolean;
  chroma444: boolean;
  capture: boolean;
  sensitivity: number;
  naturalScroll: boolean;
  stats: boolean;
  saver: SaverOptions;
};

export type WindowsOptions = {
  url: string;
  hostId: string;
  host: string;
  hostOs: string;
  appId: number;
  fps: number;
  kbps: number;
  tcpOnly: boolean;
  chroma444: boolean;
  /** Pixeles del PC por punto del iPad, en %. 200 = nitido. */
  scale: number;
  saver: SaverOptions;
  sensitivity: number;
  naturalScroll: boolean;
};
export type WindowsStateName = 'idle' | 'connecting' | 'ready' | 'paused' | 'error';
export type WindowsState = {
  state: WindowsStateName;
  message: string;
  reason?: string;
  open?: number[];
  url?: string;
  host?: string;
  /** El modo ahorro esta activo, y el PC lo admite. */
  saver?: boolean;
  saverSupported?: boolean;
};
/** Una ventana del PC tal como la cuenta EnlacePC. */
export type PcWindow = {
  id: number;
  title: string;
  app: string;
  exe?: string;
  /** PNG en base64. */
  icon?: string;
  /** Ya esta abierta en el iPad. */
  open?: boolean;
  minimized?: boolean;
};
export type PcApp = { name: string; path: string; icon?: string };

type Events = {
  onWindowsState(e: WindowsState): void;
  onWindowsList(e: { windows: PcWindow[] }): void;
  onWindowsThumb(e: { id: number; jpeg: string; w: number; h: number }): void;
  onWindowsApps(e: { apps: PcApp[]; done: boolean }): void;
  onWindowsGone(e: { id: number }): void;
};

declare class Native extends NativeModule<Events> {
  pair(url: string, pin: string, name: string): Promise<string>;
  apps(url: string, transmission: Transmission): Promise<App[]>;
  trust(url: string, fingerprint: string): Promise<void>;
  forget(url: string, hostId: string): Promise<void>;
  probe444(): Promise<Probe>;
  start(options: StartOptions): Promise<End>;
  windowsConnect(options: WindowsOptions): Promise<void>;
  windowsDisconnect(): Promise<void>;
  windowsState(): Promise<WindowsState>;
  windowsSaver(on: boolean): Promise<void>;
  windowsList(thumbs: boolean): Promise<void>;
  windowsApps(): Promise<void>;
  windowsLaunch(path: string): Promise<void>;
  windowsQuit(id: number): Promise<void>;
  windowsOpen(window: PcWindow): Promise<void>;
}

export default requireNativeModule<Native>('Enlace');
