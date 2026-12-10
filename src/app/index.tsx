import { Host } from '@expo/ui';
import {
  Button,
  Circle,
  ContentUnavailableView,
  ContextMenu,
  HStack,
  Image,
  Label,
  List,
  Menu,
  NavigationSplitView,
  ProgressView,
  ScrollView,
  Spacer,
  Text,
  Toolbar,
  ToolbarItem,
  useNativeState,
  VStack,
  ZStack,
} from '@expo/ui/swift-ui';
import {
  accessibilityLabel,
  background,
  buttonStyle,
  containerBackground,
  controlSize,
  disabled as off,
  font,
  foregroundStyle,
  frame,
  glassEffect,
  labelStyle,
  lineLimit,
  listStyle,
  navigationBarTitleDisplayMode,
  navigationSplitViewColumnWidth,
  navigationTitle,
  opacity,
  padding,
  refreshable,
  scrollContentBackground,
  symbolEffect,
  tag,
  tint,
} from '@expo/ui/swift-ui/modifiers';
import { router } from 'expo-router';
import { type SFSymbol } from 'expo-symbols';
import { useEffect, useRef, useState } from 'react';
import { Alert, AppState, PlatformColor, StyleSheet, useColorScheme, useWindowDimensions, View } from 'react-native';

import Enlace, { type App } from '../../modules/enlace';
import { errorText, stream } from '../lib/connect';
import { haptic } from '../lib/motion';
import { get, type Pc, savePc, useStore } from '../lib/store';
import { Ambient } from '../lib/glass';
import { disconnect, forgetCanvas, useWindows } from '../lib/windows';

const edit = (id?: string, pin?: boolean) =>
  router.push({ pathname: '/pc', params: { ...(id ? { id } : {}), ...(pin ? { pin: '1' } : {}) } });

/**
 * La identidad de Enlace: un azul tinta que sale del icono, como la luz de
 * una pantalla en una habitacion a oscuras; de dia se vuelve azul niebla.
 */
const palettes = {
  dark: { ink: '#07080f', accent: '#4C8DFF' },
  light: { ink: '#eef0f6', accent: '#1F63E0' },
};
const clear = containerBackground('#00000000', 'navigation');

/**
 * La aurora de Enlace, dibujada por SwiftUI: tres luces de color (indigo,
 * azul y turquesa, los de las pantallas) sobre un fondo casi negro o casi blanco.
 */
const glow = (rgb: string, a: number, x: number, y: number, r: number) =>
  background({ type: 'radialGradient', colors: [`rgba(${rgb}, ${a})`, `rgba(${rgb}, 0)`], center: { x, y }, startRadius: 0, endRadius: r });
const auroraGlows = (dark: boolean) => [
  glow('94, 92, 230', dark ? 0.55 : 0.3, 0.05, 0, 620),
  glow('10, 132, 255', dark ? 0.45 : 0.26, 0.95, 0.05, 560),
  glow('48, 176, 199', dark ? 0.32 : 0.22, 0.7, 1, 600),
  background({ type: 'linearGradient', colors: dark ? ['#0b0c14', '#050507'] : ['#f4f5fb', '#eceef4'], startPoint: { x: 0.5, y: 0 }, endPoint: { x: 0.5, y: 1 } }),
];
const aurora = (dark: boolean) => [
  ...auroraGlows(dark).slice(0, 3),
  containerBackground(
    { type: 'linearGradient', colors: dark ? ['#0b0c14', '#050507'] : ['#f4f5fb', '#eceef4'], startPoint: { x: 0.5, y: 0 }, endPoint: { x: 0.5, y: 1 } },
    'navigation',
  ),
];
type Palette = (typeof palettes)['dark'];
const usePalette = () => palettes[useColorScheme() === 'light' ? 'light' : 'dark'];

/** Colores del sistema para cada tipo de pantalla: se adaptan solos. */
const tones = {
  teal: PlatformColor('systemTeal'),
  indigo: PlatformColor('systemIndigo'),
  orange: PlatformColor('systemOrange'),
  gray: PlatformColor('systemGray'),
};
type Tone = keyof typeof tones;
const SIDEBAR = 280;
const GAP = 20;
type Item = { key: string; title: string; icon: SFSymbol; tone: Tone; main?: boolean; onPress: () => void };

const display = (textStyle: 'largeTitle' | 'title2' | 'headline', weight: 'bold' | 'semibold' = 'semibold') => font({ textStyle, weight, design: 'rounded' });

