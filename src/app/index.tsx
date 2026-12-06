import { router, Stack } from 'expo-router';
import { useHeaderHeight } from 'expo-router/react-navigation';
import { SymbolView, type SFSymbol } from 'expo-symbols';
import { useEffect, useRef, useState } from 'react';
import { ActivityIndicator, Alert, AppState, Pressable, ScrollView, StyleSheet, Text, useWindowDimensions, View } from 'react-native';
import Animated from 'react-native-reanimated';

import type { App } from '../../modules/enlace';
import { errorText, stream } from '../lib/connect';
import { Ambient, Glass } from '../lib/glass';
import { Logo } from '../lib/logo';
import { haptic, Pulse, rise } from '../lib/motion';
import { type Pc, useStore } from '../lib/store';
import { type Accent, accent, color, rounded } from '../lib/theme';
import { disconnect, useWindows } from '../lib/windows';

const edit = (id?: string, pin?: boolean) =>
  router.push({ pathname: '/pc', params: { ...(id ? { id } : {}), ...(pin ? { pin: '1' } : {}) } });

type Item = { key: string; title: string; detail: string; icon: SFSymbol; tone: Accent; onPress: () => void; busy?: boolean };

/** Como se presenta cada aplicacion de MoonlightWeb o Apollo. */
function describe(a: App): Omit<Item, 'key' | 'onPress'> {
  if (/virtual display/i.test(a.name))
    return { title: 'Escritorio', detail: 'Todo el PC, a la resolución del iPad', icon: 'macbook.and.ipad', tone: 'desktop' };
  if (a.name.toLowerCase() === 'desktop')
    return { title: 'Pantalla del PC', detail: 'La pantalla principal tal como está', icon: 'display', tone: 'monitor' };
  const n = /^display (\d+)$/i.exec(a.name);
  if (n) return { title: `Monitor ${n[1]}`, detail: 'Una pantalla física del PC', icon: 'display.2', tone: 'monitor' };
  if (/steam|game|juego/i.test(a.name)) return { title: a.name, detail: 'Pantalla completa para juegos', icon: 'gamecontroller.fill', tone: 'game' };
  return { title: a.name, detail: 'Aplicación', icon: 'app.fill', tone: 'neutral' };
}

/** Escritorio primero, luego las demas pantallas, luego juegos. */
const order = (a: App) => (/virtual display/i.test(a.name) ? 0 : a.name.toLowerCase() === 'desktop' ? 2 : /^display/i.test(a.name) ? 3 : 4);

export default function Home() {
  const { ready, pcs } = useStore();
  const win = useWindows();
  const [busy, setBusy] = useState<string | null>(null);
  const running = useRef(false);
  const resume = useRef<{ pc: Pc; app: App } | null>(null);

  const open = async (pc: Pc, app: App) => {
    if (running.current) return;
    running.current = true;
    haptic.tap();
    setBusy(`${pc.id}/${app.host}/${app.id}`);
    try {
      const end = await stream(pc, app);
      if (end.reason === 'background') {
        if (AppState.currentState === 'active') setTimeout(() => open(pc, app), 0);
        else resume.current = { pc, app };
      } else if (end.reason === 'pin') {
        haptic.error();
        Alert.alert(pc.name, end.message);
        edit(pc.id, true);
      } else if (end.reason !== 'user') {
        haptic.error();
        Alert.alert(pc.name, end.message);
      }
    } catch (e) {
      haptic.error();
      Alert.alert(pc.name, errorText(e));
    } finally {
      running.current = false;
      setBusy(null);
    }
  };

  // Al volver a la app, la pantalla del PC se abre sola donde estaba.
  const openRef = useRef(open);
  useEffect(() => {
    openRef.current = open;
  });
  useEffect(() => {
    const sub = AppState.addEventListener('change', (st) => {
      const r = resume.current;
      if (st !== 'active' || !r) return;
      resume.current = null;
      openRef.current(r.pc, r.app);
    });
    return () => sub.remove();
  }, []);

  const windowsPc = win.hub.state !== 'idle' && win.hub.state !== 'error' ? pcs.find((p) => p.id === win.pcId) : undefined;
  const column = useColumn();
  // El hueco de la barra se pone a mano: con el ajuste automatico, al cambiar
  // de alto el contenido (al volver del modo ventanas) el desplazamiento se
  // quedaba en 0 y el titulo acababa debajo de la barra de estado.
  const top = useHeaderHeight();

  return (
    <>
      <Ambient />
      <ScrollView
        style={{ flex: 1 }}
        contentInsetAdjustmentBehavior="never"
        scrollIndicatorInsets={{ top }}
        alwaysBounceVertical={false}
        contentContainerStyle={[s.page, { paddingTop: top + 4 }]}>
        <View style={[s.brand, { width: column }]} accessibilityRole="header" accessibilityLabel="Enlace">
          <Logo size={48} />
          <Text style={s.brandName}>Enlace</Text>
        </View>
        {windowsPc ? <ActiveWindows pc={windowsPc} count={win.hub.open?.length ?? 0} state={win.hub.state} /> : null}
        {ready && pcs.length === 0 ? <Welcome /> : null}
        {pcs.map((pc, i) => (
          <PcBlock key={pc.id} pc={pc} index={i} busy={busy} onOpen={(a) => open(pc, a)} />
        ))}
      </ScrollView>
      <Stack.Toolbar placement="right">
        <Stack.Toolbar.Button icon="gearshape" accessibilityLabel="Ajustes" onPress={() => router.push('/settings')} />
        <Stack.Toolbar.Button icon="plus" accessibilityLabel="Añadir PC" onPress={() => edit()} />
      </Stack.Toolbar>
    </>
  );
}

