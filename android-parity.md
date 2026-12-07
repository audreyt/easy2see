# Easy2See on Android

What the Android build of Easy2See does for each feature that began as iOS-only
native code. Each row cites the line that decides the behavior. Written on
2026-12-07 against the first Android build.

## Build

`EASY2SEE=1` selects the Android package `org.audreyt.easy2see`
(`mobile/scripts/android-package-name.cjs:16`), so Easy2See installs beside the Mentra App, and its own signing
keystore (`mobile/plugins/android.ts:178`). The build needs no Mapbox Downloads token: the
navigation code is replaced by a boundary that answers "navigation unavailable
in Easy2See" (`mobile/modules/crust/android/build.gradle:63`, `mobile/modules/crust/android/src/main/java/com/mentra/crust/CrustModule.kt:799`).

```bash
cd mobile
bun run prepare:easy2see
EASY2SEE=1 ORG_GRADLE_PROJECT_reactNativeArchitectures=arm64-v8a bun android:release
```

Release signing reads `MENTRAOS_UPLOAD_STORE_PASSWORD` and
`MENTRAOS_UPLOAD_KEY_PASSWORD` as Gradle properties and
`~/.mentra/credentials/easy2see-upload-keystore.jks`. Without them the build
falls back to the debug keystore.

## Feature ledger

| Feature                                                             | iOS                                                    | Android                                                                                                                                                                                                                                                                                                   | Decided at                                                                                                                                                                                                                                                                                                                                                                                         |
| ------------------------------------------------------------------- | ------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Two-tone captions on Even G2 (`rich_text` scenes)                   | `G2TwoToneCaptionRenderer.swift`                       | Ported. The frame is drawn in Kotlin and sent as four 200x100 4-bit tiles. Other glasses get the caption as plain text.                                                                                                                                                                                   | `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/DeviceManager.kt:1944`, `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/sgcs/G2.kt:2571`, `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/sgcs/SGCManager.kt:225`                                                                                              |
| Caption fonts                                                       | PingFang TC, bundled Monlam bitmap                     | System Noto Sans CJK with the zh-Hant-TW locale (weight 600 bright, 500 dim); the same bundled Monlam bitmap for Tibetan. No CJK font is bundled.                                                                                                                                                         | `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/utils/G2CaptionFonts.kt`                                                                                                                                                                                                                                                                                               |
| Speech for Captions                                                 | Apple Speech                                           | Sherpa. An "apple" request is served by Sherpa on Android. Models exist for English, French, German, Spanish, Simplified Chinese, Korean and Russian. There is no Traditional Chinese model, so zh-TW and zh-HK are not offered. The first use downloads the model.                                       | `mobile/modules/engine/src/services/LocalTranscriptionCoordinator.ts:197`, `mobile/modules/engine/src/services/STTModelManager.ts:164`                                                                                                                                                                                                                                                             |
| Translation through Gemini (`auto`, `tibetan_in`)                   | `GeminiLiveTranslateClient.swift`, key in the Keychain | Ported under `translation/`. The key is encrypted with an Android Keystore key. Without a key the session reports `gemini-no-key`.                                                                                                                                                                        | `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/BluetoothSdkModule.kt:970`, `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/BluetoothSdkModule.kt:982`, `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/translation/AndroidTranslationSession.kt:66`, `mobile/src/components/miniapp/LocalMiniappView.tsx:121` |
| Deployment gate on translation                                      | Same gate                                              | Same gate. The Easy2See deployment sets `cloudSpeech: false`, which refuses every engine other than `local` with `cloud-speech-disabled` until the person stores their own Gemini key on the phone. That key is their own provider, not the deployment's cloud speech, so it lets the Gemini engines run. | `mobile/modules/engine/src/services/LocalTranslationCoordinator.ts:17`, `mobile/modules/engine/src/services/LocalTranslationCoordinator.ts:102`, `mobile/src/services/deployment/officialManifest.ts:156`                                                                                                                                                                                          |
| On-device translation (`local`: Apple Speech and Apple Translation) | `LocalTranslationPipeline.swift`                       | Not ported. The probe answers unavailable and nothing is activated.                                                                                                                                                                                                                                       | `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/BluetoothSdkModule.kt:970`                                                                                                                                                                                                                                                                                             |
| Apple Speech transcription route                                    | `LocalTranslationPipeline.swift`                       | Not ported. The probe answers `android-out-of-scope`; listeners resolve to Sherpa.                                                                                                                                                                                                                        | `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/BluetoothSdkModule.kt:1007`                                                                                                                                                                                                                                                                                            |
| On-device language model                                            | Apple Foundation Models                                | Not ported. Calls answer `unsupported-os`. Easy2Say keeps transcribing and says AI cues are off.                                                                                                                                                                                                          | `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/BluetoothSdkModule.kt:1230`, `miniapps/conversate/src/ui/components/Header.tsx:43`                                                                                                                                                                                                                                     |
| Duo stage and speech bias for Teleprompter                          | `DuoStage.swift`                                       | Not ported. The stage module is requested on iOS only; Teleprompter runs without it.                                                                                                                                                                                                                      | `mobile/src/components/miniapp/LocalMiniappView.tsx:122`                                                                                                                                                                                                                                                                                                                                           |
| MemoMind One glasses                                                | `MemoMindOne.swift`, `GmWire.swift`                    | Not ported. The model is not offered when pairing.                                                                                                                                                                                                                                                        | `mobile/src/app/pairing/select-glasses-model.tsx:98`, `mobile/modules/bluetooth-sdk/android/src/main/java/com/mentra/bluetoothsdk/DeviceManager.kt:1433`                                                                                                                                                                                                                                           |
| JavaScriptCore stress harness (Super Mode)                          | Native                                                 | Not ported. The buttons are shown on iOS only.                                                                                                                                                                                                                                                            | `mobile/src/app/miniapps/settings/stress-test.tsx:161`                                                                                                                                                                                                                                                                                                                                             |

A deployment that names no miniapp host, such as Easy2See, installs its
miniapps from the app itself and asks no server for a list
(`mobile/src/services/miniapps/defaultMiniapps.ts:184`).

## What a port of the remaining rows needs

- On-device translation: an on-device recognizer (Sherpa, or the platform
  `SpeechRecognizer`) feeding an on-device translator. Large.
- On-device language model: AICore (Gemini Nano) or a MediaPipe LLM task, on
  phones that have one. Medium to large.
- Duo stage: a second display through `DisplayManager` and `Presentation`,
  the deck loader and the stage command event. Large.
- MemoMind One: the GM wire protocol over `BluetoothGatt` as an `SGCManager`
  subclass. Large.
- Traditional Chinese captions: a zh-TW Sherpa model, or a conversion step
  from Simplified output.

## Not verified

- Nothing here has run against real glasses on Android. The caption frames
  were rendered and inspected on an emulator and on a Pixel; the Bluetooth
  path to an Even G2 has not been exercised from Android.
- Gemini translation has not run against the live service from Android. Its
  protocol tests pass; the live test is skipped without `GEMINI_API_KEY`.
- Sherpa decodes with the model selected on the Speech page. Whether picking
  a language in Captions switches that model has not been checked on a phone.
