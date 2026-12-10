import { Host } from '@expo/ui';
import { Button, Form, LabeledContent, Picker, Section, Text, Toggle } from '@expo/ui/swift-ui';
import { foregroundStyle, pickerStyle, scrollContentBackground, tag } from '@expo/ui/swift-ui/modifiers';
import { router, Stack } from 'expo-router';
import { useState } from 'react';

import { probe as runProbe } from '../lib/connect';
import { haptic } from '../lib/motion';
import { setSettings, type Saver, type Settings, update, useStore } from '../lib/store';

/** Una opcion de menu nativo con su etiqueta. */
function Choose<T extends string | number>(props: {
  label: string;
  icon?: Parameters<typeof Picker>[0]['systemImage'];
  value: T;
  options: [T, string][];
  onChange: (v: T) => void;
  segmented?: boolean;
}) {
  return (
    <Picker<T>
      label={props.label}
      systemImage={props.icon}
      selection={props.value}
      onSelectionChange={(v) => {
        haptic.select();
        props.onChange(v);
      }}
      modifiers={[pickerStyle(props.segmented ? 'segmented' : 'menu')]}>
      {props.options.map(([v, l]) => (
        <Text key={String(v)} modifiers={[tag(v)]}>
          {l}
        </Text>
      ))}
    </Picker>
  );
}

