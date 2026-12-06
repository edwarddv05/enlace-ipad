import { router, Stack, useLocalSearchParams } from 'expo-router';
import { SymbolView } from 'expo-symbols';
import { useState } from 'react';
import { Alert, Platform, ScrollView, StyleSheet, Text, View } from 'react-native';
import Animated from 'react-native-reanimated';

import Enlace, { type Transmission } from '../../modules/enlace';
import { errorText, withCertificate } from '../lib/connect';
import { enter, haptic } from '../lib/motion';
import { get, removePc, savePc } from '../lib/store';
import { color, rounded } from '../lib/theme';
import { Banner, Button, Choice, closeButton, Field, Row, Section } from '../lib/ui';

const clean = (u: string) => {
  const t = u.trim().replace(/\/+$/, '');
  return t && !t.includes('://') ? 'https://' + t : t;
};

const transmissions: { label: string; value: Transmission }[] = [
  { label: 'Automática', value: 'auto' },
  { label: 'Apollo', value: 'apollo' },
  { label: 'MoonlightWeb', value: 'moonlightweb' },
];

/**
 * Emparejar o editar un PC. Todo es un borrador local: al PC solo se le
 * pregunta al pulsar Guardar, y solo si cambio algo que lo necesita.
 */
export default function PcForm() {
  const params = useLocalSearchParams<{ id?: string; pin?: string }>();
  const pc = get().pcs.find((p) => p.id === params.id);
  const [name, setName] = useState(pc?.name ?? '');
  const [url, setUrl] = useState(pc?.url ?? '');
  const [pin, setPin] = useState('');
  const [transmission, setTransmission] = useState<Transmission>(pc?.transmission ?? 'auto');
  const [busy, setBusy] = useState<'' | 'save' | 'apps'>('');
  const [error, setError] = useState('');

  const address = clean(url);
  const moved = address !== (pc?.url ?? '');
  const needsPin = !pc || moved || params.pin === '1';
  const newTransmission = transmission !== (pc?.transmission ?? 'auto');
  const changed = moved || pin.trim() !== '' || name.trim() !== (pc?.name ?? '') || newTransmission;
  const valid = /^https:\/\/[^\s/]+$/.test(address) && (!needsPin || pin.trim() !== '');

  const fail = (e: unknown) => {
    haptic.error();
    setError(errorText(e));
  };

  const save = async () => {
    if (busy || !valid || !changed) return;
    const title = name.trim() || pc?.name || 'Mi PC';
    // Solo cambio el nombre: no hace falta preguntarle nada al PC.
    if (pc && !pin.trim() && !moved && !newTransmission) {
      savePc({ ...pc, name: title });
      haptic.success();
      return router.back();
    }
    setBusy('save');
    setError('');
    try {
      let hostId = pc?.hostId ?? '';
      if (!pc || pin.trim() || moved) {
        const device = Platform.OS === 'ios' && Platform.isPad ? 'iPad (Enlace)' : 'iPhone (Enlace)';
        hostId = await withCertificate(address, () => Enlace.pair(address, pin.trim(), device));
      }
      const apps = await Enlace.apps(address, transmission);
      savePc({ id: pc?.id ?? String(Date.now()), name: title, url: address, hostId, apps, transmission });
      haptic.success();
      router.back();
    } catch (e) {
      fail(e);
    } finally {
      setBusy('');
    }
  };

  const refresh = async () => {
    if (!pc || busy) return;
    setBusy('apps');
    setError('');
    try {
      savePc({ ...pc, apps: await Enlace.apps(pc.url, pc.transmission ?? 'auto') });
      haptic.success();
      router.back();
    } catch (e) {
      fail(e);
    } finally {
      setBusy('');
    }
  };

  const forget = () => {
    haptic.warn();
    Alert.alert('¿Olvidar este PC?', 'Para volver a usarlo necesitarás el PIN.', [
      { text: 'Cancelar', style: 'cancel' },
      {
        text: 'Olvidar',
        style: 'destructive',
        onPress: async () => {
          if (!pc) return;
          const shared = get().pcs.some((p) => p.id !== pc.id && p.hostId === pc.hostId);
          await Enlace.forget(pc.url, shared ? '' : pc.hostId).catch(() => {});
          removePc(pc.id);
          router.back();
        },
      },
    ]);
  };

  return (
    <>
      <Stack.Screen options={{ title: pc ? pc.name : 'Añadir PC', headerLeft: closeButton }} />
      <ScrollView
        style={{ backgroundColor: color.page }}
        contentInsetAdjustmentBehavior="automatic"
        keyboardShouldPersistTaps="handled"
        contentContainerStyle={s.page}>
        {!pc ? (
          <Animated.View entering={enter()} style={s.intro}>
            <View style={s.introIcon}>
              <SymbolView name="link" size={30} weight="semibold" tintColor="white" />
            </View>
            <Text style={s.introTitle}>Empareja tu PC</Text>
            <Text style={s.introText}>Abre MoonlightWeb en el PC: ahí verás la dirección y un PIN de un solo uso.</Text>
          </Animated.View>
        ) : null}

        <Section footer={moved && pc ? 'Al cambiar la dirección hace falta el PIN otra vez.' : undefined}>
          <Field
            label="Dirección"
            icon="globe"
            value={url}
            onChangeText={setUrl}
            placeholder="enlace.midominio.com"
            keyboardType="url"
            textContentType="URL"
            autoFocus={!pc}
          />
          <Field
            label="PIN"
            icon="number"
            value={pin}
            onChangeText={setPin}
            placeholder={needsPin ? 'El que muestra el PC' : 'Sin cambios'}
            keyboardType="number-pad"
            autoFocus={params.pin === '1'}
            onSubmitEditing={save}
          />
          <Field label="Nombre" icon="character.cursor.ibeam" value={name} onChangeText={setName} placeholder="Mi PC" autoCapitalize="words" onSubmitEditing={save} />
        </Section>

        <Section
          title="Transmisión"
          footer="Automática prueba MoonlightWeb y luego Apollo. El modo ventanas necesita MoonlightWeb. Se aplica al guardar.">
          <Choice value={transmission} options={transmissions} disabled={!!busy} onChange={setTransmission} />
        </Section>

        {error ? <Banner text={error} /> : null}

        <View style={s.actions}>
          <Button title={busy === 'save' ? 'Conectando…' : pc ? 'Guardar' : 'Emparejar'} busy={busy === 'save'} disabled={!!busy || !valid || !changed} onPress={save} />
        </View>

        {pc ? (
          <Section>
            <Row title="Actualizar aplicaciones" icon="arrow.clockwise" busy={busy === 'apps'} disabled={!!busy || moved} onPress={refresh} />
            <Row title="Olvidar este PC" icon="trash" destructive disabled={!!busy} onPress={forget} />
          </Section>
        ) : null}
      </ScrollView>
    </>
  );
}

const s = StyleSheet.create({
  page: { padding: 20, paddingBottom: 40, gap: 24 },
  intro: { alignItems: 'center', gap: 8, paddingVertical: 8 },
  introIcon: {
    width: 64,
    height: 64,
    borderRadius: 20,
    borderCurve: 'continuous',
    backgroundColor: color.tint,
    alignItems: 'center',
    justifyContent: 'center',
    boxShadow: '0 8px 20px rgba(10, 132, 255, 0.3)',
    marginBottom: 6,
  },
  introTitle: { color: color.label, fontSize: 24, fontWeight: '800', fontFamily: rounded },
  introText: { color: color.second, fontSize: 15, lineHeight: 21, textAlign: 'center', maxWidth: 420 },
  actions: { width: '100%', maxWidth: 680, alignSelf: 'center' },
});
