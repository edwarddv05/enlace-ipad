// Modo ventanas: cada ventana del PC abre su propia ventana de iPadOS.
// Activa varias escenas, agrega la configuracion "PC Window" (su delegado esta
// en el modulo nativo) y hace que AppDelegate elija la configuracion segun la
// actividad que pide la escena.
const { withInfoPlist, withAppDelegate } = require('expo/config-plugins');

const ACTIVITY = 'com.edwarddv05.enlace.window';
const CONFIG = 'PC Window';
const MARK = '// enlace: escenas de ventanas del PC';

const method = `
  ${MARK}
  @objc(application:configurationForConnectingSceneSession:options:)
  func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let kinds = options.userActivities.map { $0.activityType } + [connectingSceneSession.stateRestorationActivity?.activityType ?? ""]
    let isWindow = kinds.contains("${ACTIVITY}") || connectingSceneSession.configuration.name == "${CONFIG}"
    // La app tiene una sola ventana principal (React Native arranca una vez):
    // otra que pida iPadOS va a "${CONFIG}" sin ventana del PC y se cierra sola.
    let mainOpen = application.connectedScenes.contains {
      $0.session !== connectingSceneSession && $0.session.configuration.name == "Default Configuration"
    }
    let name = isWindow || mainOpen ? "${CONFIG}" : "Default Configuration"
    return UISceneConfiguration(name: name, sessionRole: connectingSceneSession.role)
  }
`;

const withPcWindows = (config) => {
  config = withInfoPlist(config, (c) => {
    const p = c.modResults;
    const manifest = p.UIApplicationSceneManifest ?? {};
    manifest.UIApplicationSupportsMultipleScenes = true;
    const configs = manifest.UISceneConfigurations ?? {};
    const app = configs.UIWindowSceneSessionRoleApplication ?? [];
    if (!app.some((s) => s.UISceneConfigurationName === CONFIG)) {
      app.push({
        UISceneConfigurationName: CONFIG,
        UISceneDelegateClassName: 'EnlacePcWindowSceneDelegate',
      });
    }
    configs.UIWindowSceneSessionRoleApplication = app;
    manifest.UISceneConfigurations = configs;
    p.UIApplicationSceneManifest = manifest;
    const types = p.NSUserActivityTypes ?? [];
    if (!types.includes(ACTIVITY)) types.push(ACTIVITY);
    p.NSUserActivityTypes = types;
    return c;
  });
  return withAppDelegate(config, (c) => {
    const src = c.modResults.contents;
    if (c.modResults.language !== 'swift') throw new Error('withPcWindows: AppDelegate no es Swift');
    if (src.includes(MARK)) return c;
    const anchor = /(\n\s*var reactNativeFactory: RCTReactNativeFactory\?\n)/;
    if (!anchor.test(src)) throw new Error('withPcWindows: no encontre reactNativeFactory en AppDelegate');
    c.modResults.contents = src.replace(anchor, `$1${method}`);
    return c;
  });
};

module.exports = withPcWindows;
