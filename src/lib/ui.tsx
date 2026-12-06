import { router } from 'expo-router';
import { SymbolView, type SFSymbol } from 'expo-symbols';
import { Children, type ComponentRef, type ReactNode, useRef, useState } from 'react';
import { ActivityIndicator, type LayoutRectangle, Pressable, StyleSheet, Text, TextInput, type TextInputProps, View } from 'react-native';
import Animated from 'react-native-reanimated';

import { appear, haptic, PressableScale, reflow, vanish } from './motion';
import { type Accent, accent, color, ease, radius, rounded } from './theme';

export { color } from './theme';

/** Boton redondo de la barra de navegacion. */
export function HeaderButton({ icon, label, onPress, tint }: { icon: SFSymbol; label: string; onPress: () => void; tint?: boolean }) {
  return (
    <PressableScale accessibilityRole="button" accessibilityLabel={label} onPress={onPress} scale={0.88} hitSlop={6} style={s.header}>
      <SymbolView name={icon} size={17} weight="semibold" tintColor={tint ? color.tint : color.label} />
    </PressableScale>
  );
}

export const closeButton = () => <HeaderButton icon="xmark" label="Cerrar" onPress={() => router.back()} />;

/** Un icono SF sobre un cuadro del color de su tipo. */
export function IconTile({ icon, tone = 'neutral', size = 36 }: { icon: SFSymbol; tone?: Accent; size?: number }) {
  const a = accent[tone];
  return (
    <View style={[s.iconTile, { width: size, height: size, borderRadius: size * 0.3, backgroundColor: a.bg }]}>
      <SymbolView name={icon} size={size * 0.52} weight="medium" tintColor={a.fg} />
    </View>
  );
}

export function Section({ title, footer, children }: { title?: string; footer?: string; children: ReactNode }) {
  const rows = Children.toArray(children).filter(Boolean);
  return (
    <Animated.View layout={reflow} style={s.section}>
      {title ? <Text style={s.title}>{title}</Text> : null}
      <View style={s.group}>
        {rows.map((r, i) => (
          <View key={i}>
            {i > 0 ? <View style={s.line} /> : null}
            {r}
          </View>
        ))}
      </View>
      {footer ? <Text style={s.footer}>{footer}</Text> : null}
    </Animated.View>
  );
}

export function Row(props: {
  title: string;
  detail?: string;
  icon?: SFSymbol;
  tone?: Accent;
  onPress?: () => void;
  disabled?: boolean;
  destructive?: boolean;
  accent?: boolean;
  chevron?: boolean;
  busy?: boolean;
  right?: ReactNode;
}) {
  const body = (pressed: boolean) => (
    <View style={[s.row, pressed && { backgroundColor: color.pressed }]}>
      {props.icon ? <IconTile icon={props.icon} tone={props.destructive ? 'neutral' : (props.tone ?? 'desktop')} size={30} /> : null}
      <View style={s.text}>
        <Text style={[s.label, props.accent && { color: color.tint }, props.destructive && { color: color.red }]}>{props.title}</Text>
        {props.detail ? <Text style={s.detail}>{props.detail}</Text> : null}
      </View>
      {props.busy ? <ActivityIndicator /> : props.right}
      {props.chevron && !props.busy ? <SymbolView name="chevron.right" size={13} weight="semibold" tintColor={color.third} /> : null}
    </View>
  );
  if (!props.onPress) return body(false);
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={props.detail ? `${props.title}, ${props.detail}` : props.title}
      accessibilityState={{ disabled: props.disabled, busy: props.busy }}
      disabled={props.disabled}
      onPress={props.onPress}
      style={props.disabled ? { opacity: 0.4 } : null}>
      {({ pressed }) => body(pressed)}
    </Pressable>
  );
}

/**
 * Control segmentado con la pastilla que se desliza a la opcion elegida.
 * Cambiar una opcion es frecuente: 200 ms y un toque de seleccion.
 */
