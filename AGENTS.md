This is an Expo/React Native app that ships to iPad only: `app.json` configures iOS alone and prebuild runs with `-p ios`. Prioritize iPad layouts and performance.

## Expo has changed — do not trust your training data

Expo ships breaking changes every SDK release. APIs you remember are likely renamed, moved, or removed. Before writing any code that touches an Expo, EAS, or React Native API:

1. Read the major version of the `expo` package in `package.json`.
2. Fetch the matching versioned docs: `https://docs.expo.dev/versions/v<major>.0.0/`
3. For anything else, fetch https://docs.expo.dev/llms.txt — an index of all Expo docs with corrections to common LLM misconceptions. Follow its links to the specific page you need; never answer from memory.

## Commands

Use `bunx` instead of `npx` if the project uses bun (`bun.lock` present).

```bash
npx expo install <package>  # use instead of npm/yarn/pnpm/bun add: it resolves SDK-compatible versions
npx expo start              # start the dev server
npx expo lint               # lint
npx tsc --noEmit            # typecheck
npx expo-doctor             # diagnose dependency and config issues
npx expo install --fix      # fix incompatible package versions
```

Run lint and typecheck before declaring any task done.

## Check your work

Lint and typecheck catch code errors, not what the screen looks like. After a change to the UI or to windows mode, look at the app in the iPad simulator before reporting it done:

- Push the branch and run `gh workflow run e2e.yml --ref <branch>`. A macOS runner builds for the simulator, starts the fake host `e2e/host.py` (it also emulates EnlacePC's windows channel), runs the Maestro flows in `e2e/*.yaml`, and uploads the screenshots, `host.log` and the app's `[Enlace]` log lines as the `e2e` artifact (`gh run download <run-id> -n e2e`).
- Open the screenshots and check them for overlap, clipping, low contrast and uneven spacing, in light and dark appearance. A failed flow prints `FALLO <flow>` in the log. `0-inicio.png` is taken without Maestro, in case its driver doesn't start; if it doesn't, check that the simulator's iOS matches Xcode's.
- When a change adds a screen or state worth seeing, add a `takeScreenshot` step to the flow that reaches it, so later runs show it too.
- If `git push` hangs on Git Credential Manager, push with `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push`.
- In a simulator connected to a real PC rather than the fake host, don't tap the PC tiles: that starts a stream and cuts off the real iPad.

## Navigation & Routing

- Use **Expo Router** for all navigation. Routes live in `src/app/` — every file there is a screen, `_layout.tsx` files define navigators. Keep non-route code (components, hooks, utils) outside `src/app/`.
- Import `Link`, `router`, and `useLocalSearchParams` from `expo-router`.
- Headers: on iOS 26 the system draws the Liquid Glass and the scroll edge itself. That is why `src/app/_layout.tsx` makes headers transparent with `headerBlurEffect: 'none'`; new screens inherit those options, so don't add a header background or blur of their own. Don't set `headerLargeTitle`: on iOS 26, going back to a large-title screen after it has scrolled can freeze the app.
- Docs: https://docs.expo.dev/router/introduction.md

## Building

The app is not built with EAS (there is no `eas.json`). GitHub Actions builds it: `.github/workflows/ipa.yml` runs `npx expo prebuild -p ios` and `xcodebuild` to produce the IPA, and `.github/workflows/e2e.yml` builds for the simulator and runs the Maestro flows in `e2e/`.

## Rules

- If `ios/` and `android/` directories do not exist, they are generated (Continuous Native Generation). Never create or edit them by hand — configure native behavior in `app.json` and config plugins.
- Expo Go only includes its bundled native modules. After adding a library with native code, the app needs a native build: `npx expo run:ios` on a Mac, or a run of the `ipa.yml` workflow.
- Prefer recommended Expo modules over third-party libraries, and check your available skills before adding dependencies. Docs: https://docs.expo.dev/versions/latest/index.md
