import { router, Stack } from 'expo-router';
import { SymbolView } from 'expo-symbols';
import { useEffect, useRef, useState } from 'react';
import { ActivityIndicator, Alert, AppState, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';

import Enlace, { type App, type Transmission } from '../../modules/enlace';
import { errorText, stream } from '../lib/connect';
import { type Pc, savePc, useStore } from '../lib/store';
import { Choice, color, HeaderButton, Row, Section } from '../lib/ui';

const edit = (id?: string, pin?: boolean) =>
  router.push({ pathname: '/pc', params: { ...(id ? { id } : {}), ...(pin ? { pin: '1' } : {}) } });

const transmissions: { label: string; value: Transmission }[] = [
  { label: 'Automática', value: 'auto' },
  { label: 'Apollo', value: 'apollo' },
  { label: 'MoonlightWeb', value: 'moonlightweb' },
];

export default function Home() {
  const { ready, pcs } = useStore();
  const [busy, setBusy] = useState<string | null>(null);
  const running = useRef(false);
  const resume = useRef<{ pc: Pc; app: App } | null>(null);

  const changeTransmission = async (pc: Pc, transmission: Transmission) => {
    if (running.current || transmission === (pc.transmission ?? 'auto')) return;
    running.current = true;
    setBusy(`${pc.id}/transmission`);
    try {
      const apps = await Enlace.apps(pc.url, transmission);
      savePc({ ...pc, apps, transmission });
    } catch (e) {
      Alert.alert(pc.name, errorText(e));
    } finally {
      running.current = false;
      setBusy(null);
    }
  };

  const open = async (pc: Pc, app: App) => {
    if (running.current) return;
    running.current = true;
    setBusy(`${pc.id}/${app.host}/${app.id}`);
    try {
      const end = await stream(pc, app);
      if (end.reason === 'background') {
        if (AppState.currentState === 'active') setTimeout(() => open(pc, app), 0);
        else resume.current = { pc, app };
      } else if (end.reason === 'pin') {
        Alert.alert(pc.name, end.message);
        edit(pc.id, true);
      } else if (end.reason !== 'user') Alert.alert(pc.name, end.message);
    } catch (e) {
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

  return (
    <>
      <Stack.Screen
        options={{
          headerRight: () => (
            <View style={s.headers}>
              <HeaderButton icon="gearshape" label="Ajustes" onPress={() => router.push('/settings')} />
              <HeaderButton icon="plus" label="Añadir PC" onPress={() => edit()} />
            </View>
          ),
        }}
      />
      <ScrollView style={{ backgroundColor: color.page }} contentInsetAdjustmentBehavior="automatic" contentContainerStyle={s.page}>
        {ready && pcs.length === 0 ? (
          <View style={s.empty}>
            <SymbolView name="desktopcomputer" size={52} tintColor={color.second} />
            <Text style={s.emptyTitle}>Añade tu PC</Text>
            <Text style={s.emptyText}>Necesitas la dirección y el PIN que muestra MoonlightWeb.</Text>
            <Pressable accessibilityRole="button" onPress={() => edit()} style={({ pressed }) => [s.primary, pressed && { opacity: 0.7 }]}>
              <Text style={s.primaryText}>Añadir PC</Text>
            </Pressable>
          </View>
        ) : null}
        {pcs.map((pc) => (
          <Section key={pc.id} title={pc.name} footer={pc.url.replace(/^https:\/\//, '')}>
            <Choice
              title={busy === `${pc.id}/transmission` ? 'Cargando aplicaciones…' : 'Transmisión'}
              value={pc.transmission ?? 'auto'}
              options={transmissions}
              disabled={busy !== null}
              onChange={(transmission) => changeTransmission(pc, transmission)}
            />
            {pc.apps.map((a) => {
              const key = `${pc.id}/${a.host}/${a.id}`;
              return (
                <Row
                  key={key}
                  icon={/steam|game|juego/i.test(a.name) ? 'gamecontroller' : 'display'}
                  {...label(a.name)}
                  disabled={busy !== null}
                  onPress={() => open(pc, a)}
                  right={busy === key ? <ActivityIndicator /> : <SymbolView name="chevron.right" size={14} tintColor={color.third} />}
                />
              );
            })}
            <Row icon="slider.horizontal.3" title="Editar" disabled={busy !== null} onPress={() => edit(pc.id)} />
          </Section>
        ))}
      </ScrollView>
    </>
  );
}

/** La pantalla virtual se ajusta al iPad; un monitor real conserva su resolución. */
function label(name: string): { title: string; detail?: string } {
  if (/virtual display/i.test(name)) return { title: 'Escritorio', detail: 'A la resolución del iPad' };
  const n = /^display (\d+)$/i.exec(name);
  if (n) return { title: `Monitor ${n[1]}`, detail: 'Pantalla física del PC, con su propia resolución' };
  return { title: name };
}

const s = StyleSheet.create({
  page: { padding: 20, gap: 32, flexGrow: 1 },
  headers: { flexDirection: 'row' },
  empty: { flex: 1, minHeight: 360, alignItems: 'center', justifyContent: 'center', gap: 10 },
  emptyTitle: { color: color.label, fontSize: 22, fontWeight: '600', marginTop: 8 },
  emptyText: { color: color.second, fontSize: 17, textAlign: 'center', maxWidth: 380 },
  primary: { marginTop: 14, minHeight: 50, paddingHorizontal: 28, borderRadius: 25, backgroundColor: color.tint, justifyContent: 'center' },
  primaryText: { color: 'white', fontSize: 17, fontWeight: '600' },
});