export function Choice<T extends string | number>(props: {
  title?: string;
  value: T;
  options: { label: string; value: T }[];
  disabled?: boolean;
  onChange: (v: T) => void;
}) {
  const [boxes, setBoxes] = useState<Record<string, LayoutRectangle>>({});
  const on = boxes[String(props.value)];
  return (
    <View style={[s.choiceRow, !props.title && { paddingVertical: 8 }]}>
      {props.title ? <Text style={[s.label, s.choiceTitle]}>{props.title}</Text> : null}
      <View style={[s.segments, props.disabled && { opacity: 0.5 }]} accessibilityRole="radiogroup">
        {on ? (
          <Animated.View
            pointerEvents="none"
            style={[
              s.pill,
              {
                left: on.x,
                top: on.y,
                width: on.width,
                height: on.height,
                transitionProperty: ['left', 'top', 'width', 'height'],
                transitionDuration: 220,
                transitionTimingFunction: ease.cssOut,
              },
            ]}
          />
        ) : null}
        {props.options.map((o) => {
          const selected = o.value === props.value;
          return (
            <Pressable
              key={String(o.value)}
              accessibilityRole="radio"
              accessibilityLabel={o.label}
              accessibilityState={{ selected, disabled: props.disabled }}
              disabled={props.disabled}
              onLayout={(e) => {
                const l = e.nativeEvent.layout;
                setBoxes((b) => ({ ...b, [String(o.value)]: l }));
              }}
              onPress={() => {
                if (selected) return;
                haptic.select();
                props.onChange(o.value);
              }}
              style={s.segment}>
              <Text style={[s.segmentText, selected && s.segmentOn]}>{o.label}</Text>
            </Pressable>
          );
        })}
      </View>
    </View>
  );
}