/** Como se presenta cada aplicacion de MoonlightWeb o Apollo. */
function describe(a: App): Omit<Item, 'key' | 'onPress'> {
  if (/virtual display/i.test(a.name)) return { title: 'Escritorio', icon: 'macbook.and.ipad', tone: 'teal', main: true };
  if (a.name.toLowerCase() === 'desktop') return { title: 'Pantalla del PC', icon: 'display', tone: 'teal' };
  const n = /^display (\d+)$/i.exec(a.name);
  if (n) return { title: `Monitor ${n[1]}`, icon: 'display.2', tone: 'teal' };
  if (/steam|game|juego/i.test(a.name)) return { title: a.name, icon: 'gamecontroller.fill', tone: 'orange' };
  return { title: a.name, icon: 'app.fill', tone: 'gray' };
}

/** El nombre del equipo tal como lo da el PC ("EDWARD — MoonlightWeb Host" queda en "EDWARD"). */
const realName = (pc: Pc) => pc.apps.find((x) => x.hostName)?.hostName.split(/\s+[—–-]\s+/)[0] || pc.url.replace(/^https:\/\//, '');

/** Escritorio primero, luego las demas pantallas, luego juegos. */
const order = (a: App) => (/virtual display/i.test(a.name) ? 0 : a.name.toLowerCase() === 'desktop' ? 2 : /^display/i.test(a.name) ? 3 : 4);

export default function Home() {
  const { ready, pcs } = useStore();
  const win = useWindows();
  const c = usePalette();
  const [busy, setBusy] = useState<{ key: string; pc: Pc; app: App } | null>(null);
  const [selected, setSelected] = useState<string | undefined>();
  const [sidebar, setSidebar] = useState(true);
  const running = useRef(false);
  const resume = useRef<{ pc: Pc; app: App } | null>(null);

  const open = async (pc: Pc, app: App) => {
    if (running.current) return;
    running.current = true;
    haptic.tap();
    setBusy({ key: `${pc.id}/${app.host}/${app.id}`, pc, app });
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

  // Tirar hacia abajo (o el menu del PC) vuelve a pedirle sus pantallas: solo
  // a mano, y sin tocar lo guardado de las ventanas si nada cambio.
  const refresh = async (pc: Pc) => {
    if (busy) return;
    try {
      const apps = await Enlace.apps(pc.url, pc.transmission ?? 'auto');
      // Lo guardado ahora, por si el PC cambio o se olvido mientras tanto.
      const now = get().pcs.find((p) => p.id === pc.id);
      if (now && JSON.stringify(apps) !== JSON.stringify(now.apps)) {
        savePc({ ...now, apps });
        forgetCanvas(pc.id);
      }
      haptic.success();
    } catch (e) {
      haptic.error();
      Alert.alert(pc.name, errorText(e));
    }
  };

  const { width } = useWindowDimensions();
  // La barra lateral solo ocupa sitio cuando hay anchura para tenerla al lado.
  const detail = width - (sidebar && width >= 1000 ? SIDEBAR + 16 : 0);
  const cols = detail >= 600 ? 3 : 2;
  const tile = Math.floor((detail - 48 - GAP * (cols - 1)) / cols);
  const pc = pcs.find((p) => p.id === selected) ?? pcs[0];

  if (ready && pcs.length === 0) {
    return (
      <Host style={{ flex: 1 }}>
        <ContentUnavailableView
          title="Enlace"
          systemImage="macbook.and.ipad"
          actions={<Button label="Añadir PC" systemImage="plus" onPress={() => edit()} modifiers={[buttonStyle('glassProminent'), controlSize('large'), tint(c.accent)]} />}
          modifiers={[frame({ maxWidth: 10000, maxHeight: 10000 }), ...auroraGlows(c.ink === palettes.dark.ink)]}
        />
      </Host>
    );
  }

  return (
    <View style={{ flex: 1, backgroundColor: c.ink }}>
      <Ambient />
      <Host style={{ flex: 1 }}>
        <NavigationSplitView onColumnVisibilityChange={(v) => setSidebar(v !== 'detailOnly')}>
          <NavigationSplitView.Sidebar>
            <Toolbar>
              <List
                selection={pc ? [pc.id] : []}
                onSelectionChange={(s) => s[0] !== undefined && setSelected(String(s[0]))}
                modifiers={[
                  listStyle('sidebar'),
                  scrollContentBackground('hidden'),
                  clear,
                  tint(c.accent),
                  navigationTitle('Enlace'),
                  navigationSplitViewColumnWidth(SIDEBAR),
                ]}>
                {pcs.map((p) => (
                  <Label key={p.id} title={p.name} systemImage="desktopcomputer" modifiers={[tag(p.id)]} />
                ))}
              </List>
              <Toolbar.Content>
                <ToolbarItem placement="topBarTrailing">
                  <Button label="Ajustes" systemImage="gearshape" onPress={() => router.push('/settings')} modifiers={[labelStyle('iconOnly')]} />
                </ToolbarItem>
                <ToolbarItem placement="topBarTrailing">
                  <Button label="Añadir PC" systemImage="plus" onPress={() => edit()} modifiers={[labelStyle('iconOnly')]} />
                </ToolbarItem>
              </Toolbar.Content>
            </Toolbar>
          </NavigationSplitView.Sidebar>
          <NavigationSplitView.Detail>
            {pc ? (
              <PcDetail
                pc={pc}
                c={c}
                cols={cols}
                tile={tile}
                busy={busy?.key ?? null}
                windows={win.pcId === pc.id && win.hub.state !== 'idle' && win.hub.state !== 'error' ? { count: win.hub.open?.length ?? 0, state: win.hub.state } : null}
                onOpen={(a) => open(pc, a)}
                onRefresh={() => refresh(pc)}
              />
            ) : (
              <ProgressView />
            )}
          </NavigationSplitView.Detail>
        </NavigationSplitView>
      </Host>
      {busy ? <Connecting /> : null}
    </View>
  );
}

/** Las pantallas de un PC: cada una dibujada como lo que es, una pantalla. */
function PcDetail({
  pc,
  c,
  cols,
  tile,
  busy,
  windows,
  onOpen,
  onRefresh,
}: {
  pc: Pc;
  c: Palette;
  cols: number;
  tile: number;
  busy: string | null;
  windows: { count: number; state: string } | null;
  onOpen: (a: App) => void;
  onRefresh: () => Promise<void>;
}) {
  const dark = useColorScheme() !== 'light';
  const apps = [...pc.apps].sort((a, b) => order(a) - order(b));
  const items: Item[] = apps.map((a) => ({ key: `${pc.id}/${a.host}/${a.id}`, ...describe(a), onPress: () => onOpen(a) }));
  // Ventanas va justo despues del escritorio.
  items.splice(items[0]?.main ? 1 : 0, 0, {
    key: `${pc.id}/windows`,
    title: 'Ventanas',
    icon: 'rectangle.3.group.fill',
    tone: 'indigo',
    onPress: () => {
      haptic.tap();
      router.push({ pathname: '/windows', params: { id: pc.id } });
    },
  });
  const rows: Item[][] = [];
  for (let i = 0; i < items.length; i += cols) rows.push(items.slice(i, i + cols));

  return (
    <Toolbar>
      <ScrollView modifiers={[refreshable(onRefresh), ...aurora(dark), navigationBarTitleDisplayMode('inline')]}>
        <VStack alignment="leading" spacing={28} modifiers={[padding({ top: 8, horizontal: 24, bottom: 40 })]}>
          <HStack spacing={14}>
            <Text modifiers={[font({ textStyle: 'largeTitle', weight: 'bold' }), lineLimit(1)]}>{pc.name}</Text>
            <HStack spacing={7} modifiers={[padding({ horizontal: 14, vertical: 7 }), glassEffect({ glass: { variant: 'regular' }, shape: 'capsule' })]}>
              <Circle modifiers={[foregroundStyle(PlatformColor('systemGreen')), frame({ width: 8, height: 8 })]} />
              <Text modifiers={[font({ textStyle: 'subheadline', weight: 'semibold' })]}>{realName(pc)}</Text>
            </HStack>
          </HStack>
          {windows ? <ActiveWindows pc={pc} c={c} {...windows} /> : null}
          <VStack alignment="leading" spacing={24} modifiers={[frame({ maxWidth: 10000, alignment: 'leading' })]}>
            {rows.map((row, r) => (
              <HStack key={r} alignment="top" spacing={GAP}>
                {row.map((it) => (
                  <Screen key={it.key} item={it} c={c} width={tile} busy={busy === it.key} dim={busy !== null && busy !== it.key} onEdit={() => edit(pc.id)} />
                ))}
              </HStack>
            ))}
          </VStack>
        </VStack>
      </ScrollView>
      <Toolbar.Content>
        <ToolbarItem placement="topBarTrailing">
          <Menu label={`Opciones de ${pc.name}`} systemImage="ellipsis">
            <Button label="Editar PC" systemImage="pencil" onPress={() => edit(pc.id)} />
            <Button label="Actualizar pantallas" systemImage="arrow.clockwise" onPress={onRefresh} />
          </Menu>
        </ToolbarItem>
      </Toolbar.Content>
    </Toolbar>
  );
}

/** Una pantalla del PC con la forma de un monitor (16:10) y su nombre debajo. El escritorio va encendido. */
function Screen({ item, c, width, busy, dim, onEdit }: { item: Item; c: Palette; width: number; busy: boolean; dim: boolean; onEdit: () => void }) {
  const lit = !!item.main;
  const tile = (
    <Button onPress={item.onPress} modifiers={[buttonStyle('plain'), off(dim || busy), opacity(dim ? 0.4 : 1), accessibilityLabel(item.title)]}>
      <VStack alignment="leading" spacing={10} modifiers={[frame({ width, alignment: 'leading' })]}>
        <ZStack
          modifiers={[
            frame({ width, height: Math.round((width * 10) / 16) }),
            glassEffect({ glass: { variant: 'regular', interactive: true, tint: lit ? c.accent : undefined }, shape: 'roundedRectangle', cornerRadius: 24 }),
          ]}>
          {busy ? (
            <ProgressView modifiers={[controlSize('large'), tint(lit ? '#ffffff' : c.accent)]} />
          ) : (
            <Image systemName={item.icon} size={40} color={lit ? '#ffffff' : tones[item.tone]} />
          )}
        </ZStack>
        <Text modifiers={[display('headline'), lineLimit(1), padding({ horizontal: 4 })]}>{item.title}</Text>
      </VStack>
    </Button>
  );
  return (
    <ContextMenu>
      <ContextMenu.Items>
        <Button label={`Abrir ${item.title}`} systemImage="play.fill" onPress={item.onPress} />
        <Button label="Editar PC" systemImage="pencil" onPress={onEdit} />
      </ContextMenu.Items>
      <ContextMenu.Trigger>{tile}</ContextMenu.Trigger>
    </ContextMenu>
  );
}

/** Mientras se abre la transmision; la transmision aparece encima en cuanto esta lista. */
function Connecting() {
  // Igual que la pantalla nativa que viene despues (siempre oscura): sin salto.
  return (
    <View style={[StyleSheet.absoluteFill, { backgroundColor: '#07080f' }]}>
      <Host style={{ flex: 1 }} colorScheme="dark">
        <VStack spacing={18} modifiers={[frame({ maxWidth: 10000, maxHeight: 10000 }), ...auroraGlows(true)]}>
          <ProgressView modifiers={[controlSize('large'), tint('#ffffff')]} />
          <Text modifiers={[display('title2'), foregroundStyle('#ffffff')]}>Conectando</Text>
        </VStack>
      </Host>
    </View>
  );
}

/** El modo ventanas sigue abierto: volver a el o terminarlo desde aqui. */
function ActiveWindows({ pc, c, count, state }: { pc: Pc; c: Palette; count: number; state: string }) {
  const live = useNativeState(state !== 'paused');
  useEffect(() => {
    live.set(state !== 'paused');
  }, [live, state]);
  const text = state === 'connecting' ? 'Conectando…' : state === 'paused' ? 'En pausa' : count === 1 ? '1 ventana abierta' : `${count} ventanas abiertas`;
  return (
    <HStack spacing={16} modifiers={[padding({ all: 18 }), frame({ maxWidth: 10000 }), glassEffect({ glass: { variant: 'regular' }, shape: 'roundedRectangle', cornerRadius: 24 })]}>
      <Image systemName="rectangle.3.group.fill" size={26} color={tones.indigo} modifiers={[symbolEffect({ effect: 'pulse' }, { isActive: live })]} />
      <Text modifiers={[display('headline')]}>{text}</Text>
      <Spacer />
      <Button label="Terminar" role="destructive" onPress={() => disconnect()} modifiers={[buttonStyle('glass'), controlSize('large')]} />
      <Button
        label="Abrir"
        onPress={() => router.push({ pathname: '/windows', params: { id: pc.id } })}
        modifiers={[buttonStyle('glassProminent'), controlSize('large'), tint(c.accent)]}
      />
    </HStack>
  );
}
