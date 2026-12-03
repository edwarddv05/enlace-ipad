import { requireNativeModule } from 'expo';

export type App = { id: number; name: string; host: string; hostName: string };
export type End = {
  reason: 'user' | 'background' | 'error' | 'pin' | 'identity' | 'takeover' | 'revoked' | 'host-ended' | 'lost';
  message: string;
};
export type Probe = { ok: boolean; contrast: number; format: string; hardware: boolean; error: string };
export type StartOptions = {
  pcId: string;
  url: string;
  hostId: string;
  host: string;
  appId: number;
  /** 0 = lo que admita la pantalla. */
  fps: number;
  kbps: number;
  chroma444: boolean;
  capture: boolean;
  sensitivity: number;
  naturalScroll: boolean;
  stats: boolean;
};

type Native = {
  pair(url: string, pin: string, name: string): Promise<string>;
  apps(url: string): Promise<App[]>;
  trust(url: string, fingerprint: string): Promise<void>;
  forget(url: string, hostId: string): Promise<void>;
  configureFileClipboard(pcId: string, invitation: string): Promise<void>;
  forgetFileClipboard(pcId: string): Promise<void>;
  probe444(): Promise<Probe>;
  start(options: StartOptions): Promise<End>;
};

export default requireNativeModule<Native>('Enlace');
