import { SymbolView } from 'expo-symbols';
import { View } from 'react-native';

/**
 * La marca de Enlace: el monitor con el puntero del icono de la app, en su
 * mismo degradado azul. Se dibuja con SF Symbols, nitido a cualquier tamaño.
 */
export function Logo({ size = 44 }: { size?: number }) {
  const r = size * 0.27;
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      style={{
        width: size,
        height: size,
        borderRadius: r,
        borderCurve: 'continuous',
        alignItems: 'center',
        justifyContent: 'center',
        experimental_backgroundImage: 'linear-gradient(to bottom, #2a7bf2 0%, #1a3f9e 100%)',
        boxShadow: `0 ${size * 0.08}px ${size * 0.22}px rgba(26, 63, 158, 0.35), inset 0 1px 0 rgba(255, 255, 255, 0.25)`,
      }}>
      <SymbolView name="display" size={size * 0.62} weight="semibold" tintColor="white" />
      <View style={{ position: 'absolute', top: size * 0.3, left: size * 0.44 }}>
        <SymbolView name="cursorarrow" size={size * 0.26} weight="bold" tintColor="white" />
      </View>
    </View>
  );
}
