import { router, Stack, useLocalSearchParams } from 'expo-router';
import { type ComponentRef, useRef, useState } from 'react';
import { ActivityIndicator, Alert, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, type TextInputProps } from 'react-native';

import Enlace from '../../modules/enlace';
import { errorText, withCertificate } from '../lib/connect';
import { get, removePc, savePc } from '../lib/store';
import { closeButton, color, Row, Section } from '../lib/ui';

function Field({ label, ...props }: { label: string } & TextInputProps) {
  const input = useRef<ComponentRef<typeof TextInput>>(null);
  return (
    <Pressable accessible={false} style={s.field} onPress={() => input.current?.focus()}>
      <Text style={s.label}>{label}</Text>
      <TextInput
        ref={input}
        accessibilityLabel={label}
        autoCapitalize="none"
        autoCorrect={false}
        spellCheck={false}
        clearButtonMode="while-editing"
        placeholderTextColor={color.third}
        style={s.input}
        {...props}
      />
    </Pressable>
  );
}

const clean = (u: string) => {
  const t = u.trim().replace(/\/+$/, '');
  return t && !t.includes('://') ? 'https://' + t : t;
};

export default function PcForm() {
  const params = useLocalSearchParams<{ id?: string; pin?: string }>();
  const pc = get().pcs.find((p) => p.id === params.id);
  const [name, setName] = useState(pc?.name ?? '');
  const [url, setUrl] = useState(pc?.url ?? '');
  const [pin, setPin] = useState('');
  const [fileInvite, setFileInvite] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const address = clean(url);
  const moved = address !== (pc?.url ?? '');
  const needsPin = !pc || moved || params.pin === '1';
  const changed = moved || pin.trim() !== '' || name.trim() !== (pc?.name ?? '');
  const valid = /^https:\/\/[^\s/]+$/.test(address) && (!needsPin || pin.trim() !== '');

  const save = async () => {
    if (busy || !valid || !changed) return;
    const title = name.trim() || pc?.name || 'Mi PC';
    // Solo cambio el nombre: no hace falta preguntarle nada al PC.
    if (pc && !pin.trim() && !moved) {
      savePc({ ...pc, name: title });
      return router.back();
    }
    setBusy(true);
    setError('');
    try {
      const device = Platform.OS === 'ios' && Platform.isPad ? 'iPad (Enlace)' : 'iPhone (Enlace)';
      const hostId = await withCertificate(address, () => Enlace.pair(address, pin.trim(), device));
      const apps = await Enlace.apps(address);
      savePc({ id: pc?.id ?? String(Date.now()), name: title, url: address, hostId, apps });
      router.back();
    } catch (e) {
      setError(errorText(e));
    } finally {
      setBusy(false);
    }
  };

  const refresh = async () => {
    if (!pc) return;
    setBusy(true);
    setError('');
    try {
      savePc({ ...pc, apps: await Enlace.apps(pc.url) });
      router.back();
    } catch (e) {
      setError(errorText(e));
    } finally {
      setBusy(false);
    }
  };

  const pairFiles = async () => {
    if (!pc || busy || moved || !fileInvite.trim()) return;
    setBusy(true);
    setError('');
    try {
      await Enlace.configureFileClipboard(pc.id, fileInvite.trim());
      setFileInvite('');
      Alert.alert('Portapapeles de archivos vinculado');
    } catch (e) {
      setError(errorText(e));
    } finally {
      setBusy(false);
    }
  };

  const forget = () =>
    Alert.alert('¿Olvidar este PC?', 'Para volver a usarlo necesitarás el PIN.', [
      { text: 'Cancelar', style: 'cancel' },
      {
        text: 'Olvidar',
        style: 'destructive',
        onPress: async () => {
          if (!pc) return;
          const shared = get().pcs.some((p) => p.id !== pc.id && p.hostId === pc.hostId);
          await Enlace.forget(pc.url, shared ? '' : pc.hostId);
          await Enlace.forgetFileClipboard(pc.id);
          removePc(pc.id);
          router.back();
        },
      },
    ]);

  return (
    <>
      <Stack.Screen options={{ title: pc ? pc.name : 'Añadir PC', headerLeft: closeButton }} />
      <ScrollView
        style={{ backgroundColor: color.page }}
        contentInsetAdjustmentBehavior="automatic"
        keyboardShouldPersistTaps="handled"
        contentContainerStyle={s.page}>
        <Section footer={moved && pc ? 'Al cambiar la dirección hace falta el PIN otra vez.' : undefined}>
          <Field
            label="Dirección"
            value={url}
            onChangeText={setUrl}
            placeholder="nombre.trycloudflare.com"
            keyboardType="url"
            autoFocus={!pc}
          />
          <Field
            label="PIN"
            value={pin}
            onChangeText={setPin}
            placeholder={needsPin ? 'El que muestra el PC' : 'Sin cambios'}
            autoFocus={params.pin === '1'}
            onSubmitEditing={save}
          />
          <Field label="Nombre" value={name} onChangeText={setName} placeholder="Mi PC" onSubmitEditing={save} />
        </Section>
        {error ? (
          <Text accessibilityRole="alert" style={s.error}>
            {error}
          </Text>
        ) : null}
        <Section>
          <Row
            title={busy ? 'Conectando…' : pc ? 'Guardar' : 'Emparejar'}
            accent
            disabled={busy || !valid || !changed}
            onPress={save}
            right={busy ? <ActivityIndicator /> : null}
          />
        </Section>
        {pc ? (
          <>
            <Section footer="Pega la invitación que genera el receptor de archivos en Windows.">
              <Field
                label="Invitación"
                accessibilityLabel="Invitación del receptor de archivos"
                value={fileInvite}
                onChangeText={setFileInvite}
                autoComplete="off"
                textContentType="none"
                secureTextEntry
                editable={!busy && !moved}
              />
              <Row title="Vincular portapapeles de archivos" accent disabled={busy || moved || !fileInvite.trim()} onPress={pairFiles} />
            </Section>
            <Section>
              <Row title="Actualizar lista de aplicaciones" accent disabled={busy || moved} onPress={refresh} />
              <Row title="Olvidar este PC" destructive disabled={busy} onPress={forget} />
            </Section>
          </>
        ) : null}
      </ScrollView>
    </>
  );
}

const s = StyleSheet.create({
  page: { padding: 20, gap: 24 },
  field: { minHeight: 52, flexDirection: 'row', alignItems: 'center', paddingHorizontal: 16, gap: 12 },
  label: { color: color.label, fontSize: 17, width: 96 },
  input: { flex: 1, color: color.label, fontSize: 17, paddingVertical: 12 },
  error: { color: color.red, fontSize: 15, lineHeight: 20, maxWidth: 640, width: '100%', alignSelf: 'center', paddingHorizontal: 16 },
});
