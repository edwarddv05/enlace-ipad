import { router, Stack, useLocalSearchParams } from 'expo-router';
import { SymbolView, type SFSymbol } from 'expo-symbols';
import { useDeferredValue, useEffect, useRef, useState } from 'react';
import { ActivityIndicator, Alert, Image, RefreshControl, ScrollView, StyleSheet, Text, TextInput, useWindowDimensions, View } from 'react-native';
import Animated, { FadeInDown, FadeOutDown } from 'react-native-reanimated';

import type { PcApp, PcWindow } from '../../modules/enlace';
import { errorText } from '../lib/connect';
import { appear, enter, haptic, PressableScale, Pulse, reflow, vanish } from '../lib/motion';
import { useStore } from '../lib/store';
import { accent, color, ease, radius, rounded } from '../lib/theme';
import { Banner, Choice, HeaderButton } from '../lib/ui';
import { connect, disconnect, getWindows, launch, loadApps, open, quit, refreshList, useWindows } from '../lib/windows';

type Tab = 'windows' | 'apps';
const GAP = 14;

export default function WindowsScreen() {
  const { id } = useLocalSearchParams<{ id: string }>();
  const pc = useStore().pcs.find((p) => p.id === id);
  const w = useWindows();
  const [tab, setTab] = useState<Tab>('windows');
  const [query, setQuery] = useState('');
  const [failure, setFailure] = useState('');
  const [toast, setToast] = useState('');
  const toastTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const { width } = useWindowDimensions();
  const q = useDeferredValue(query.trim().toLowerCase());

  const start = () => {
    if (!pc) return;
    connect(pc).catch((e) => {
      haptic.error();
      setFailure(errorText(e));
    });
  };

  // Conecta al entrar (o reutiliza la conexion si ya estaba abierta).
  useEffect(() => {
    const cur = getWindows();
    if (cur.pcId !== id || cur.hub.state === 'idle' || cur.hub.state === 'error') start();
    return () => {
      // Sin ventanas en el iPad no tiene sentido seguir transmitiendo.
      if (!getWindows().hub.open?.length) disconnect();
      if (toastTimer.current) clearTimeout(toastTimer.current);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id]);

  useEffect(() => {
    if (tab === 'apps') loadApps();
  }, [tab, w.hub.state]);

  useEffect(() => {
    if (w.hub.state === 'ready') haptic.success();
    if (w.hub.state === 'error') haptic.error();
  }, [w.hub.state]);

  const say = (text: string) => {
    setToast(text);
    if (toastTimer.current) clearTimeout(toastTimer.current);
    toastTimer.current = setTimeout(() => setToast(''), 2600);
  };

  const ready = w.hub.state === 'ready';
  const openIds = new Set(w.hub.open ?? []);
  const avail = Math.min(width - 40, 1180);
  const cols = Math.max(1, Math.floor((avail + GAP) / (tab === 'windows' ? 250 + GAP : 120 + GAP)));
  const cell = (avail - GAP * (cols - 1)) / cols;

  const windows = w.windows.filter((x) => !q || x.title.toLowerCase().includes(q) || x.app.toLowerCase().includes(q));
  const apps = (w.apps ?? []).filter((a) => !q || a.name.toLowerCase().includes(q));
  const error = failure || (w.hub.state === 'error' ? w.hub.message : '');

  if (!pc) return null;

  return (
    <>
      <Stack.Screen
        options={{
          title: 'Ventanas',
          headerRight: () => (
            <View style={s.headers}>
              <HeaderButton
                icon="arrow.clockwise"
                label="Actualizar"
                onPress={() => (tab === 'windows' ? refreshList() : loadApps(true))}
              />
              <HeaderButton
                icon="power"
                label="Terminar el modo ventanas"
                onPress={() => {
                  haptic.warn();
                  disconnect();
                  router.back();
                }}
              />
            </View>
          ),
        }}
      />
      <ScrollView
        style={{ backgroundColor: color.page }}
        contentInsetAdjustmentBehavior="automatic"
        keyboardShouldPersistTaps="handled"
        keyboardDismissMode="on-drag"
        contentContainerStyle={s.page}
        refreshControl={
          <RefreshControl
            refreshing={tab === 'windows' ? w.listing && w.listed : w.appsLoading && !!w.apps}
            onRefresh={() => (tab === 'windows' ? refreshList() : loadApps(true))}
          />
        }>
        <View style={[s.column, { width: avail }]}>
          <Status pcName={pc.name} state={w.hub.state} message={w.hub.message} />
          {error ? <Banner
              text={error}
              action={{
                title: 'Reintentar',
                onPress: () => {
                  setFailure('');
                  start();
                },
              }}
            /> : null}

          <View style={s.toolbar}>
            <View style={{ flexGrow: 1, flexBasis: 280 }}>
              <Choice<Tab>
                value={tab}
                options={[
                  { label: 'Ventanas abiertas', value: 'windows' },
                  { label: 'Programas', value: 'apps' },
                ]}
                onChange={setTab}
              />
            </View>
            <View style={s.search}>
              <SymbolView name="magnifyingglass" size={16} tintColor={color.second} />
              <TextInput
                value={query}
                onChangeText={setQuery}
                placeholder={tab === 'windows' ? 'Buscar ventanas' : 'Buscar programas'}
                placeholderTextColor={color.third}
                accessibilityLabel="Buscar"
                autoCorrect={false}
                clearButtonMode="while-editing"
                returnKeyType="search"
                style={s.searchInput}
              />
            </View>
          </View>

          {tab === 'windows' ? (
            !w.listed ? (
              ready || w.hub.state === 'connecting' ? <Loading text="Buscando las ventanas del PC…" /> : null
            ) : windows.length === 0 ? (
              <Empty icon={q ? 'magnifyingglass' : 'macwindow'} title={q ? 'Nada coincide' : 'No hay ventanas abiertas'} text={q ? 'Prueba con otro nombre.' : 'Abre un programa desde “Programas”.'} />
            ) : (
              <View style={s.grid}>
                {windows.map((x, i) => (
                  <WindowCard
                    key={x.id}
                    win={x}
                    index={i}
                    width={cell}
                    thumb={w.thumbs[x.id]}
                    onIpad={openIds.has(x.id)}
                    disabled={!ready}
                    onPress={() => {
                      haptic.tap();
                      open(x).catch((e) => say(errorText(e)));
                    }}
                    onLongPress={() => {
                      haptic.warn();
                      Alert.alert(x.title, 'Se cerrará en el PC. Si tiene cambios sin guardar, el programa preguntará allí.', [
                        { text: 'Cancelar', style: 'cancel' },
                        { text: 'Cerrar en el PC', style: 'destructive', onPress: () => quit(x.id) },
                      ]);
                    }}
                  />
                ))}
              </View>
            )
          ) : !w.apps ? (
            ready || w.hub.state === 'connecting' ? <Loading text="Leyendo el menú Inicio del PC…" /> : null
          ) : apps.length === 0 ? (
            <Empty icon="magnifyingglass" title="Nada coincide" text="Prueba con otro nombre." />
          ) : (
            <View style={s.grid}>
              {apps.map((a, i) => (
                <AppTile
                  key={a.path}
                  app={a}
                  index={i}
                  width={cell}
                  disabled={!ready}
                  onPress={() => {
                    haptic.tap();
                    launch(a).catch(() => {});
                    say(`Abriendo ${a.name}… su ventana aparecerá sola.`);
                  }}
                />
              ))}
            </View>
          )}
        </View>
      </ScrollView>
      {toast ? (
        <Animated.View
          key={toast}
          entering={FadeInDown.duration(260).easing(ease.out)}
          exiting={FadeOutDown.duration(180)}
          pointerEvents="none"
          style={s.toast}>
          <SymbolView name="sparkles" size={16} tintColor="white" />
          <Text style={s.toastText}>{toast}</Text>
        </Animated.View>
      ) : null}
    </>
  );
}

function Status({ pcName, state, message }: { pcName: string; state: string; message: string }) {
  const tone = accent.windows;
  if (state === 'ready') {
    return (
      <Animated.View entering={appear} layout={reflow} style={s.status}>
        <View style={[s.dot, { backgroundColor: color.green }]} />
        <Text style={s.statusText}>
          Conectado a <Text style={{ fontWeight: '600' }}>{pcName}</Text>. Toca una ventana para abrirla en el iPad; mantén pulsada para cerrarla en el PC.
        </Text>
      </Animated.View>
    );
  }
  if (state !== 'connecting' && state !== 'paused') return null;
  return (
    <Animated.View entering={appear} exiting={vanish} layout={reflow} style={[s.status, { backgroundColor: tone.bg }]}>
      <Pulse color={tone.fg} size={10} active={state === 'connecting'} />
      <Text style={s.statusText}>{message || (state === 'paused' ? 'En pausa' : 'Conectando…')}</Text>
    </Animated.View>
  );
}

function WindowCard(props: {
  win: PcWindow;
  index: number;
  width: number;
  thumb?: string;
  onIpad: boolean;
  disabled: boolean;
  onPress: () => void;
  onLongPress: () => void;
}) {
  const { win } = props;
  return (
    <Animated.View entering={enter(props.index)} layout={reflow} style={{ width: props.width }}>
      <PressableScale
        accessibilityRole="button"
        accessibilityLabel={`${win.title}, ${win.app}${props.onIpad ? ', abierta en el iPad' : ''}`}
        accessibilityHint="Abre la ventana en el iPad"
        disabled={props.disabled}
        onPress={props.onPress}
        onLongPress={props.onLongPress}
        delayLongPress={400}
        style={[s.winCard, props.onIpad && s.winCardOn]}>
        <View style={s.thumb}>
          {props.thumb ? (
            <Animated.View entering={appear} style={StyleSheet.absoluteFill}>
              <Image source={{ uri: `data:image/jpeg;base64,${props.thumb}` }} style={s.thumbImage} resizeMode="cover" />
            </Animated.View>
          ) : win.icon ? (
            <Image source={{ uri: `data:image/png;base64,${win.icon}` }} style={s.bigIcon} />
          ) : (
            <SymbolView name="macwindow" size={36} tintColor={color.third} />
          )}
          {props.onIpad || win.minimized ? (
            <View style={s.flag}>
              <SymbolView name={props.onIpad ? 'checkmark.circle.fill' : 'minus.circle.fill'} size={13} tintColor="white" />
              <Text style={s.flagText}>{props.onIpad ? 'En el iPad' : 'Minimizada'}</Text>
            </View>
          ) : null}
        </View>
        <View style={s.winFoot}>
          {win.icon ? <Image source={{ uri: `data:image/png;base64,${win.icon}` }} style={s.smallIcon} /> : null}
          <View style={{ flex: 1 }}>
            <Text style={s.winApp} numberOfLines={1}>
              {win.app}
            </Text>
            <Text style={s.winTitle} numberOfLines={1}>
              {win.title}
            </Text>
          </View>
        </View>
      </PressableScale>
    </Animated.View>
  );
}

function AppTile({ app, index, width, disabled, onPress }: { app: PcApp; index: number; width: number; disabled: boolean; onPress: () => void }) {
  return (
    <Animated.View entering={enter(index)} style={{ width }}>
      <PressableScale accessibilityRole="button" accessibilityLabel={`Abrir ${app.name}`} disabled={disabled} onPress={onPress} scale={0.92} style={s.appTile}>
        <View style={s.appIconBox}>
          {app.icon ? (
            <Image source={{ uri: `data:image/png;base64,${app.icon}` }} style={s.appIcon} />
          ) : (
            <SymbolView name="app.dashed" size={34} tintColor={color.third} />
          )}
        </View>
        <Text style={s.appName} numberOfLines={2}>
          {app.name}
        </Text>
      </PressableScale>
    </Animated.View>
  );
}

function Loading({ text }: { text: string }) {
  return (
    <Animated.View entering={appear} style={s.empty}>
      <ActivityIndicator />
      <Text style={s.emptyText}>{text}</Text>
    </Animated.View>
  );
}

function Empty({ icon, title, text }: { icon: SFSymbol; title: string; text: string }) {
  return (
    <Animated.View entering={appear} style={s.empty}>
      <SymbolView name={icon} size={40} tintColor={color.third} />
      <Text style={s.emptyTitle}>{title}</Text>
      <Text style={s.emptyText}>{text}</Text>
    </Animated.View>
  );
}

const s = StyleSheet.create({
  page: { paddingVertical: 20, paddingBottom: 60, alignItems: 'center' },
  column: { gap: 18 },
  headers: { flexDirection: 'row', gap: 10 },
  status: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 12,
    paddingHorizontal: 16,
    paddingVertical: 12,
    borderRadius: 16,
    borderCurve: 'continuous',
    backgroundColor: color.card,
  },
  dot: { width: 10, height: 10, borderRadius: 5 },
  statusText: { flex: 1, color: color.label, fontSize: 15, lineHeight: 20 },
  toolbar: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center', gap: 12 },
  search: {
    flexGrow: 1,
    flexBasis: 240,
    minHeight: 42,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    paddingHorizontal: 12,
    borderRadius: radius.control,
    borderCurve: 'continuous',
    backgroundColor: color.fill,
  },
  searchInput: { flex: 1, color: color.label, fontSize: 17, paddingVertical: 10 },
  grid: { flexDirection: 'row', flexWrap: 'wrap', gap: GAP },
  winCard: {
    borderRadius: radius.tile,
    borderCurve: 'continuous',
    backgroundColor: color.card,
    overflow: 'hidden',
    borderWidth: 2,
    borderColor: 'transparent',
  },
  winCardOn: { borderColor: accent.windows.fg },
  thumb: { aspectRatio: 16 / 10, backgroundColor: color.well, alignItems: 'center', justifyContent: 'center', overflow: 'hidden' },
  thumbImage: { width: '100%', height: '100%' },
  bigIcon: { width: 56, height: 56 },
  flag: {
    position: 'absolute',
    top: 10,
    right: 10,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 4,
    paddingHorizontal: 8,
    paddingVertical: 4,
    borderRadius: radius.pill,
    backgroundColor: 'rgba(0, 0, 0, 0.6)',
  },
  flagText: { color: 'white', fontSize: 12, fontWeight: '600' },
  winFoot: { flexDirection: 'row', alignItems: 'center', gap: 10, padding: 12 },
  smallIcon: { width: 26, height: 26 },
  winApp: { color: color.second, fontSize: 12, fontWeight: '600', textTransform: 'uppercase', letterSpacing: 0.3 },
  winTitle: { color: color.label, fontSize: 15, fontWeight: '600' },
  appTile: { alignItems: 'center', gap: 8, paddingVertical: 10 },
  appIconBox: {
    width: 72,
    height: 72,
    borderRadius: 20,
    borderCurve: 'continuous',
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: color.card,
    boxShadow: '0 2px 8px rgba(0, 0, 0, 0.08)',
  },
  appIcon: { width: 48, height: 48 },
  appName: { color: color.label, fontSize: 13, textAlign: 'center', lineHeight: 17 },
  empty: { minHeight: 280, alignItems: 'center', justifyContent: 'center', gap: 10 },
  emptyTitle: { color: color.label, fontSize: 20, fontWeight: '700', fontFamily: rounded },
  emptyText: { color: color.second, fontSize: 15, textAlign: 'center', maxWidth: 360 },
  toast: {
    position: 'absolute',
    bottom: 40,
    alignSelf: 'center',
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    paddingHorizontal: 18,
    paddingVertical: 12,
    borderRadius: radius.pill,
    backgroundColor: 'rgba(28, 28, 30, 0.92)',
    boxShadow: '0 8px 24px rgba(0, 0, 0, 0.25)',
  },
  toastText: { color: 'white', fontSize: 15, fontWeight: '500' },
});
