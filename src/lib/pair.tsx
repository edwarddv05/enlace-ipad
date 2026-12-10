import { Host } from '@expo/ui';
import { Form, Image, Label, ProgressView, Section, Text, TextField, useNativeState, VStack } from '@expo/ui/swift-ui';
import {
  autocorrectionDisabled,
  controlSize,
  font,
  foregroundStyle,
  frame,
  keyboardType,
  multilineTextAlignment,
  onSubmit,
  padding,
  scrollContentBackground,
  submitLabel,
  symbolEffect,
  textContentType,
  textInputAutocapitalization,
} from '@expo/ui/swift-ui/modifiers';
import { router, Stack } from 'expo-router';
import { useEffect, useState } from 'react';
import { Platform } from 'react-native';

import Enlace from '../../modules/enlace';
import { errorText, withCertificate } from './connect';
import { haptic } from './motion';
import { savePc } from './store';

const clean = (u: string) => {
  const t = u.trim().replace(/\/+$/, '');
  return t && !t.includes('://') ? 'https://' + t : t;
};

type Step = 'address' | 'pin' | 'linking' | 'done';

/**
 * Enlazar un PC nuevo en dos pasos nativos: donde esta y su PIN. Todo es un
 * borrador local hasta pulsar Emparejar: solo entonces se le pregunta al PC.
 */
export function Pair() {
  const [step, setStep] = useState<Step>('address');
  const [url, setUrl] = useState('');
  const [name, setName] = useState('');
  const [pin, setPin] = useState('');
  const [error, setError] = useState('');
  const urlText = useNativeState('');
  const nameText = useNativeState('');
  const pinText = useNativeState('');
  const address = clean(url);
  const host = address.replace(/^https:\/\//, '');
  const okAddress = /^https:\/\/[^\s/]+$/.test(address);
  const okPin = pin.trim().length >= 4;
  const title = name.trim() || 'Mi PC';

  const next = () => {
    if (!okAddress) return;
    haptic.select();
    setError('');
    setStep('pin');
  };

  const pair = async () => {
    if (!okAddress || !okPin || step === 'linking') return;
    setError('');
    setStep('linking');
    try {
      const device = Platform.OS === 'ios' && Platform.isPad ? 'iPad (Enlace)' : 'iPhone (Enlace)';
      const hostId = await withCertificate(address, () => Enlace.pair(address, pin.trim(), device));
      const apps = await Enlace.apps(address, 'auto');
      savePc({ id: String(Date.now()), name: title, url: address, hostId, apps, transmission: 'auto' });
      haptic.success();
      setStep('done');
    } catch (e) {
      haptic.error();
      setError(errorText(e));
      setPin('');
      pinText.set('');
      setStep('pin');
    }
  };

  // Enlazado: se ve un momento y vuelve al inicio, donde ya esta el PC.
  useEffect(() => {
    if (step !== 'done') return;
    const t = setTimeout(() => router.back(), 1500);
    return () => clearTimeout(t);
  }, [step]);

  const working = step === 'linking' || step === 'done';
  return (
    <>
      {/* Dos campos: la hoja no necesita mas alto que eso. */}
      <Stack.Screen options={{ sheetAllowedDetents: [0.42] }} />
      <Stack.Title>{step === 'pin' ? 'PIN' : 'Añadir PC'}</Stack.Title>
      <Stack.Toolbar placement="left">
        {step === 'pin' ? (
          <Stack.Toolbar.Button icon="chevron.left" accessibilityLabel="Atrás" onPress={() => setStep('address')} />
        ) : (
          <Stack.Toolbar.Button icon="xmark" accessibilityLabel="Cancelar" disabled={working} onPress={() => router.back()} />
        )}
      </Stack.Toolbar>
      <Stack.Toolbar placement="right">
        {step === 'address' ? (
          <Stack.Toolbar.Button variant="done" disabled={!okAddress} onPress={next}>
            Siguiente
          </Stack.Toolbar.Button>
        ) : (
          <Stack.Toolbar.Button variant="done" disabled={step !== 'pin' || !okPin} onPress={pair}>
            Emparejar
          </Stack.Toolbar.Button>
        )}
      </Stack.Toolbar>
      <Host style={{ flex: 1 }}>
        {step === 'address' ? (
          <Form modifiers={[scrollContentBackground('hidden')]}>
            <Section>
              <TextField
                text={urlText}
                placeholder="Dirección, p. ej. enlace.midominio.com"
                autoFocus
                onTextChange={setUrl}
                modifiers={[keyboardType('url'), textContentType('URL'), textInputAutocapitalization('never'), autocorrectionDisabled(), submitLabel('next'), onSubmit(next)]}
              />
              <TextField
                text={nameText}
                placeholder="Nombre (Mi PC)"
                onTextChange={setName}
                modifiers={[textInputAutocapitalization('words'), submitLabel('next'), onSubmit(next)]}
              />
            </Section>
          </Form>
        ) : null}

        {step === 'pin' ? (
          <Form modifiers={[scrollContentBackground('hidden')]}>
            <Section>
              <TextField
                text={pinText}
                placeholder="PIN que muestra el PC"
                autoFocus
                onTextChange={(t) => setPin(t.replace(/\D/g, ''))}
                modifiers={[
                  keyboardType('numeric'),
                  textContentType('oneTimeCode'),
                  font({ textStyle: 'title', design: 'monospaced', weight: 'semibold' }),
                  submitLabel('go'),
                  onSubmit(pair),
                ]}
              />
            </Section>
            {error ? (
              <Section>
                <Label title={error} systemImage="exclamationmark.triangle.fill" modifiers={[foregroundStyle('red')]} />
              </Section>
            ) : null}
          </Form>
        ) : null}

        {step === 'linking' ? (
          <VStack spacing={16} modifiers={[frame({ maxWidth: 10000, maxHeight: 10000 })]}>
            <ProgressView modifiers={[controlSize('extraLarge')]} />
            <Text modifiers={[font({ textStyle: 'title2', weight: 'bold' })]}>Enlazando</Text>
            <Text modifiers={[foregroundStyle('secondary')]}>{host}</Text>
          </VStack>
        ) : null}

        {step === 'done' ? <Done name={title} /> : null}
      </Host>
    </>
  );
}

/** Enlazado: la marca de verificacion rebota una vez. */
function Done({ name }: { name: string }) {
  const bounce = useNativeState(0);
  useEffect(() => {
    bounce.set(1);
  }, [bounce]);
  return (
    <VStack spacing={14} modifiers={[frame({ maxWidth: 10000, maxHeight: 10000 }), padding({ all: 24 })]}>
      <Image systemName="checkmark.circle.fill" size={84} color="green" modifiers={[symbolEffect({ effect: 'bounce' }, { value: bounce })]} />
      <Text modifiers={[font({ textStyle: 'largeTitle', weight: 'bold' })]}>Enlazado</Text>
      <Text modifiers={[foregroundStyle('secondary'), multilineTextAlignment('center')]}>{`${name} ya está en tu iPad.`}</Text>
    </VStack>
  );
}
