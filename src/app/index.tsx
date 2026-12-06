import { router, Stack } from 'expo-router';
import { SymbolView, type SFSymbol } from 'expo-symbols';
import { useEffect, useRef, useState } from 'react';
import { ActivityIndicator, Alert, AppState, ScrollView, StyleSheet, Text, View } from 'react-native';
import Animated from 'react-native-reanimated';

import type { App } from '../../modules/enlace';
import { errorText, stream } from '../lib/connect';
import { enter, haptic, PressableScale, Pulse, reflow } from '../lib/motion';
import { type Pc, useStore } from '../lib/store';
import { type Accent, accent, color, radius, rounded } from '../lib/theme';
import { Button, HeaderButton, IconTile } from '../lib/ui';
import { disconnect, supportsWindows, useWindows } from '../lib/windows';

const edit = (id?: string, pin?: boolean) =>
  router.push({ pathname: '/pc', params: { ...(id ? { id } : {}), ...(pin ? { pin: '1' } : {}) } });

/** Como se presenta cada aplicacion de MoonlightWeb/Apollo. */
function describe(a: App): { title: string; detail: string; icon: SFSymbol; tone: Accent } {
  if (/virtual display/i.test(a.name) || a.name.toLowerCase() === 'desktop')
    return { title: 'Escritorio', detail: 'Todo el PC, a la resolución del iPad', icon: 'macbook.and.ipad', tone: 'desktop' };
  const n = /^display (\d+)$/i.exec(a.name);
  if (n) return { title: `Monitor ${n[1]}`, detail: 'Una pantalla física del PC', icon: 'display', tone: 'monitor' };
  if (/steam|game|juego/i.test(a.name)) return { title: a.name, detail: 'Juego', icon: 'gamecontroller.fill', tone: 'game' };
  return { title: a.name, detail: 'Aplicación', icon: 'app.dashed', tone: 'neutral' };
}

const isDesktop = (a: App) => /virtual display/i.test(a.name) || a.name.toLowerCase() === 'desktop';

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

  return (
    <>
      <Stack.Screen
        options={{
          headerRight: () => (
            <View style={s.headers}>
              <HeaderButton icon="gearshape" label="Ajustes" onPress={() => router.push('/settings')} />
              <HeaderButton icon="plus" label="Añadir PC" onPress={() => edit()} tint />
            </View>
          ),
        }}
      />
      <ScrollView style={{ backgroundColor: color.page }} contentInsetAdjustmentBehavior="automatic" contentContainerStyle={s.page}>
        {windowsPc ? <ActiveWindows pc={windowsPc} count={win.hub.open?.length ?? 0} state={win.hub.state} /> : null}
        {ready && pcs.length === 0 ? <Welcome /> : null}
        {pcs.map((pc, i) => (
          <PcCard key={pc.id} pc={pc} index={i} busy={busy} onOpen={(a) => open(pc, a)} />
        ))}
      </ScrollView>
    </>
  );
}

