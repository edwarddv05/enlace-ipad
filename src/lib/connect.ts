import { Alert, Platform } from 'react-native';

import Enlace, { type App, type End } from '../../modules/enlace';
import { get, type Pc, type Settings, update } from './store';

export const errorCode = (e: unknown) => String((e as { code?: unknown })?.code ?? '');
export const errorText = (e: unknown) => (e instanceof Error ? e.message : String(e));

const ask = (title: string, message: string, ok: string) =>
  new Promise<boolean>((done) =>
    Alert.alert(title, message, [
      { text: 'Cancelar', style: 'cancel', onPress: () => done(false) },
      { text: ok, onPress: () => done(true) },
    ]),
  );

/** Repite la accion una vez si el usuario aprueba el certificado propio del PC. */
export async function withCertificate<T>(url: string, f: () => Promise<T>): Promise<T> {
  try {
    return await f();
  } catch (e) {
    const code = errorCode(e);
    if (!code.startsWith('cert:')) throw e;
    const fp = code.slice(5);
    const yes = await ask(
      'Certificado del PC',
      `Este PC usa un certificado propio. Apruébalo solo si estás en tu red y la huella coincide con la del PC:\n\n${fp}`,
      'Aprobar',
    );
    if (!yes) throw new Error('No se aprobó el certificado del PC.');
    await Enlace.trust(url, fp);
    return f();
  }
}

/** Una vez por version de iPadOS: ¿este iPad muestra 4:4:4 de verdad? */
export async function probe() {
  const os = String(Platform.Version);
  const known = get().probe;
  if (known?.os === os) return known;
  const p = { ...(await Enlace.probe444()), os };
  update({ probe: p });
  return p;
}

/**
 * Los ajustes de una conexion. El color y la nitidez solo se eligen al
 * conectar: los del modo ahorro cuentan si esta puesto en Siempre.
 */
export async function quality(s: Settings) {
  const always = s.saver.mode === 'always';
  // En automatico, solo por hardware: por software no llegaria a 60 fps.
  let chroma444 = s.color === '444';
  if (always && s.saver.color === '420') chroma444 = false;
  else if (s.color === 'auto') {
    const p = await probe();
    chroma444 = p.ok && p.hardware;
  }
  return {
    chroma444,
    scale: always ? Math.min(s.saver.windowScale, s.windowScale) : s.windowScale,
    saver: { mode: s.saver.mode, kbps: s.saver.mbps * 1000, fps: s.saver.fps, qp: s.saver.qp, audioKbps: s.saver.audio },
  };
}

export async function stream(pc: Pc, app: App): Promise<End> {
  const s = get().settings;
  const { chroma444, saver } = await quality(s);
  return Enlace.start({
    url: pc.url,
    hostId: pc.hostId,
    host: app.host,
    hostOs: app.hostOs ?? '',
    appId: app.id,
    quitDesktopOnExit: /virtual display/i.test(app.name) || app.name.toLowerCase() === 'desktop',
    fps: s.fps,
    kbps: s.mbps * 1000,
    tcpOnly: s.transport === 'tcp',
    chroma444,
    capture: s.capture,
    sensitivity: s.sensitivity,
    naturalScroll: s.naturalScroll,
    stats: s.stats,
    saver,
  });
}
