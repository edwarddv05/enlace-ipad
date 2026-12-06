import { GlassView, isGlassEffectAPIAvailable, isLiquidGlassAvailable } from 'expo-glass-effect';
import { type ReactNode, useEffect, useState } from 'react';
import { AccessibilityInfo, type ColorValue, StyleSheet, useColorScheme, View, type StyleProp, type ViewStyle } from 'react-native';

import { color } from './theme';

/** Liquid Glass de iOS 26; antes, o con "Reducir transparencia", una superficie solida. */
const glassOk = isLiquidGlassAvailable() && isGlassEffectAPIAvailable();

export function useReducedTransparency() {
  const [on, setOn] = useState(false);
  useEffect(() => {
    AccessibilityInfo.isReduceTransparencyEnabled().then(setOn).catch(() => {});
    const sub = AccessibilityInfo.addEventListener('reduceTransparencyChanged', setOn);
    return () => sub.remove();
  }, []);
  return on;
}

/**
 * Una superficie de cristal. El cristal se recorta solo con su borderRadius:
 * nunca overflow hidden ni opacidad animada en el ni en sus padres.
 */
export function Glass({
  children,
  style,
  interactive,
  tint,
  clear,
}: {
  children?: ReactNode;
  style?: StyleProp<ViewStyle>;
  interactive?: boolean;
  tint?: ColorValue;
  clear?: boolean;
}) {
  const reduced = useReducedTransparency();
  if (!glassOk || reduced) {
    return <View style={[{ backgroundColor: color.card, borderCurve: 'continuous' }, style]}>{children}</View>;
  }
  return (
    <GlassView glassEffectStyle={clear ? 'clear' : 'regular'} isInteractive={interactive} tintColor={tint} style={[{ borderCurve: 'continuous' }, style]}>
      {children}
    </GlassView>
  );
}

/**
 * Fondo con luz de color: le da al cristal algo que refractar. Suave en claro,
 * mas profundo en oscuro; queda fijo detras del contenido.
 */
export function Ambient() {
  const dark = useColorScheme() === 'dark';
  const image = dark
    ? `radial-gradient(circle at 8% 0%, rgba(94, 92, 230, 0.55) 0%, rgba(94, 92, 230, 0) 45%),
       radial-gradient(circle at 92% 8%, rgba(10, 132, 255, 0.45) 0%, rgba(10, 132, 255, 0) 42%),
       radial-gradient(circle at 70% 100%, rgba(48, 176, 199, 0.32) 0%, rgba(48, 176, 199, 0) 50%),
       linear-gradient(to bottom, #0b0c14 0%, #050507 100%)`
    : `radial-gradient(circle at 8% 0%, rgba(94, 92, 230, 0.30) 0%, rgba(94, 92, 230, 0) 45%),
       radial-gradient(circle at 92% 8%, rgba(10, 132, 255, 0.26) 0%, rgba(10, 132, 255, 0) 42%),
       radial-gradient(circle at 70% 100%, rgba(48, 176, 199, 0.22) 0%, rgba(48, 176, 199, 0) 50%),
       linear-gradient(to bottom, #f4f5fb 0%, #eceef4 100%)`;
  return <View pointerEvents="none" style={[StyleSheet.absoluteFill, { experimental_backgroundImage: image }]} />;
}
