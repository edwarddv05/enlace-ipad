import { DarkTheme, DefaultTheme, Stack, ThemeProvider } from 'expo-router';
import { useEffect } from 'react';
import { useColorScheme } from 'react-native';
import { useReducedMotion } from 'react-native-reanimated';

import { load } from '../lib/store';

export default function Layout() {
  const dark = useColorScheme() === 'dark';
  const reduced = useReducedMotion();
  useEffect(() => {
    load();
  }, []);
  return (
    <ThemeProvider value={dark ? DarkTheme : DefaultTheme}>
      <Stack screenOptions={{ headerShadowVisible: false, animation: reduced ? 'fade' : 'default' }}>
        <Stack.Screen name="index" options={{ title: 'Enlace', headerLargeTitleEnabled: true, headerTransparent: true, headerBlurEffect: 'systemMaterial' }} />
        <Stack.Screen name="windows" options={{ headerTransparent: true, headerBlurEffect: 'systemMaterial', headerBackButtonDisplayMode: 'minimal' }} />
        <Stack.Screen name="pc" options={{ presentation: 'formSheet', sheetGrabberVisible: true }} />
        <Stack.Screen name="settings" options={{ presentation: 'formSheet', title: 'Ajustes', sheetGrabberVisible: true }} />
      </Stack>
    </ThemeProvider>
  );
}
