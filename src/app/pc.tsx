import { Host } from '@expo/ui';
import { Button, Form, Label, Picker, ProgressView, Section, Text, TextField, useNativeState } from '@expo/ui/swift-ui';
import {
  autocorrectionDisabled,
  foregroundStyle,
  keyboardType,
  onSubmit,
  pickerStyle,
  scrollContentBackground,
  submitLabel,
  tag,
  textContentType,
  textInputAutocapitalization,
} from '@expo/ui/swift-ui/modifiers';
import { router, Stack, useLocalSearchParams } from 'expo-router';
import { useState } from 'react';
import { Alert, Platform } from 'react-native';

import Enlace, { type Transmission } from '../../modules/enlace';
import { errorText, withCertificate } from '../lib/connect';
import { haptic } from '../lib/motion';
import { Pair } from '../lib/pair';
import { get, removePc, savePc } from '../lib/store';
import { forgetCanvas } from '../lib/windows';

const clean = (u: string) => {
  const t = u.trim().replace(/\/+$/, '');
  return t && !t.includes('://') ? 'https://' + t : t;
};

/** Un PC nuevo se enlaza con el flujo propio; uno guardado se edita en el formulario. */
export default function PcScreen() {
  const { id } = useLocalSearchParams<{ id?: string }>();
  return get().pcs.some((p) => p.id === id) ? <PcForm /> : <Pair />;
}

/**
 * Editar un PC. Todo es un borrador local: al PC solo se le pregunta al
 * pulsar Guardar, y solo si cambio algo que lo necesita.
 */
function PcForm() {
  const params = useLocalSearchParams<{ id?: string; pin?: string }>();
  const pc = get().pcs.find((p) => p.id === params.id);
  const [name, setName] = useState(pc?.name ?? '');
  const [url, setUrl] = useState(pc?.url ?? '');
  const [pin, setPin] = useState('');
  const urlText = useNativeState(pc?.url ?? '');
  const pinText = useNativeState('');
  const nameText = useNativeState(pc?.name ?? '');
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
      const id = pc?.id ?? String(Date.now());
      if (moved) forgetCanvas(id);
      savePc({ id, name: title, url: address, hostId, apps, transmission });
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
      forgetCanvas(pc.id);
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
          forgetCanvas(pc.id);
          removePc(pc.id);
          router.back();
        },
      },
    ]);
  };

  return (
    <>
      <Stack.Title>{pc ? pc.name : 'Añadir PC'}</Stack.Title>
      <Stack.Toolbar placement="left">
        <Stack.Toolbar.Button icon="xmark" accessibilityLabel="Cancelar" onPress={() => router.back()} />
      </Stack.Toolbar>
      <Stack.Toolbar placement="right">
        <Stack.Toolbar.Button variant="done" disabled={!!busy || !valid || !changed} onPress={save}>
          {busy === 'save' ? 'Conectando…' : pc ? 'Guardar' : 'Emparejar'}
        </Stack.Toolbar.Button>
      </Stack.Toolbar>
      <Host style={{ flex: 1 }}>
        <Form modifiers={[scrollContentBackground('hidden')]}>
          <Section
            title={pc ? 'PC' : 'Empareja tu PC'}
            footer={
              <Text>
                {moved && pc
                  ? 'Al cambiar la dirección hace falta el PIN otra vez.'
                  : 'Abre MoonlightWeb en el PC: ahí están la dirección y un PIN de un solo uso.'}
              </Text>
            }>
            <TextField
              text={urlText}
              placeholder="Dirección, p. ej. enlace.midominio.com"
              autoFocus={!pc}
              onTextChange={setUrl}
              modifiers={[keyboardType('url'), textContentType('URL'), textInputAutocapitalization('never'), autocorrectionDisabled(), submitLabel('next')]}
            />
            <TextField
              text={pinText}
              placeholder={needsPin ? 'PIN que muestra el PC' : 'PIN (sin cambios)'}
              autoFocus={params.pin === '1'}
              onTextChange={setPin}
              modifiers={[keyboardType('numeric'), textContentType('oneTimeCode'), submitLabel('go'), onSubmit(save)]}
            />
            <TextField
              text={nameText}
              placeholder="Nombre (Mi PC)"
              onTextChange={setName}
              modifiers={[textInputAutocapitalization('words'), submitLabel('done'), onSubmit(save)]}
            />
          </Section>

          <Section
            title="Transmisión"
            footer={<Text>Automática usa MoonlightWeb y, si no está, Apollo. El modo ventanas siempre usa MoonlightWeb. Se aplica al guardar.</Text>}>
            <Picker<Transmission>
              label="Transmisión"
              selection={transmission}
              onSelectionChange={(t) => {
                haptic.select();
                setTransmission(t);
              }}
              modifiers={[pickerStyle('segmented')]}>
              <Text modifiers={[tag('auto')]}>Automática</Text>
              <Text modifiers={[tag('apollo')]}>Apollo</Text>
              <Text modifiers={[tag('moonlightweb')]}>MoonlightWeb</Text>
            </Picker>
          </Section>

          {busy === 'save' ? (
            <Section>
              <Label title="Conectando con el PC…" systemImage="antenna.radiowaves.left.and.right" />
              <ProgressView />
            </Section>
          ) : null}

          {error ? (
            <Section>
              <Label title={error} systemImage="exclamationmark.triangle.fill" modifiers={[foregroundStyle('red')]} />
            </Section>
          ) : null}

          {pc ? (
            <Section>
              <Button label={busy === 'apps' ? 'Actualizando…' : 'Actualizar aplicaciones'} systemImage="arrow.clockwise" onPress={refresh} />
              <Button label="Olvidar este PC" systemImage="trash" role="destructive" onPress={forget} />
            </Section>
          ) : null}
        </Form>
      </Host>
    </>
  );
}
