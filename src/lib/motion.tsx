import * as Haptics from 'expo-haptics';
import { type ReactNode, useEffect, useState } from 'react';
import { Pressable, type PressableProps, type StyleProp, type ViewStyle } from 'react-native';
import Animated, {
  cancelAnimation,
  FadeIn,
  FadeInDown,
  FadeOut,
  LinearTransition,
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

/** Entradas: cortas, con ease-out y apenas desplazadas. */
export const enter = (i = 0) => FadeInDown.duration(340).delay(Math.min(i, 8) * 45).easing(ease.out);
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
export const vanish = FadeOut.duration(160).easing(ease.out);
export const reflow = LinearTransition.duration(260).easing(ease.out);

type ScaleProps = Omit<PressableProps, 'style' | 'children'> & {
  style?: StyleProp<ViewStyle>;
  children: ReactNode | ((s: { pressed: boolean }) => ReactNode);
  /** Cuanto encoge al pulsar (0.97 por defecto, 0.92 en botones pequeños). */
  scale?: number;
};

/**
 * Cualquier cosa pulsable: encoge al apoyar el dedo (no al soltar) y vuelve
 * con la misma curva. Se nota fisico sin retrasar la accion.
 */
export function PressableScale({ style, children, scale = 0.97, onPressIn, onPressOut, disabled, ...rest }: ScaleProps) {
  const [pressed, setPressed] = useState(false);
  return (
    <Pressable
      {...rest}
      disabled={disabled}
      pressRetentionOffset={{ top: 20, bottom: 20, left: 20, right: 20 }}
      onPressIn={(e) => {
        setPressed(true);
        onPressIn?.(e);
      }}
      onPressOut={(e) => {
        setPressed(false);
        onPressOut?.(e);
      }}>
      <Animated.View
        style={[
          style,
          {
            transform: [{ scale: pressed ? scale : 1 }],
            opacity: disabled ? 0.45 : 1,
            transitionProperty: ['transform', 'opacity'],
            transitionDuration: pressed ? 110 : 220,
            transitionTimingFunction: ease.cssOut,
          },
        ]}>
        {typeof children === 'function' ? children({ pressed }) : children}
      </Animated.View>
    </Pressable>
  );
}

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