/** El ancho de la columna de la pagina: la marca, cada PC y sus tarjetas alinean con el. */
function useColumn() {
  const { width } = useWindowDimensions();
  return Math.min(width - 48, 1100);
}

function PcBlock({ pc, index, busy, onOpen }: { pc: Pc; index: number; busy: string | null; onOpen: (a: App) => void }) {
  const avail = useColumn();
  const key = (a: App) => `${pc.id}/${a.host}/${a.id}`;
  const apps = [...pc.apps].sort((a, b) => order(a) - order(b));
  const items: Item[] = apps.map((a) => ({ key: key(a), ...describe(a), busy: busy === key(a), onPress: () => onOpen(a) }));
  // Ventanas va justo despues del escritorio.
  items.splice(items.length && apps[0] && order(apps[0]) === 0 ? 1 : 0, 0, {
    key: `${pc.id}/windows`,
    title: 'Ventanas',
    detail: 'Cada ventana del PC, en su propia ventana del iPad',
    icon: 'rectangle.3.group.fill',
    tone: 'windows',
    onPress: () => {
      haptic.tap();
      router.push({ pathname: '/windows', params: { id: pc.id } });
    },
  });

  const cols = Math.max(1, Math.min(4, Math.floor((avail + 16) / (250 + 16))));
  const cell = (avail - 16 * (cols - 1)) / cols;

  return (
    <View style={[s.block, { width: avail }]}>
      <View style={s.blockHead} accessibilityRole="header">
        <View style={s.pcGlyph}>
          <SymbolView name="desktopcomputer" size={20} weight="semibold" tintColor={color.second} />
        </View>
        <View style={{ flex: 1, gap: 1 }}>
          <Text style={s.pcName} numberOfLines={1}>
            {pc.name}
          </Text>
          <Text style={s.address} numberOfLines={1}>
            {pc.url.replace(/^https:\/\//, '')}
          </Text>
        </View>
        <Glass interactive style={s.round}>
          <Pressable accessibilityRole="button" accessibilityLabel={`Editar ${pc.name}`} onPress={() => edit(pc.id)} hitSlop={6} style={s.roundHit}>
            <SymbolView name="ellipsis" size={16} weight="semibold" tintColor={color.label} />
          </Pressable>
        </Glass>
      </View>
      <View style={s.grid}>
        {items.map((it, i) => (
          <Animated.View key={it.key} entering={rise(index * 3 + i)} style={{ width: cell }}>
            <Tile item={it} disabled={busy !== null && !it.busy} />
          </Animated.View>
        ))}
      </View>
    </View>
  );
}

function Tile({ item, disabled }: { item: Item; disabled: boolean }) {
  const a = accent[item.tone];
  return (
    <Glass interactive style={s.tile}>
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={`${item.title}. ${item.detail}`}
        accessibilityState={{ disabled, busy: item.busy }}
        disabled={disabled || item.busy}
        onPress={item.onPress}
        style={[s.tileHit, disabled && { opacity: 0.45 }]}>
        <View style={[s.glyph, { backgroundColor: a.fg }]}>
          {item.busy ? <ActivityIndicator color="white" /> : <SymbolView name={item.icon} size={24} weight="semibold" tintColor="white" />}
        </View>
        <View style={{ gap: 3 }}>
          <Text style={s.tileTitle} numberOfLines={1}>
            {item.title}
          </Text>
          <Text style={s.tileDetail} numberOfLines={2}>
            {item.busy ? 'Conectando…' : item.detail}
          </Text>
        </View>
      </Pressable>
    </Glass>
  );
}

/** El modo ventanas sigue abierto: volver a el o terminarlo desde aqui. */
function ActiveWindows({ pc, count, state }: { pc: Pc; count: number; state: string }) {
  const text =
    state === 'connecting'
      ? 'Conectando…'
      : state === 'paused'
        ? 'En pausa'
        : count === 1
          ? '1 ventana abierta en el iPad'
          : `${count} ventanas abiertas en el iPad`;
  return (
    <Animated.View entering={rise()} style={s.activeWrap}>
      <Glass tint={accent.windows.bg} style={s.active}>
        <Pulse color={accent.windows.fg} size={10} active={state !== 'paused'} />
        <View style={{ flex: 1, gap: 2 }}>
          <Text style={s.activeTitle}>Ventanas de {pc.name}</Text>
          <Text style={s.activeDetail}>{text}</Text>
        </View>
        <Pressable accessibilityRole="button" onPress={() => disconnect()} style={s.textButton}>
          <Text style={[s.textButtonLabel, { color: color.red }]}>Terminar</Text>
        </Pressable>
        <Glass interactive tint={accent.windows.fg} style={s.capsule}>
          <Pressable accessibilityRole="button" onPress={() => router.push({ pathname: '/windows', params: { id: pc.id } })} style={s.capsuleHit}>
            <Text style={s.capsuleLabel}>Abrir</Text>
          </Pressable>
        </Glass>
      </Glass>
    </Animated.View>
  );
}

function Welcome() {
  const steps: { icon: SFSymbol; text: string }[] = [
    { icon: 'arrow.down.circle.fill', text: 'Instala MoonlightWeb y EnlacePC en el PC.' },
    { icon: 'number.circle.fill', text: 'Abre MoonlightWeb y anota la dirección y el PIN.' },
    { icon: 'link.circle.fill', text: 'Añádelo aquí: el iPad queda emparejado.' },
  ];
  return (
    <Animated.View entering={rise()} style={s.welcome}>
      <Glass style={s.welcomeCard}>
        <View style={{ marginBottom: 6 }}>
          <Logo size={84} />
        </View>
        <Text style={s.welcomeTitle}>Tu PC, en el iPad</Text>
        <Text style={s.welcomeText}>El escritorio completo o cada ventana por separado, con mouse, teclado y trackpad.</Text>
        <View style={s.steps}>
          {steps.map((st) => (
            <View key={st.icon} style={s.step}>
              <SymbolView name={st.icon} size={24} tintColor={color.tint} />
              <Text style={s.stepText}>{st.text}</Text>
            </View>
          ))}
        </View>
        <Glass interactive tint={color.tint} style={s.capsule}>
          <Pressable accessibilityRole="button" onPress={() => edit()} style={[s.capsuleHit, { paddingHorizontal: 28 }]}>
            <Text style={s.capsuleLabel}>Añadir PC</Text>
          </Pressable>
        </Glass>
      </Glass>
    </Animated.View>
  );
}

const s = StyleSheet.create({
  page: { paddingTop: 4, paddingBottom: 48, gap: 28, alignItems: 'center', flexGrow: 1 },
  brand: { flexDirection: 'row', alignItems: 'center', gap: 14, paddingBottom: 4 },
  brandName: { color: color.label, fontSize: 34, fontWeight: '800', fontFamily: rounded, letterSpacing: 0.2 },
  block: { gap: 12 },
  blockHead: { flexDirection: 'row', alignItems: 'center', gap: 12 },
  pcGlyph: { width: 40, height: 40, borderRadius: 12, borderCurve: 'continuous', backgroundColor: color.fill, alignItems: 'center', justifyContent: 'center' },
  pcName: { color: color.label, fontSize: 19, fontWeight: '600' },
  address: { color: color.second, fontSize: 13 },
  round: { width: 40, height: 40, borderRadius: 20 },
  roundHit: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  grid: { flexDirection: 'row', flexWrap: 'wrap', gap: 16 },
  tile: { borderRadius: 30, minHeight: 172 },
  tileHit: { flex: 1, padding: 18, gap: 16, justifyContent: 'space-between' },
  glyph: { width: 50, height: 50, borderRadius: 15, borderCurve: 'continuous', alignItems: 'center', justifyContent: 'center' },
  tileTitle: { color: color.label, fontSize: 19, fontWeight: '700', fontFamily: rounded },
  tileDetail: { color: color.second, fontSize: 14, lineHeight: 19 },
  activeWrap: { width: '100%', maxWidth: 1148, paddingHorizontal: 24 },
  active: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center', gap: 14, padding: 14, paddingLeft: 20, borderRadius: 28 },
  activeTitle: { color: color.label, fontSize: 17, fontWeight: '600' },
  activeDetail: { color: color.second, fontSize: 14 },
  textButton: { minHeight: 44, paddingHorizontal: 12, justifyContent: 'center' },
  textButtonLabel: { fontSize: 17, fontWeight: '600' },
  capsule: { borderRadius: 22, minWidth: 88 },
  capsuleHit: { minHeight: 44, paddingHorizontal: 20, alignItems: 'center', justifyContent: 'center' },
  capsuleLabel: { color: 'white', fontSize: 17, fontWeight: '600' },
  welcome: { flex: 1, justifyContent: 'center', width: '100%', maxWidth: 520, paddingHorizontal: 24 },
  welcomeCard: { borderRadius: 36, padding: 28, gap: 14, alignItems: 'center' },
  welcomeTitle: { color: color.label, fontSize: 30, fontWeight: '800', fontFamily: rounded, textAlign: 'center' },
  welcomeText: { color: color.second, fontSize: 17, lineHeight: 23, textAlign: 'center' },
  steps: { alignSelf: 'stretch', gap: 2, marginVertical: 8 },
  step: { flexDirection: 'row', alignItems: 'center', gap: 14, paddingVertical: 10 },
  stepText: { flex: 1, color: color.label, fontSize: 16, lineHeight: 21 },
});
