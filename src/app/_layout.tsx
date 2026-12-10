import { DarkTheme, DefaultTheme, Stack, ThemeProvider } from 'expo-router';
import * as SplashScreen from 'expo-splash-screen';
import { useEffect } from 'react';
import { Appearance, useColorScheme } from 'react-native';
import { useReducedMotion } from 'react-native-reanimated';

import { load, useStore } from '../lib/store';
import { color } from '../lib/theme';

// La pantalla de arranque sigue hasta saber si la app va en claro u oscuro:
// asi no se ve un instante con la apariencia del sistema.
SplashScreen.preventAutoHideAsync().catch(() => {});
// Se funde con el inicio, que lleva la misma aurora: sin cambio brusco.
SplashScreen.setOptions({ fade: true, duration: 350 });

/** Barras transparentes: en iOS 26 el sistema pone el Liquid Glass y el borde al desplazar. */
const glassHeader = {
  headerTransparent: true,
  headerShadowVisible: false,
  headerLargeTitleShadowVisible: false,
  headerLargeStyle: { backgroundColor: 'transparent' },
  headerBlurEffect: 'none',
  headerTitleStyle: { color: color.label },
  headerBackButtonDisplayMode: 'minimal',
} as const;

/** Hojas de cristal: el fondo transparente deja ver el material del sistema. */
const glassSheet = {
  presentation: 'formSheet',
  sheetGrabberVisible: true,
  sheetAllowedDetents: [1] as number[],
  contentStyle: { backgroundColor: 'transparent' },
} as const;

export default function Layout() {
  const dark = useColorScheme() === 'dark';
  const reduced = useReducedMotion();
  const { ready, settings } = useStore();
  const appearance = settings.appearance;
  useEffect(() => {
    load();
  }, []);
  // Claro u oscuro a eleccion: toda la app, colores del sistema incluidos.
  useEffect(() => {
    Appearance.setColorScheme(appearance === 'auto' ? 'unspecified' : appearance);
    // Un fotograma para que se dibuje con la apariencia ya puesta.
    if (ready) requestAnimationFrame(() => SplashScreen.hide());
  }, [appearance, ready]);
  if (!ready) return null;
  return (
    <ThemeProvider value={dark ? DarkTheme : DefaultTheme}>
      <Stack screenOptions={{ ...glassHeader, animation: reduced ? 'fade' : 'default' }}>
        {/* El inicio es una vista dividida de SwiftUI con sus propias barras. */}
        <Stack.Screen name="index" options={{ title: 'Enlace', headerShown: false }} />
        <Stack.Screen name="windows" />
        <Stack.Screen name="pc" options={glassSheet} />
        <Stack.Screen name="settings" options={glassSheet} />
      </Stack>
    </ThemeProvider>
  );
}
