import { DarkTheme, DefaultTheme, Stack, ThemeProvider } from 'expo-router';
import { useEffect } from 'react';
import { useColorScheme } from 'react-native';

import { load } from '../lib/store';

export default function Layout() {
  const dark = useColorScheme() === 'dark';
  useEffect(() => {
    load();
  }, []);
  return (
    <ThemeProvider value={dark ? DarkTheme : DefaultTheme}>
      <Stack screenOptions={{ headerShadowVisible: false }}>
        <Stack.Screen name="index" options={{ title: 'Enlace', headerLargeTitleEnabled: true, headerTransparent: true }} />
        <Stack.Screen name="pc" options={{ presentation: 'formSheet' }} />
        <Stack.Screen name="settings" options={{ presentation: 'formSheet', title: 'Ajustes' }} />
      </Stack>
    </ThemeProvider>
  );
}