export default function SettingsScreen() {
  const { settings: v, probe } = useStore();
  const [busy, setBusy] = useState(false);
  const set = (s: Partial<Settings>) => setSettings(s);
  const save = (s: Partial<Saver>) => set({ saver: { ...v.saver, ...s } });

  // Solo a mano: la medicion usa el decodificador del iPad un momento.
  const measure = async () => {
    if (busy) return;
    setBusy(true);
    update({ probe: null });
    try {
      await runProbe();
      haptic.success();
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
      <Stack.Title>Ajustes</Stack.Title>
      <Stack.Toolbar placement="left">
        <Stack.Toolbar.Button icon="xmark" accessibilityLabel="Cerrar" onPress={() => router.back()} />
      </Stack.Toolbar>
      <Host style={{ flex: 1 }}>
        <Form modifiers={[scrollContentBackground('hidden')]}>
          <Section title="Apariencia">
            <Choose<Settings['appearance']>
              label="Apariencia"
              segmented
              value={v.appearance}
              options={[
                ['auto', 'Sistema'],
                ['light', 'Claro'],
                ['dark', 'Oscuro'],
              ]}
              onChange={(appearance) => set({ appearance })}
            />
          </Section>

          <Section
            title="Conexión"
            footer={<Text>Automático usa UDP, con menos retraso, y TCP si la red bloquea UDP. Solo TCP sirve si UDP llega pero va mal.</Text>}>
            <Choose
              label="Transporte"
              icon="network"
              value={v.transport}
              options={[
                ['auto', 'Automático'],
                ['tcp', 'Solo TCP'],
              ]}
              onChange={(transport) => set({ transport })}
            />
          </Section>

          <Section title="Video" footer={<Text>{`Color 4:4:4: texto de color más nítido. ${result}`}</Text>}>
            <Choose label="Bitrate" icon="speedometer" value={v.mbps} options={[20, 50, 100, 150].map((n) => [n, `${n} Mbps`] as [number, string])} onChange={(mbps) => set({ mbps })} />
            <Choose
              label="Imágenes por segundo"
              icon="film.stack"
              value={v.fps}
              options={[
                [0, 'Automático'],
                [30, '30'],
                [60, '60'],
                [120, '120'],
              ]}
              onChange={(fps) => set({ fps })}
            />
            <Choose<Settings['color']>
              label="Color"
              icon="paintpalette"
              value={v.color}
              options={[
                ['auto', 'Automático'],
                ['444', '4:4:4'],
                ['420', '4:2:0'],
              ]}
              onChange={(color) => set({ color })}
            />
            <Button label={busy ? 'Midiendo…' : 'Medir 4:4:4 ahora'} systemImage="eyedropper" onPress={measure} />
          </Section>

          <Section
            title="Ventanas"
            footer={<Text>Retina se ve tan nítido como una app del iPad. Con menos nitidez caben más ventanas a la vez en el PC y la red trabaja menos. Se aplica al conectar.</Text>}>
            <Choose
              label="Nitidez"
              icon="rectangle.3.group"
              value={v.windowScale}
              options={[
                [200, 'Retina'],
                [150, 'Media'],
                [100, 'Ligera'],
              ]}
              onChange={(windowScale) => set({ windowScale })}
            />
          </Section>

          <Section
            title="Modo ahorro"
            footer={
              <Text>
                Gasta menos datos y responde mejor en un Wi-Fi malo. Manual: solo desde el menú de la transmisión. Automático: también cuando la red va mal. Siempre: desde que conectas, y entonces puedes bajar además el color y la nitidez.
              </Text>
            }>
            <Choose<Saver['mode']>
              label="Activación"
              icon="leaf"
              value={v.saver.mode}
              options={[
                ['manual', 'Manual'],
                ['auto', 'Automático'],
                ['always', 'Siempre'],
              ]}
              onChange={(mode) => save({ mode })}
            />
            <Choose label="Límite de datos" icon="speedometer" value={v.saver.mbps} options={[3, 5, 8, 12, 20].map((n) => [n, `${n} Mbps`] as [number, string])} onChange={(mbps) => save({ mbps })} />
            <Choose label="Fluidez" icon="film.stack" value={v.saver.fps} options={[20, 30, 45, 60].map((n) => [n, `${n} fps`] as [number, string])} onChange={(fps) => save({ fps })} />
            <Choose
              label="Compresión"
              icon="arrow.down.right.and.arrow.up.left"
              value={v.saver.qp}
              options={[
                [22, 'Baja'],
                [24, 'Media'],
                [28, 'Alta'],
              ]}
              onChange={(qp) => save({ qp })}
            />
            <Choose label="Sonido" icon="speaker.wave.2" value={v.saver.audio} options={[64, 96, 128].map((n) => [n, `${n} kbps`] as [number, string])} onChange={(audio) => save({ audio })} />
            {v.saver.mode === 'always' ? (
              <>
                <Choose<Saver['color']>
                  label="Color"
                  icon="paintpalette"
                  value={v.saver.color}
                  options={[
                    ['444', 'El de Video'],
                    ['420', '4:2:0'],
                  ]}
                  onChange={(c) => save({ color: c })}
                />
                <Choose
                  label="Nitidez de ventanas"
                  icon="rectangle.3.group"
                  value={v.saver.windowScale}
                  options={[
                    [200, 'Retina'],
                    [150, 'Media'],
                    [100, 'Ligera'],
                  ]}
                  onChange={(windowScale) => save({ windowScale })}
                />
              </>
            ) : null}
          </Section>

          <Section title="Mouse y trackpad" footer={<Text>Con la captura, el puntero del iPad desaparece y no se activan las barras de los bordes.</Text>}>
            <Toggle label="Capturar el mouse" systemImage="cursorarrow" isOn={v.capture} onIsOnChange={(capture) => set({ capture })} />
            <Toggle label="Desplazamiento natural" systemImage="arrow.up.and.down" isOn={v.naturalScroll} onIsOnChange={(naturalScroll) => set({ naturalScroll })} />
            <Choose
              label="Velocidad"
              icon="gauge.with.dots.needle.50percent"
              value={v.sensitivity}
              options={[0.5, 0.75, 1, 1.5, 2].map((n) => [n, `${n}×`.replace('.', ',')] as [number, string])}
              onChange={(sensitivity) => set({ sensitivity })}
            />
          </Section>

          <Section title="Teclado" footer={<Text>El menú de la transmisión también se abre con un toque de tres dedos.</Text>}>
            <Shortcut keys="⌃⌥M" what="Abrir el menú" />
            <Shortcut keys="⌃⌥↑ ⌃⌥↓" what="Escala del PC" />
            <Shortcut keys="⌃⌥ + número" what="F1 a F10; con − y =, F11 y F12" />
            <Shortcut keys="⌘." what="Esc" />
            <Shortcut keys="⌥ + letra" what="Alt; con números escribe @, #…" />
            <Shortcut keys="⌘C ⌘V" what="Copiar y pegar con el PC" />
          </Section>

          <Section title="Diagnóstico">
            <Toggle label="Mostrar estadísticas" systemImage="chart.bar" isOn={v.stats} onIsOnChange={(stats) => set({ stats })} />
          </Section>
        </Form>
      </Host>
    </>
  );
}

function Shortcut({ keys, what }: { keys: string; what: string }) {
  return (
    <LabeledContent label={what}>
      <Text modifiers={[foregroundStyle({ type: 'hierarchical', style: 'secondary' })]}>{keys}</Text>
    </LabeledContent>
  );
}
