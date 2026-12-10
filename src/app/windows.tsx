import { Host } from '@expo/ui';
import { Picker, Text as SwiftText } from '@expo/ui/swift-ui';
import { pickerStyle, tag } from '@expo/ui/swift-ui/modifiers';
import { router, Stack, useLocalSearchParams } from 'expo-router';
import { SymbolView, type SFSymbol } from 'expo-symbols';
import { useDeferredValue, useEffect, useRef, useState } from 'react';
import { ActivityIndicator, Alert, Image, Pressable, RefreshControl, ScrollView, StyleSheet, Text, useWindowDimensions, View } from 'react-native';
import Animated, { FadeInDown, FadeOutDown } from 'react-native-reanimated';

import type { PcApp, PcWindow } from '../../modules/enlace';
import { errorText } from '../lib/connect';
import { Ambient, Glass } from '../lib/glass';
import { appear, haptic, Pulse, rise } from '../lib/motion';
import { useStore } from '../lib/store';
import { accent, color, ease, rounded } from '../lib/theme';
import { connect, disconnect, getWindows, launch, loadApps, open, quit, refreshList, setSaver, useWindows } from '../lib/windows';

type Tab = 'windows' | 'apps';
const GAP = 18;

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

  const start = (fresh = false) => {
    if (!pc) return;
    connect(pc, fresh).catch((e) => {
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
  const avail = Math.min(width - 48, 1180);
  const cols = Math.max(1, Math.floor((avail + GAP) / (tab === 'windows' ? 260 + GAP : 128 + GAP)));
  const cell = (avail - GAP * (cols - 1)) / cols;

  const windows = w.windows.filter((x) => !q || x.title.toLowerCase().includes(q) || x.app.toLowerCase().includes(q));
  const apps = (w.apps ?? []).filter((a) => !q || a.name.toLowerCase().includes(q));
  const error = failure || (w.hub.state === 'error' ? w.hub.message : '');

  if (!pc) return null;

  return (
    <>
      <Ambient />
      <ScrollView
        style={{ flex: 1 }}
        contentInsetAdjustmentBehavior="automatic"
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
          {error ? (
            <Animated.View entering={rise()}>
              <Glass tint="rgba(255, 59, 48, 0.18)" style={s.error}>
                <SymbolView name="exclamationmark.triangle.fill" size={20} tintColor={color.red} />
                <Text selectable style={s.errorText}>
                  {error}
                </Text>
                <Glass interactive style={s.capsule}>
                  <Pressable
                    accessibilityRole="button"
                    onPress={() => {
                      setFailure('');
                      start(true);
                    }}
                    style={s.capsuleHit}>
                    <Text style={s.capsuleLabel}>Reintentar</Text>
                  </Pressable>
                </Glass>
              </Glass>
            </Animated.View>
          ) : null}

          <Host matchContents style={{ alignSelf: 'center', minWidth: 320 }}>
            <Picker<Tab>
              selection={tab}
              onSelectionChange={(t) => {
                haptic.select();
                setTab(t);
              }}
              modifiers={[pickerStyle('segmented')]}>
              <SwiftText modifiers={[tag('windows')]}>Ventanas abiertas</SwiftText>
              <SwiftText modifiers={[tag('apps')]}>Programas</SwiftText>
            </Picker>
          </Host>

          {tab === 'windows' ? (
            !w.listed ? (
              ready || w.hub.state === 'connecting' ? <Loading text="Buscando las ventanas del PC…" /> : null
            ) : windows.length === 0 ? (
              <Empty
                icon={q ? 'magnifyingglass' : 'macwindow'}
                title={q ? 'Nada coincide' : 'No hay ventanas abiertas'}
                text={q ? 'Prueba con otro nombre.' : 'Abre un programa desde “Programas”.'}
              />
            ) : (
              <View style={s.grid}>
                {windows.map((x, i) => (
                  <Animated.View key={x.id} entering={rise(i)} style={{ width: cell }}>
                    <WindowCard
                      win={x}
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
                  </Animated.View>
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
                <Animated.View key={a.path} entering={rise(i)} style={{ width: cell }}>
                  <AppTile
                    app={a}
                    disabled={!ready}
                    onPress={() => {
                      haptic.tap();
                      launch(a).catch(() => {});
                      say(`Abriendo ${a.name}… su ventana aparecerá sola.`);
                    }}
                  />
                </Animated.View>
              ))}
            </View>
          )}
        </View>
      </ScrollView>

      <Stack.Title>{pc.name}</Stack.Title>
      <Stack.SearchBar
        placeholder={tab === 'windows' ? 'Buscar ventanas' : 'Buscar programas'}
        onChangeText={(e) => setQuery(e.nativeEvent.text)}
        onCancelButtonPress={() => setQuery('')}
      />
      <Stack.Toolbar placement="right">
        <Stack.Toolbar.Button icon="arrow.clockwise" accessibilityLabel="Actualizar" onPress={() => (tab === 'windows' ? refreshList() : loadApps(true))} />
        <Stack.Toolbar.Button
          icon={w.hub.saver ? 'leaf.fill' : 'leaf'}
          accessibilityLabel={w.hub.saver ? 'Desactivar el modo ahorro' : 'Activar el modo ahorro'}
          tintColor={w.hub.saver ? color.green : undefined}
          disabled={!ready}
          onPress={() => {
            if (!w.hub.saverSupported) return say('Para usar el modo ahorro, actualiza MoonlightWeb en el PC.');
            haptic.select();
            setSaver(!w.hub.saver);
            say(w.hub.saver ? 'Modo ahorro desactivado' : 'Modo ahorro activado');
          }}
        />
        <Stack.Toolbar.Button
          icon="power"
          accessibilityLabel="Terminar el modo ventanas"
          tintColor={color.red}
          onPress={() => {
            haptic.warn();
            disconnect();
            router.back();
          }}
        />
      </Stack.Toolbar>

      {toast ? (
        <Animated.View key={toast} entering={FadeInDown.duration(260).easing(ease.out)} exiting={FadeOutDown.duration(180)} pointerEvents="none" style={s.toastWrap}>
          <View style={s.toast}>
            <SymbolView name="sparkles" size={16} tintColor="white" />
            <Text style={s.toastText}>{toast}</Text>
          </View>
        </Animated.View>
      ) : null}
    </>
  );
}

function Status({ pcName, state, message }: { pcName: string; state: string; message: string }) {
  if (state !== 'ready' && state !== 'connecting' && state !== 'paused') return null;
  const ok = state === 'ready';
  return (
    <Animated.View entering={rise()}>
      <Glass tint={ok ? undefined : accent.windows.bg} style={s.status}>
        {ok ? <View style={[s.dot, { backgroundColor: color.green }]} /> : <Pulse color={accent.windows.fg} size={10} active={state === 'connecting'} />}
        <Text style={s.statusText}>
          {ok ? (
            <>
              Conectado a <Text style={{ fontWeight: '600' }}>{pcName}</Text>. Toca una ventana para abrirla en el iPad; mantén pulsada para cerrarla en el PC.
            </>
          ) : (
            message || (state === 'paused' ? 'En pausa' : 'Conectando…')
          )}
        </Text>
      </Glass>
    </Animated.View>
  );
}

function WindowCard(props: { win: PcWindow; thumb?: string; onIpad: boolean; disabled: boolean; onPress: () => void; onLongPress: () => void }) {
  const { win } = props;
  return (
    <Glass interactive tint={props.onIpad ? accent.windows.bg : undefined} style={s.winCard}>
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={`${win.title}, ${win.app}${props.onIpad ? ', abierta en el iPad' : ''}`}
        accessibilityHint="Abre la ventana en el iPad"
        disabled={props.disabled}
        onPress={props.onPress}
        onLongPress={props.onLongPress}
        delayLongPress={400}
        style={[s.winHit, props.disabled && { opacity: 0.5 }]}>
        <View style={s.thumb}>
          {props.thumb ? (
            <Animated.View entering={appear} style={StyleSheet.absoluteFill}>
              <Image source={{ uri: `data:image/jpeg;base64,${props.thumb}` }} style={s.fill} resizeMode="cover" />
            </Animated.View>
          ) : win.icon ? (
            <Image source={{ uri: `data:image/png;base64,${win.icon}` }} style={s.bigIcon} />
          ) : (
            <SymbolView name="macwindow" size={36} tintColor={color.third} />
          )}
          {props.onIpad || win.minimized ? (
            <View style={s.flag}>
              <SymbolView name={props.onIpad ? 'ipad.landscape' : 'minus.circle.fill'} size={13} tintColor="white" />
              <Text style={s.flagText}>{props.onIpad ? 'En el iPad' : 'Minimizada'}</Text>
            </View>
          ) : null}
        </View>
        <View style={s.winFoot}>
          {win.icon ? <Image source={{ uri: `data:image/png;base64,${win.icon}` }} style={s.smallIcon} /> : null}
          <View style={{ flex: 1 }}>
            <Text style={s.winTitle} numberOfLines={1}>
              {win.title}
            </Text>
            <Text style={s.winApp} numberOfLines={1}>
              {win.app}
            </Text>
          </View>
        </View>
      </Pressable>
    </Glass>
  );
}

function AppTile({ app, disabled, onPress }: { app: PcApp; disabled: boolean; onPress: () => void }) {
  return (
    <Pressable accessibilityRole="button" accessibilityLabel={`Abrir ${app.name}`} disabled={disabled} onPress={onPress} style={[s.appTile, disabled && { opacity: 0.5 }]}>
      <Glass interactive style={s.appIconBox}>
        <View pointerEvents="none" style={s.center}>
          {app.icon ? <Image source={{ uri: `data:image/png;base64,${app.icon}` }} style={s.appIcon} /> : <SymbolView name="app.dashed" size={34} tintColor={color.third} />}
        </View>
      </Glass>
      <Text style={s.appName} numberOfLines={2}>
        {app.name}
      </Text>
    </Pressable>
  );
}

function Loading({ text }: { text: string }) {
  return (
    <Animated.View entering={appear} style={s.empty}>
      <ActivityIndicator size="large" />
      <Text style={s.emptyText}>{text}</Text>
    </Animated.View>
  );
}

function Empty({ icon, title, text }: { icon: SFSymbol; title: string; text: string }) {
  return (
    <Animated.View entering={appear} style={s.empty}>
      <SymbolView name={icon} size={44} tintColor={color.third} />
      <Text style={s.emptyTitle}>{title}</Text>
      <Text style={s.emptyText}>{text}</Text>
    </Animated.View>
  );
}

const s = StyleSheet.create({
  page: { paddingTop: 8, paddingBottom: 80, alignItems: 'center' },
  column: { gap: 20 },
  status: { flexDirection: 'row', alignItems: 'center', gap: 12, paddingHorizontal: 18, paddingVertical: 14, borderRadius: 24 },
  dot: { width: 10, height: 10, borderRadius: 5 },
  statusText: { flex: 1, color: color.label, fontSize: 15, lineHeight: 20 },
  error: { flexDirection: 'row', alignItems: 'center', gap: 12, padding: 12, paddingLeft: 18, borderRadius: 24 },
  errorText: { flex: 1, color: color.label, fontSize: 15, lineHeight: 20 },
  capsule: { borderRadius: 22 },
  capsuleHit: { minHeight: 44, paddingHorizontal: 18, alignItems: 'center', justifyContent: 'center' },
  capsuleLabel: { color: color.label, fontSize: 16, fontWeight: '600' },
  grid: { flexDirection: 'row', flexWrap: 'wrap', gap: GAP },
  winCard: { borderRadius: 28 },
  winHit: { padding: 8, gap: 2 },
  thumb: {
    aspectRatio: 16 / 10,
    borderRadius: 20,
    borderCurve: 'continuous',
    overflow: 'hidden',
    backgroundColor: color.fill,
    alignItems: 'center',
    justifyContent: 'center',
  },
  fill: { width: '100%', height: '100%' },
  bigIcon: { width: 56, height: 56 },
  flag: {
    position: 'absolute',
    top: 8,
    right: 8,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 5,
    paddingHorizontal: 9,
    paddingVertical: 5,
    borderRadius: 999,
    backgroundColor: 'rgba(0, 0, 0, 0.55)',
  },
  flagText: { color: 'white', fontSize: 12, fontWeight: '600' },
  winFoot: { flexDirection: 'row', alignItems: 'center', gap: 10, paddingHorizontal: 8, paddingVertical: 10 },
  smallIcon: { width: 28, height: 28 },
  winTitle: { color: color.label, fontSize: 15, fontWeight: '600' },
  winApp: { color: color.second, fontSize: 13 },
  appTile: { alignItems: 'center', gap: 10, paddingVertical: 8 },
  appIconBox: { width: 84, height: 84, borderRadius: 24 },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  appIcon: { width: 52, height: 52 },
  appName: { color: color.label, fontSize: 13, fontWeight: '500', textAlign: 'center', lineHeight: 17 },
  empty: { minHeight: 300, alignItems: 'center', justifyContent: 'center', gap: 12 },
  emptyTitle: { color: color.label, fontSize: 22, fontWeight: '700', fontFamily: rounded },
  emptyText: { color: color.second, fontSize: 15, textAlign: 'center', maxWidth: 360 },
  toastWrap: { position: 'absolute', bottom: 40, left: 0, right: 0, alignItems: 'center' },
  toast: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    paddingHorizontal: 18,
    paddingVertical: 12,
    borderRadius: 999,
    backgroundColor: 'rgba(28, 28, 30, 0.92)',
    boxShadow: '0 8px 24px rgba(0, 0, 0, 0.25)',
  },
  toastText: { color: 'white', fontSize: 15, fontWeight: '500' },
});
