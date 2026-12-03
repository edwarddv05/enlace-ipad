import { router } from 'expo-router';
import { SymbolView, type SFSymbol } from 'expo-symbols';
import { Children, type ReactNode } from 'react';
import { PlatformColor, Pressable, StyleSheet, Text, View } from 'react-native';

export const color = {
  page: PlatformColor('systemGroupedBackground'),
  cell: PlatformColor('secondarySystemGroupedBackground'),
  pressed: PlatformColor('systemGray4'),
  label: PlatformColor('label'),
  second: PlatformColor('secondaryLabel'),
  third: PlatformColor('tertiaryLabel'),
  line: PlatformColor('separator'),
  tint: PlatformColor('systemBlue'),
  red: PlatformColor('systemRed'),
};

export function HeaderButton({ icon, label, onPress }: { icon: SFSymbol; label: string; onPress: () => void }) {
  return (
    <Pressable accessibilityRole="button" accessibilityLabel={label} onPress={onPress} style={s.header}>
      <SymbolView name={icon} size={20} tintColor={color.tint} />
    </Pressable>
  );
}

export const closeButton = () => <HeaderButton icon="xmark" label="Cerrar" onPress={() => router.back()} />;

export function Section({ title, footer, children }: { title?: string; footer?: string; children: ReactNode }) {
  const rows = Children.toArray(children);
  return (
    <View style={s.section}>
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
    </View>
  );
}

export function Row(props: {
  title: string;
  detail?: string;
  icon?: SFSymbol;
  onPress?: () => void;
  disabled?: boolean;
  destructive?: boolean;
  accent?: boolean;
  right?: ReactNode;
}) {
  const body = (
    <>
      {props.icon ? <SymbolView name={props.icon} size={22} tintColor={color.tint} /> : null}
      <View style={s.text}>
        <Text style={[s.label, props.accent && { color: color.tint }, props.destructive && { color: color.red }]}>{props.title}</Text>
        {props.detail ? <Text style={s.detail}>{props.detail}</Text> : null}
      </View>
      {props.right}
    </>
  );
  if (!props.onPress) return <View style={s.row}>{body}</View>;
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={props.detail ? `${props.title}, ${props.detail}` : props.title}
      disabled={props.disabled}
      onPress={props.onPress}
      style={({ pressed }) => [s.row, pressed && { backgroundColor: color.pressed }, props.disabled && { opacity: 0.4 }]}>
      {body}
    </Pressable>
  );
}

export function Choice<T extends string | number>(props: {
  title: string;
  value: T;
  options: { label: string; value: T }[];
  disabled?: boolean;
  onChange: (v: T) => void;
}) {
  return (
    <View style={[s.row, s.wrap]}>
      <Text style={[s.label, s.text]}>{props.title}</Text>
      <View style={s.segments}>
        {props.options.map((o) => {
          const on = o.value === props.value;
          return (
            <Pressable
              key={o.label}
              accessibilityRole="radio"
              accessibilityState={{ selected: on, disabled: props.disabled }}
              disabled={props.disabled}
              onPress={() => props.onChange(o.value)}
              style={[s.segment, on && { backgroundColor: color.tint }]}>
              <Text style={[s.segmentText, on && s.segmentOn]}>{o.label}</Text>
            </Pressable>
          );
        })}
      </View>
    </View>
  );
}

const s = StyleSheet.create({
  header: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  section: { width: '100%', maxWidth: 640, alignSelf: 'center', gap: 8 },
  title: { color: color.second, fontSize: 15, fontWeight: '600', paddingHorizontal: 16 },
  group: { backgroundColor: color.cell, borderRadius: 20, borderCurve: 'continuous', overflow: 'hidden' },
  line: { height: StyleSheet.hairlineWidth, backgroundColor: color.line, marginLeft: 16 },
  footer: { color: color.second, fontSize: 13, lineHeight: 18, paddingHorizontal: 16 },
  row: { minHeight: 52, flexDirection: 'row', alignItems: 'center', gap: 14, paddingHorizontal: 16, paddingVertical: 10 },
  wrap: { flexWrap: 'wrap' },
  text: { flexGrow: 1, flexShrink: 1, gap: 2 },
  label: { color: color.label, fontSize: 17 },
  detail: { color: color.second, fontSize: 15 },
  segments: { flexDirection: 'row', flexWrap: 'wrap', gap: 4 },
  segment: { minHeight: 44, minWidth: 52, paddingHorizontal: 14, borderRadius: 22, alignItems: 'center', justifyContent: 'center' },
  segmentText: { color: color.label, fontSize: 15, fontVariant: ['tabular-nums'] },
  segmentOn: { color: 'white', fontWeight: '600' },
});
