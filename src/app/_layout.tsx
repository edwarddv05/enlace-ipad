import { DarkTheme, DefaultTheme, Stack, ThemeProvider } from 'expo-router';
import { useEffect } from 'react';
import { useColorScheme } from 'react-native';
import { useReducedMotion } from 'react-native-reanimated';

import { load } from '../lib/store';
import { color } from '../lib/theme';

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
  useEffect(() => {
    load();
  }, []);
  return (
    <ThemeProvider value={dark ? DarkTheme : DefaultTheme}>
      <Stack screenOptions={{ ...glassHeader, animation: reduced ? 'fade' : 'default' }}>
        <Stack.Screen name="index" options={{ headerLargeTitleEnabled: true }} />
        <Stack.Screen name="windows" />
        <Stack.Screen name="pc" options={glassSheet} />
        <Stack.Screen name="settings" options={glassSheet} />
      </Stack>
    </ThemeProvider>
  );
}
