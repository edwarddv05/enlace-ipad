// Pantalla de arranque: la aurora del inicio a pantalla completa, sin logo.
// expo-splash-screen solo sabe poner un logo centrado de tamano fijo; esto
// cambia sus imagenes por la aurora entera y la ancla a los cuatro bordes.
const fs = require('fs');
const path = require('path');
const { withFinalizedMod } = require('expo/config-plugins');

const withAuroraLaunch = (config, { light, dark }) =>
  withFinalizedMod(config, [
    'ios',
    (c) => {
      const root = c.modRequest.projectRoot;
      const ios = c.modRequest.platformProjectRoot;
      const app = path.join(ios, c.modRequest.projectName);

      const set = path.join(app, 'Images.xcassets', 'SplashScreenLogo.imageset');
      fs.rmSync(set, { recursive: true, force: true });
      fs.mkdirSync(set, { recursive: true });
      fs.copyFileSync(path.join(root, light), path.join(set, 'aurora.png'));
      fs.copyFileSync(path.join(root, dark), path.join(set, 'aurora-dark.png'));
      fs.writeFileSync(
        path.join(set, 'Contents.json'),
        JSON.stringify(
          {
            images: [
              { idiom: 'universal', filename: 'aurora.png' },
              {
                idiom: 'universal',
                filename: 'aurora-dark.png',
                appearances: [{ appearance: 'luminosity', value: 'dark' }],
              },
            ],
            info: { version: 1, author: 'expo' },
          },
          null,
          2,
        ),
      );

      const file = path.join(app, 'SplashScreen.storyboard');
      let sb = fs.readFileSync(file, 'utf8');
      const center = /<constraint firstItem="EXPO-SplashScreen" firstAttribute="center[XY]"[^>]*\/>\s*/g;
      if (sb.match(center)?.length !== 2) throw new Error('withAuroraLaunch: el storyboard cambio de forma');
      const edges = ['leading', 'trailing', 'top', 'bottom']
        .map(
          (a) =>
            `<constraint firstItem="EXPO-SplashScreen" firstAttribute="${a}" secondItem="EXPO-ContainerView" secondAttribute="${a}" id="aurora-${a}"/>`,
        )
        .join('\n                            ');
      let first = true;
      sb = sb.replace(center, () => (first ? ((first = false), edges + '\n                            ') : ''));
      fs.writeFileSync(file, sb);
      return c;
    },
  ]);

module.exports = withAuroraLaunch;
