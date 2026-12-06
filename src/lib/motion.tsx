import * as Haptics from 'expo-haptics';
import { useEffect } from 'react';
import { type ViewStyle } from 'react-native';
import Animated, {
  cancelAnimation,
  FadeIn,
  useAnimatedStyle,
  useReducedMotion,
  useSharedValue,
  withDelay,
  withRepeat,
  withSpring,
  withTiming,
} from 'react-native-reanimated';

import { ease } from './theme';

/** Respuesta tactil: una por accion, siempre junto a algo visible. */
export const haptic = {
  tap: () => Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light).catch(() => {}),
  select: () => Haptics.selectionAsync().catch(() => {}),
  success: () => Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success).catch(() => {}),
  error: () => Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error).catch(() => {}),
  warn: () => Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium).catch(() => {}),
};

/**
 * Entrada para superficies de cristal: solo sube y crece (el cristal no admite
 * opacidad animada). Escalonada por posicion.
 */
export const rise = (i = 0) => () => {
  'worklet';
  const d = Math.min(i, 8) * 50;
  const spring = { duration: 520, dampingRatio: 0.82 };
  return {
    initialValues: { transform: [{ translateY: 28 }, { scale: 0.96 }] },
    animations: { transform: [{ translateY: withDelay(d, withSpring(0, spring)) }, { scale: withDelay(d, withSpring(1, spring)) }] },
  };
};
export const appear = FadeIn.duration(220).easing(ease.out);

/** Un punto que late mientras algo esta en curso (quieto con Reducir movimiento). */
export function Pulse({ color, size = 8, active = true }: { color: ViewStyle['backgroundColor']; size?: number; active?: boolean }) {
  const reduced = useReducedMotion();
  const t = useSharedValue(1);
  useEffect(() => {
    if (!active || reduced) {
      cancelAnimation(t);
      t.set(1);
      return;
    }
    t.set(withRepeat(withTiming(0.35, { duration: 900, easing: ease.inOut }), -1, true));
    return () => cancelAnimation(t);
  }, [active, reduced, t]);
  const style = useAnimatedStyle(() => ({ opacity: t.get() }));
  return <Animated.View style={[{ width: size, height: size, borderRadius: size / 2, backgroundColor: color }, style]} />;
}
