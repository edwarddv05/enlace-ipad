import { requireNativeModule } from 'expo';

export type App = { id: number; name: string; host: string; hostName: string; hostOs?: string };
export type Transmission = 'auto' | 'apollo' | 'moonlightweb';
export type End = {
  reason: 'user' | 'background' | 'error' | 'pin' | 'identity' | 'takeover' | 'revoked' | 'host-ended' | 'lost';
  message: string;
};
export type Probe = { ok: boolean; contrast: number; format: string; hardware: boolean; error: string };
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
};

type Native = {
  pair(url: string, pin: string, name: string): Promise<string>;
  apps(url: string, transmission: Transmission): Promise<App[]>;
  trust(url: string, fingerprint: string): Promise<void>;
  forget(url: string, hostId: string): Promise<void>;
  probe444(): Promise<Probe>;
  start(options: StartOptions): Promise<End>;
};

export default requireNativeModule<Native>('Enlace');
