# Easy2See on Google Play: readiness

What is ready, what Play will ask, and what is still open before Easy2See
(`org.audreyt.easy2see`) can be published. Checked on 2026-12-07 against the release
bundle built from `2781d0786c`. For what the Android app does and does not do, see
[`android-parity.md`](android-parity.md).

Nothing has been uploaded to Play. Publishing is a separate decision.

## The bundle

Built with:

```bash
cd mobile
export EASY2SEE=1 ORG_GRADLE_PROJECT_reactNativeArchitectures=arm64-v8a
# plus the upload keystore password, see "Signing"
bun run prepare:easy2see && bun build:google:play
# -> android/app/build/outputs/bundle/release/app-release.aab
```

| Check           | Result                                                                                                                           | How it was checked                                                             |
| --------------- | -------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| Package         | `org.audreyt.easy2see`                                                                                                           | `bundletool dump manifest`                                                     |
| Version         | 3.6.0, code 306003796                                                                                                            | `bundletool dump manifest`                                                     |
| SDK levels      | min 28, target 36, compile 37                                                                                                    | `bundletool dump manifest`                                                     |
| Signature       | verified, signer SHA-256 `9be8b510…63094c` = the upload keystore                                                                 | `jarsigner -verify`, `keytool -printcert -jarfile`                             |
| Bundle validity | valid                                                                                                                            | `bundletool validate`                                                          |
| Bundle file     | 140.1 MB, SHA-256 `f4071312568ddb3291fbc4d6296507f0863521c37114768db7fc373655dbef78`                                             | file size, `shasum -a 256`                                                     |
| Download size   | 123.8 to 124.2 MB                                                                                                                | `bundletool build-apks` + `get-size total`                                     |
| 16 KB pages     | all 58 native libraries in the bundle have 16 KB ELF segment alignment, and the bundle config sets `PAGE_ALIGNMENT_16K` for them | `llvm-objdump -p` on every `base/lib/arm64-v8a/*.so`, `bundletool dump config` |
| ABIs            | `arm64-v8a` only                                                                                                                 | native library folders in the bundle                                           |

Play's limit for the base module is 200 MB of compressed download, so the size is fine
without Play Asset Delivery. The sideloaded APK is 290 MB only because its libraries and
dex files are stored uncompressed.

## Signing

- Upload key: `~/.mentra/credentials/easy2see-upload-keystore.jks`, alias `upload`. The
  password is in the macOS Keychain (service `zshrc:EASY2SEE_ANDROID_KEYSTORE_PASSWORD`)
  and nowhere else. **Back this file up**: without it no update can be uploaded until
  Google resets the upload key.
- Play App Signing is required for new apps. Two ways to enrol on the first upload:
  1. Let Google generate the app signing key (the default). Phones that sideloaded the
     APK, which is signed with the upload key, must uninstall it before installing from
     Play, and lose pairing and the stored Gemini key.
  2. Upload this keystore as the app signing key too. A sideloaded install then updates
     in place from Play.

## Version codes

`mobile/scripts/build-number.mjs` gives iOS and Android one number:
`MAJOR x 100,000,000 + MINOR x 1,000,000 + PATCH x 10,000 + sequence`. A local build takes
its sequence from the time of the HEAD commit, so a build from a newer commit always has a
higher code, which is what Play requires of each upload. Pin a number with
`MENTRAOS_PINNED_BUILD_NUMBER` before `bun expo prebuild` when two builds must share one.

## What Play Console will ask

### Permissions

Sources are from the manifest merger report of the release build.

| Permission                                                                                         | Comes from                                                                                          | Play consequence                                                                          |
| -------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| Install-referrer service, `c2dm.permission.RECEIVE`                                                | `expo-application` (`installreferrer` 2.2) and `expo-notifications` (`firebase-messaging` 25.0.1)   | None. Since `2781d0786c` the bundle requests no Ad Services or advertising-ID permission. |
| `QUERY_ALL_PACKAGES`                                                                               | `mobile/plugins/android.ts`, used by `NotificationListener.kt`                                      | Restricted permission: needs a declaration that Play approves. **Decision 2.**            |
| `FOREGROUND_SERVICE_CONNECTED_DEVICE`, `_MICROPHONE`, `_LOCATION`, `_MEDIA_PLAYBACK`, `_DATA_SYNC` | `mobile/plugins/android.ts`; `com.mentra.bluetoothsdk.services.ForegroundService` declares all five | One declaration per type, each with a description and a video. **Decision 3.**            |
| `SYSTEM_ALERT_WINDOW`, `READ_PHONE_STATE`, `READ_CALENDAR`, `WRITE_CALENDAR`                       | the app's generated manifest                                                                        | No form, but reviewed against the listing. **Decision 4.**                                |
| `NFC`                                                                                              | `com.yubico.yubikit:android` 2.5.0                                                                  | None; unused by an app with no sign-in.                                                   |
| `RECORD_AUDIO`, `CAMERA`, fine and coarse location, Bluetooth, nearby Wi-Fi, notifications         | core features                                                                                       | Data safety answers and in-app permission prompts.                                        |
| Notification listener service                                                                      | Crust notification bridge                                                                           | Covered by the privacy policy; user grants it in system settings.                         |

Not requested: background location, SMS, call log, all-files access, install packages,
accessibility service.