function PcCard({ pc, index, busy, onOpen }: { pc: Pc; index: number; busy: string | null; onOpen: (a: App) => void }) {
  const desktop = pc.apps.find(isDesktop);
  const others = pc.apps.filter((a) => a !== desktop);
  const windows = supportsWindows(pc);
  const key = (a: App) => `${pc.id}/${a.host}/${a.id}`;
  return (
    <Animated.View entering={enter(index)} layout={reflow} style={s.card}>
      <View style={s.cardHead}>
        <IconTile icon="desktopcomputer" tone="neutral" size={46} />
        <View style={s.cardTitle}>
          <Text style={s.pcName} numberOfLines={1}>
            {pc.name}
          </Text>
          <Text style={s.address} numberOfLines={1} selectable>
            {pc.url.replace(/^https:\/\//, '')}
          </Text>
        </View>
        <HeaderButton icon="ellipsis" label={`Editar ${pc.name}`} onPress={() => edit(pc.id)} />
      </View>

      <View style={s.modes}>
        {desktop ? (
          <ModeTile
            {...describe(desktop)}
            busy={busy === key(desktop)}
            disabled={busy !== null}
            onPress={() => onOpen(desktop)}
          />
        ) : null}
        {windows ? (
          <ModeTile
            title="Ventanas"
            detail="Cada ventana del PC en su propia ventana del iPad"
            icon="rectangle.3.group"
            tone="windows"
            badge="Nuevo"
            disabled={busy !== null}
            onPress={() => {
              haptic.tap();
              router.push({ pathname: '/windows', params: { id: pc.id } });
            }}
          />
        ) : null}
      </View>

      {others.length ? (
        <View style={s.others}>
          {others.map((a) => {
            const d = describe(a);
            const k = key(a);
            return (
              <PressableScale
                key={k}
                accessibilityRole="button"
                accessibilityLabel={`${d.title}, ${d.detail}`}
                disabled={busy !== null}
                onPress={() => onOpen(a)}
                style={s.chip}>
                {busy === k ? <ActivityIndicator /> : <SymbolView name={d.icon} size={17} tintColor={accent[d.tone].fg} />}
                <Text style={s.chipText} numberOfLines={1}>
                  {d.title}
                </Text>
              </PressableScale>
            );
          })}
        </View>
      ) : null}
    </Animated.View>
  );
}

function ModeTile(props: {
  title: string;
  detail: string;
  icon: SFSymbol;
  tone: Accent;
  badge?: string;
  busy?: boolean;
  disabled?: boolean;
  onPress: () => void;
}) {
  const a = accent[props.tone];
  return (
    <PressableScale
      accessibilityRole="button"
      accessibilityLabel={`${props.title}. ${props.detail}`}
      accessibilityState={{ busy: props.busy, disabled: props.disabled }}
      disabled={props.disabled && !props.busy}
      onPress={props.onPress}
      style={s.tile}>
      <View style={s.tileTop}>
        <IconTile icon={props.icon} tone={props.tone} size={48} />
        {props.badge ? (
          <View style={[s.badge, { backgroundColor: a.bg }]}>
            <Text style={[s.badgeText, { color: a.fg }]}>{props.badge}</Text>
          </View>
        ) : null}
      </View>
      <View style={s.tileText}>
        <Text style={s.tileTitle}>{props.title}</Text>
        <Text style={s.tileDetail}>{props.busy ? 'Conectando…' : props.detail}</Text>
      </View>
      <View style={[s.go, { backgroundColor: a.fg }]}>
        {props.busy ? <ActivityIndicator color="white" /> : <SymbolView name="arrow.right" size={15} weight="bold" tintColor="white" />}
      </View>
    </PressableScale>
  );
}

/** El modo ventanas sigue abierto: volver a el o terminarlo desde aqui. */
function ActiveWindows({ pc, count, state }: { pc: Pc; count: number; state: string }) {
  const tone = accent.windows;
  const text =
    state === 'connecting'
      ? 'Conectando…'
      : state === 'paused'
        ? 'En pausa'
        : count === 1
          ? '1 ventana abierta en el iPad'
          : `${count} ventanas abiertas en el iPad`;
  return (
    <Animated.View entering={enter()} layout={reflow} style={[s.active, { backgroundColor: tone.bg }]}>
      <Pulse color={tone.fg} size={10} active={state !== 'paused'} />
      <View style={{ flex: 1, gap: 2 }}>
        <Text style={s.activeTitle}>Ventanas de {pc.name}</Text>
        <Text style={s.activeDetail}>{text}</Text>
      </View>
      <Button title="Terminar" kind="plain" onPress={() => disconnect()} />
      <Button title="Abrir" kind="filled" onPress={() => router.push({ pathname: '/windows', params: { id: pc.id } })} />
    </Animated.View>
  );
}

function Welcome() {
  const steps: { icon: SFSymbol; text: string }[] = [
    { icon: 'arrow.down.circle', text: 'Instala MoonlightWeb y EnlacePC en el PC.' },
    { icon: 'number.circle', text: 'Abre MoonlightWeb y anota la dirección y el PIN.' },
    { icon: 'link.circle', text: 'Añádelo aquí: el iPad queda emparejado.' },
  ];
  return (
    <Animated.View entering={enter()} style={s.welcome}>
      <View style={s.hero}>
        <SymbolView name="link" size={40} weight="semibold" tintColor="white" />
      </View>
      <Text style={s.welcomeTitle}>Tu PC, en el iPad</Text>
      <Text style={s.welcomeText}>El escritorio completo o cada ventana por separado, con mouse, teclado y trackpad.</Text>
      <View style={s.steps}>
        {steps.map((st, i) => (
          <Animated.View key={st.icon} entering={enter(i + 2)} style={s.step}>
            <SymbolView name={st.icon} size={22} tintColor={color.tint} />
            <Text style={s.stepText}>{st.text}</Text>
          </Animated.View>
        ))}
      </View>
      <Button title="Añadir PC" icon="plus" onPress={() => edit()} />
    </Animated.View>
  );
}

const s = StyleSheet.create({
  page: { padding: 20, paddingBottom: 40, gap: 20, flexGrow: 1 },
  headers: { flexDirection: 'row', gap: 10 },
  card: {
    width: '100%',
    maxWidth: 820,
    alignSelf: 'center',
    gap: 16,
    padding: 18,
    borderRadius: radius.card,
    borderCurve: 'continuous',
    backgroundColor: color.card,
  },
  cardHead: { flexDirection: 'row', alignItems: 'center', gap: 14 },
  cardTitle: { flex: 1, gap: 2 },
  pcName: { color: color.label, fontSize: 22, fontWeight: '700', fontFamily: rounded },
  address: { color: color.second, fontSize: 14 },
  modes: { flexDirection: 'row', flexWrap: 'wrap', gap: 12 },
  tile: {
    flexGrow: 1,
    flexBasis: 260,
    minHeight: 168,
    padding: 16,
    gap: 12,
    borderRadius: radius.tile,
    borderCurve: 'continuous',
    backgroundColor: color.well,
  },
  tileTop: { flexDirection: 'row', alignItems: 'flex-start', justifyContent: 'space-between' },
  tileText: { flex: 1, gap: 4, paddingRight: 44 },
  tileTitle: { color: color.label, fontSize: 20, fontWeight: '700', fontFamily: rounded },
  tileDetail: { color: color.second, fontSize: 14, lineHeight: 19 },
  go: { position: 'absolute', right: 16, bottom: 16, width: 34, height: 34, borderRadius: 17, alignItems: 'center', justifyContent: 'center' },
  badge: { paddingHorizontal: 9, paddingVertical: 4, borderRadius: radius.pill },
  badgeText: { fontSize: 12, fontWeight: '700', letterSpacing: 0.3, textTransform: 'uppercase' },
  others: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  chip: {
    minHeight: 44,
    maxWidth: 280,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    paddingHorizontal: 14,
    borderRadius: radius.pill,
    backgroundColor: color.well,
  },
  chipText: { color: color.label, fontSize: 15, fontWeight: '500', flexShrink: 1 },
  active: {
    width: '100%',
    maxWidth: 820,
    alignSelf: 'center',
    flexDirection: 'row',
    flexWrap: 'wrap',
    alignItems: 'center',
    gap: 14,
    padding: 16,
    paddingLeft: 20,
    borderRadius: radius.tile,
    borderCurve: 'continuous',
  },
  activeTitle: { color: color.label, fontSize: 17, fontWeight: '600' },
  activeDetail: { color: color.second, fontSize: 14 },
  welcome: { flex: 1, minHeight: 520, alignItems: 'center', justifyContent: 'center', gap: 14, maxWidth: 460, alignSelf: 'center' },
  hero: {
    width: 92,
    height: 92,
    borderRadius: 28,
    borderCurve: 'continuous',
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: color.tint,
    boxShadow: '0 12px 30px rgba(10, 132, 255, 0.35)',
    marginBottom: 8,
  },
  welcomeTitle: { color: color.label, fontSize: 30, fontWeight: '800', fontFamily: rounded, textAlign: 'center' },
  welcomeText: { color: color.second, fontSize: 17, lineHeight: 23, textAlign: 'center' },
  steps: { alignSelf: 'stretch', gap: 4, marginVertical: 14, padding: 8, borderRadius: radius.tile, backgroundColor: color.card },
  step: { flexDirection: 'row', alignItems: 'center', gap: 12, padding: 10 },
  stepText: { flex: 1, color: color.label, fontSize: 15, lineHeight: 20 },
});