/** Campo de texto dentro de una seccion: todo el renglon enfoca. */
export function Field({ label, icon, ...props }: { label: string; icon?: SFSymbol } & TextInputProps) {
  const input = useRef<ComponentRef<typeof TextInput>>(null);
  return (
    <Pressable accessible={false} style={s.field} onPress={() => input.current?.focus()}>
      {icon ? <SymbolView name={icon} size={18} tintColor={color.second} style={{ width: 24 }} /> : null}
      <Text style={s.fieldLabel}>{label}</Text>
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

/** Boton principal: lleno (accion de la pantalla) o tintado (secundaria). */
export function Button(props: {
  title: string;
  icon?: SFSymbol;
  onPress: () => void;
  busy?: boolean;
  disabled?: boolean;
  kind?: 'filled' | 'tinted' | 'plain' | 'danger';
}) {
  const kind = props.kind ?? 'filled';
  const fg = kind === 'filled' ? 'white' : kind === 'danger' ? color.red : color.tint;
  const bg = kind === 'filled' ? color.tint : kind === 'tinted' ? 'rgba(10, 132, 255, 0.14)' : kind === 'danger' ? 'rgba(255, 59, 48, 0.12)' : 'transparent';
  return (
    <PressableScale
      accessibilityRole="button"
      accessibilityLabel={props.title}
      accessibilityState={{ disabled: props.disabled, busy: props.busy }}
      disabled={props.disabled || props.busy}
      onPress={props.onPress}
      style={[s.button, { backgroundColor: bg }]}>
      {props.busy ? (
        <ActivityIndicator color={kind === 'filled' ? 'white' : undefined} />
      ) : props.icon ? (
        <SymbolView name={props.icon} size={17} weight="semibold" tintColor={fg} />
      ) : null}
      <Text style={[s.buttonText, { color: fg }]}>{props.title}</Text>
    </PressableScale>
  );
}

/** Aviso dentro de la pantalla (error o informacion), con entrada suave. */
export function Banner({ text, tone = 'error', action }: { text: string; tone?: 'error' | 'info'; action?: { title: string; onPress: () => void } }) {
  const fg = tone === 'error' ? color.red : color.tint;
  return (
    <Animated.View entering={appear} exiting={vanish} layout={reflow} accessibilityRole="alert" style={[s.banner, { backgroundColor: tone === 'error' ? 'rgba(255, 59, 48, 0.1)' : 'rgba(10, 132, 255, 0.1)' }]}>
      <SymbolView name={tone === 'error' ? 'exclamationmark.triangle.fill' : 'info.circle.fill'} size={18} tintColor={fg} />
      <Text selectable style={s.bannerText}>
        {text}
      </Text>
      {action ? (
        <PressableScale accessibilityRole="button" onPress={action.onPress} scale={0.92} style={s.bannerAction}>
          <Text style={[s.bannerActionText, { color: fg }]}>{action.title}</Text>
        </PressableScale>
      ) : null}
    </Animated.View>
  );
}

/** Titulo grande de un bloque dentro de una pantalla. */
export function Heading({ children, right }: { children: string; right?: ReactNode }) {
  return (
    <View style={s.heading}>
      <Text accessibilityRole="header" style={s.headingText}>
        {children}
      </Text>
      {right}
    </View>
  );
}

const s = StyleSheet.create({
  header: { width: 36, height: 36, borderRadius: 18, alignItems: 'center', justifyContent: 'center', backgroundColor: color.fill },
  iconTile: { alignItems: 'center', justifyContent: 'center', borderCurve: 'continuous' },
  section: { width: '100%', maxWidth: 680, alignSelf: 'center', gap: 8 },
  title: { color: color.second, fontSize: 13, fontWeight: '600', textTransform: 'uppercase', letterSpacing: 0.4, paddingHorizontal: 18 },
  group: { backgroundColor: color.card, borderRadius: radius.tile, borderCurve: 'continuous', overflow: 'hidden' },
  line: { height: StyleSheet.hairlineWidth, backgroundColor: color.line, marginLeft: 60 },
  footer: { color: color.second, fontSize: 13, lineHeight: 18, paddingHorizontal: 18 },
  row: { minHeight: 54, flexDirection: 'row', alignItems: 'center', gap: 14, paddingHorizontal: 16, paddingVertical: 10 },
  text: { flexGrow: 1, flexShrink: 1, gap: 2 },
  label: { color: color.label, fontSize: 17 },
  detail: { color: color.second, fontSize: 14, lineHeight: 19 },
  choiceRow: { minHeight: 54, flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center', gap: 12, paddingHorizontal: 16, paddingVertical: 10 },
  choiceTitle: { flexGrow: 1, flexShrink: 1 },
  segments: { flexDirection: 'row', flexWrap: 'wrap', padding: 3, borderRadius: radius.control, borderCurve: 'continuous', backgroundColor: color.fill },
  pill: { position: 'absolute', borderRadius: 11, borderCurve: 'continuous', backgroundColor: color.well, boxShadow: '0 1px 3px rgba(0, 0, 0, 0.14)' },
  segment: { minHeight: 36, minWidth: 48, paddingHorizontal: 14, alignItems: 'center', justifyContent: 'center' },
  segmentText: { color: color.second, fontSize: 15, fontWeight: '500', fontVariant: ['tabular-nums'] },
  segmentOn: { color: color.label, fontWeight: '600' },
  field: { minHeight: 54, flexDirection: 'row', alignItems: 'center', paddingHorizontal: 16, gap: 12 },
  fieldLabel: { color: color.label, fontSize: 17, width: 92 },
  input: { flex: 1, color: color.label, fontSize: 17, paddingVertical: 14 },
  button: {
    minHeight: 52,
    paddingHorizontal: 22,
    borderRadius: 16,
    borderCurve: 'continuous',
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'center',
    gap: 8,
  },
  buttonText: { fontSize: 17, fontWeight: '600' },
  banner: {
    width: '100%',
    maxWidth: 680,
    alignSelf: 'center',
    flexDirection: 'row',
    alignItems: 'center',
    gap: 12,
    padding: 14,
    borderRadius: 16,
    borderCurve: 'continuous',
  },
  bannerText: { flex: 1, color: color.label, fontSize: 15, lineHeight: 20 },
  bannerAction: { minHeight: 36, paddingHorizontal: 12, justifyContent: 'center' },
  bannerActionText: { fontSize: 15, fontWeight: '600' },
  heading: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 12 },
  headingText: { color: color.label, fontSize: 22, fontWeight: '700', fontFamily: rounded },
});
