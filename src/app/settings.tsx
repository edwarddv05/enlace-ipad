import { Stack } from 'expo-router';
import { useState } from 'react';
import { ScrollView, StyleSheet, Switch } from 'react-native';

import { probe as runProbe } from '../lib/connect';
import { setSettings, update, useStore } from '../lib/store';
import { color } from '../lib/theme';
import { Choice, closeButton, Row, Section } from '../lib/ui';

export default function SettingsScreen() {
  const { settings: v, probe } = useStore();
  const [busy, setBusy] = useState(false);

  // Solo a mano: la medicion usa el decodificador del iPad un momento.
  const measure = async () => {
    setBusy(true);
    update({ probe: null });
    try {
      await runProbe();
    } finally {
      setBusy(false);
    }
  };

  const result = !probe
    ? 'Se mide la primera vez que conectes.'
    : probe.ok
      ? probe.hardware
        ? 'Este iPad lo muestra por hardware: en automático se usa.'
        : 'Este iPad solo lo muestra por software: en automático no se usa.'
      : probe.error
        ? `Este iPad no lo decodifica (${probe.error}).`
        : `Este iPad lo reduce a 4:2:0 (${probe.format}).`;

  return (
    <>
      <Stack.Screen options={{ headerLeft: closeButton }} />
      <ScrollView style={{ backgroundColor: color.page }} contentInsetAdjustmentBehavior="automatic" contentContainerStyle={s.page}>
        <Section
          title="Conexión"
          footer="Automático usa UDP, con menos retraso, y TCP si la red bloquea UDP. Solo TCP sirve si UDP llega pero va mal.">
          <Choice
            title="Transporte"
            value={v.transport}
            options={[
              { label: 'Automático', value: 'auto' },
              { label: 'Solo TCP', value: 'tcp' },
            ]}
            onChange={(transport) => setSettings({ transport })}
          />
        </Section>

        <Section title="Video" footer={`Color 4:4:4: texto de color más nítido. ${result}`}>
          <Choice
            title="Bitrate (Mbps)"
            value={v.mbps}
            options={[20, 50, 100, 150].map((n) => ({ label: String(n), value: n }))}
            onChange={(mbps) => setSettings({ mbps })}
          />
          <Choice
            title="Imágenes por segundo"
            value={v.fps}
            options={[
              { label: 'Auto', value: 0 },
              { label: '30', value: 30 },
              { label: '60', value: 60 },
              { label: '120', value: 120 },
            ]}
            onChange={(fps) => setSettings({ fps })}
          />
          <Choice<'auto' | '444' | '420'>
            title="Color"
            value={v.color}
            options={[
              { label: 'Auto', value: 'auto' },
              { label: '4:4:4', value: '444' },
              { label: '4:2:0', value: '420' },
            ]}
            onChange={(c) => setSettings({ color: c })}
          />
          <Row title={busy ? 'Midiendo…' : 'Medir 4:4:4 ahora'} icon="eyedropper" accent busy={busy} disabled={busy} onPress={measure} />
        </Section>

        <Section
          title="Ventanas"
          footer="Retina se ve igual de nítido que una app del iPad. Con menos nitidez caben más ventanas a la vez en el PC y la red trabaja menos. Se aplica al conectar.">
          <Choice
            title="Nitidez"
            value={v.windowScale}
            options={[
              { label: 'Retina', value: 200 },
              { label: 'Media', value: 150 },
              { label: 'Ligera', value: 100 },
            ]}
            onChange={(windowScale) => setSettings({ windowScale })}
          />
        </Section>

        <Section title="Mouse y trackpad" footer="Con la captura, el puntero del iPad desaparece y no se activan las barras de los bordes.">
          <Row title="Capturar el mouse" icon="cursorarrow" right={<Switch value={v.capture} onValueChange={(capture) => setSettings({ capture })} />} />
          <Row
            title="Desplazamiento natural"
            icon="arrow.up.and.down"
            right={<Switch value={v.naturalScroll} onValueChange={(naturalScroll) => setSettings({ naturalScroll })} />}
          />
          <Choice
            title="Velocidad"
            value={v.sensitivity}
            options={[0.5, 0.75, 1, 1.5, 2].map((n) => ({ label: `${n}×`.replace('.', ','), value: n }))}
            onChange={(sensitivity) => setSettings({ sensitivity })}
          />
        </Section>

        <Section title="Teclado" footer="El menú de la transmisión también se abre con un toque de tres dedos.">
          <Row title="⌃⌥M" detail="Abrir el menú" icon="command" tone="neutral" />
          <Row title="⌃⌥↑ y ⌃⌥↓" detail="Cambiar la escala del PC" icon="plus.magnifyingglass" tone="neutral" />
          <Row title="⌘." detail="Esc" icon="escape" tone="neutral" />
          <Row title="⌥ izquierda + letra" detail="Alt. Con números y signos escribe @, # y los demás." icon="option" tone="neutral" />
          <Row title="⌘C y ⌘V" detail="Copiar y pegar entre el iPad y el PC" icon="doc.on.clipboard" tone="neutral" />
        </Section>

        <Section title="Diagnóstico">
          <Row title="Mostrar estadísticas" icon="chart.bar" right={<Switch value={v.stats} onValueChange={(stats) => setSettings({ stats })} />} />
        </Section>
      </ScrollView>
    </>
  );
}

const s = StyleSheet.create({ page: { padding: 20, paddingBottom: 40, gap: 28 } });
