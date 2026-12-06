import { PlatformColor } from 'react-native';
import { cubicBezier, Easing } from 'react-native-reanimated';

/** Colores del sistema: se adaptan solos a claro, oscuro y alto contraste. */
export const color = {
  page: PlatformColor('systemGroupedBackground'),
  card: PlatformColor('secondarySystemGroupedBackground'),
  well: PlatformColor('tertiarySystemGroupedBackground'),
  fill: PlatformColor('tertiarySystemFill'),
  fillStrong: PlatformColor('secondarySystemFill'),
  pressed: PlatformColor('systemGray5'),
  label: PlatformColor('label'),
  second: PlatformColor('secondaryLabel'),
  third: PlatformColor('tertiaryLabel'),
  line: PlatformColor('separator'),
  tint: PlatformColor('systemBlue'),
  red: PlatformColor('systemRed'),
  green: PlatformColor('systemGreen'),
  orange: PlatformColor('systemOrange'),
};

/** Cada forma de usar el PC tiene su color, el mismo en toda la app. */
export const accent = {
  desktop: { fg: PlatformColor('systemBlue'), bg: 'rgba(10, 132, 255, 0.14)' },
  windows: { fg: PlatformColor('systemIndigo'), bg: 'rgba(94, 92, 230, 0.16)' },
  monitor: { fg: PlatformColor('systemTeal'), bg: 'rgba(48, 176, 199, 0.16)' },
  game: { fg: PlatformColor('systemOrange'), bg: 'rgba(255, 149, 0, 0.16)' },
  neutral: { fg: PlatformColor('secondaryLabel'), bg: 'rgba(120, 120, 128, 0.14)' },
} as const;
export type Accent = keyof typeof accent;

export const radius = { card: 26, tile: 20, control: 14, pill: 999 };

/** Titulos con la variante redondeada de SF, como en las apps de Apple. */
export const rounded = 'ui-rounded';

/** Curvas (las de reanimated para entradas, las CSS para transiciones). */
export const ease = {
  out: Easing.bezier(0.23, 1, 0.32, 1),
  inOut: Easing.bezier(0.77, 0, 0.175, 1),
  cssOut: cubicBezier(0.23, 1, 0.32, 1),
  cssInOut: cubicBezier(0.77, 0, 0.175, 1),
};