### Data safety

Facts that the answers must agree with:

- No account, no Mentra cloud session, telemetry off (`createEasy2SeeManifest` in
  `mobile/src/services/deployment/officialManifest.ts`).
- `expo-updates` is disabled in the release manifest; the app does not fetch updates.
- Firebase Analytics is not in the app: Easy2See leaves it out of Android autolinking
  (`mobile/react-native.config.js`). Firebase Messaging comes with `expo-notifications`,
  but no Firebase project is configured, so it does not start (the app logs
  "FirebaseApp initialization unsuccessful").
- Captions run on the phone (Sherpa). Translation sends microphone audio straight from the
  phone to Google's Gemini API, only after the user enters their own API key.

Suggested answers: no data collected by the developer; audio is
sent to Google only at the user's request and with the user's own key, which Play treats as
a user-initiated transfer. The privacy policy at <https://easy2see.app/privacy/> must say
this about Gemini in plain words. These are legal declarations made in your name.

### Other forms

- Content rating questionnaire (IARC): no violence, no user-generated content shared with
  others, no purchases. Expected result: Everyone.
- Target audience: adults and teens; not designed for children.
- Ads: none. App access: everything is usable without sign-in; reviewers can choose
  "Set up without glasses".
- Privacy policy: <https://easy2see.app/privacy/>. Support: <https://easy2see.app/support/>.

## Store listing

Drafts, limited to what `android-parity.md` says the Android app does.

- Title (30 max): `Easy2See`
- Short description (80 max): `Private captions, translation and conversation cues for display glasses.`
- Full description (4000 max): the draft below. It promises only what Android does: there
  is no on-device Traditional Chinese model, translation needs the user's own Gemini key,
  and Apple Intelligence cues are iOS only.

```text
Easy2See brings speech into view on your phone and on display glasses such as Even G2. It is Audrey Tang's local-first fork of MentraOS, the open-source smart-glasses platform from Mentra and its contributors.

No account is required. Easy2See does not use Mentra's cloud and has telemetry turned off.

• Captions: live captions recognized on your phone. Speech models for English, French, German, Spanish, Simplified Chinese, Korean and Russian download on first use.
• Translation: live translation through Google's Gemini API with an API key you enter yourself. While it is on, microphone audio goes from your phone to Google. No audio leaves your phone for translation until you add a key.
• Teleprompter: read your script on your glasses.
• Recorder: record audio on your phone.
• Easy2Say: a live transcript of your conversation.

Captions, Translation and Easy2Say also work on the phone without glasses. Teleprompter needs glasses with a display, such as Even G2.

Not on Android yet: on-device translation, Traditional Chinese speech recognition, and AI conversation cues.

Captions and translations may contain errors.
```

Graphics Play requires:

| Asset             | Requirement                                                                  | State                                                                                             |
| ----------------- | ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| App icon          | 512 x 512 PNG                                                                | exported from `mobile/assets/easy2see/icon.png`; kept outside the repo                            |
| Feature graphic   | 1024 x 500                                                                   | missing                                                                                           |
| Phone screenshots | at least 2; each side 320 to 3840 px, long side at most twice the short side | six emulator captures padded from 1080 x 2424 to 1212 x 2424 as candidates; kept outside the repo |

## Blockers and decisions

1. **Resolved in `2781d0786c`: Firebase Analytics on Android.** Easy2See now leaves it out
   of Android autolinking (`mobile/react-native.config.js`), as
   `mobile/plugins/ios-easy2see-pods.ts` does for iOS. The bundle has no Ad Services
   permission and no `play-services-measurement`, and the build starts on an emulator
   without a crash.
2. **Decision: `QUERY_ALL_PACKAGES`.** Either declare it and hope Play accepts
   notification mirroring as a core use, or replace it with a launcher-intent `<queries>`
   entry so app names still resolve. Recommended: replace.
3. **Decision: foreground service types.** Five declarations and five videos, or trim the
   Easy2See service to the types it needs (connected device and microphone at least).
4. **Decision: overlay, phone state and calendar permissions.** Keep each only if an
   Easy2See feature needs it; each kept one must be explained in the listing.
5. **Decision: ABIs.** The bundle is `arm64-v8a` only, which covers current phones and
   excludes 32-bit ARM phones and x86 Chromebooks.
6. **Decision: app signing key.** See "Signing".
7. **Missing listing asset.** The feature graphic. The screenshot candidates are from an
   emulator in phone mode; captures with glasses connected would show the product better.
8. **Optional: size.** Android still ships the Teams-calling SDK that iOS now leaves out
   (`libACSCallingShared.so`, 15.7 MB). Easy2See does not use it; excluding it would
   shrink the download.

## Only you can do, in Play Console

1. Create the app record: name Easy2See, default language, app (not game), free.
2. Accept the declarations and enrol in Play App Signing with the key choice above.
3. Fill in Data safety, content rating, target audience, ads and app access.
4. Complete the declarations for whichever restricted permissions and foreground service
   types remain, including the demonstration videos.
5. Upload the listing text and graphics.
6. Upload the bundle to an internal or closed testing track first. A personal developer
   account created after 13 November 2023 must run a closed test with at least 12 testers
   for 14 days before Play grants production access.
7. Decide countries and submit for review.
