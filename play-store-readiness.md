# Easy2See on Google Play: readiness

What is ready, what Play will ask, and what is still open before Easy2See
(`org.audreyt.easy2see`) can be published. Checked on 2026-12-07 against the release
bundle built from `f42c178b27`. For what the Android app does and does not do, see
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

| Check | Result | How it was checked |
|---|---|---|
| Package | `org.audreyt.easy2see` | `bundletool dump manifest` |
| Version | 3.6.0, code 306003747 | `bundletool dump manifest` |
| SDK levels | min 28, target 36, compile 37 | `bundletool dump manifest`, `aapt2 dump badging` |
| Signature | verified, signer SHA-256 `9be8b510…63094c` = the upload keystore | `jarsigner -verify`, `keytool -printcert -jarfile` |
| Bundle validity | valid | `bundletool validate` |
| Bundle file | 140.6 MB | file size |
| Download size | 124.3 to 124.7 MB | `bundletool build-apks` + `get-size total` |
| 16 KB pages | all 58 native libraries have 16 KB ELF segment alignment; the APK passes `zipalign -c -P 16 4` | `llvm-objdump -p` on every `lib/arm64-v8a/*.so` |
| ABIs | `arm64-v8a` only | `aapt2 dump badging` |

Play's limit for the base module is 200 MB of compressed download, so the size is fine
without Play Asset Delivery. The sideloaded APK is 291 MB only because its libraries and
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

| Permission | Comes from | Play consequence |
|---|---|---|
| `ACCESS_ADSERVICES_AD_ID`, `ACCESS_ADSERVICES_ATTRIBUTION`, install-referrer service | Firebase Analytics (`play-services-measurement` 23.0.0) | Advertising ID declaration. **Blocker 1.** |
| `QUERY_ALL_PACKAGES` | `mobile/plugins/android.ts`, used by `NotificationListener.kt` | Restricted permission: needs a declaration that Play approves. **Decision 2.** |
| `FOREGROUND_SERVICE_CONNECTED_DEVICE`, `_MICROPHONE`, `_LOCATION`, `_MEDIA_PLAYBACK`, `_DATA_SYNC` | `mobile/plugins/android.ts`; `com.mentra.bluetoothsdk.services.ForegroundService` declares all five | One declaration per type, each with a description and a video. **Decision 3.** |
| `SYSTEM_ALERT_WINDOW`, `READ_PHONE_STATE`, `READ_CALENDAR`, `WRITE_CALENDAR` | the app's generated manifest | No form, but reviewed against the listing. **Decision 4.** |
| `NFC` | `com.yubico.yubikit:android` 2.5.0 | None; unused by an app with no sign-in. |
| `RECORD_AUDIO`, `CAMERA`, fine and coarse location, Bluetooth, nearby Wi-Fi, notifications | core features | Data safety answers and in-app permission prompts. |
| Notification listener service | Crust notification bridge | Covered by the privacy policy; user grants it in system settings. |

Not requested: background location, SMS, call log, all-files access, install packages,
accessibility service.

### Data safety

Facts that the answers must agree with:

- No account, no Mentra cloud session, telemetry off (`createEasy2SeeManifest` in
  `mobile/src/services/deployment/officialManifest.ts`).
- `expo-updates` is disabled in the release manifest; the app does not fetch updates.
- Firebase Analytics collection is switched off in the manifest
  (`firebase_analytics_collection_enabled=false`), but the SDK is still in the app.
- Captions run on the phone (Sherpa). Translation sends microphone audio straight from the
  phone to Google's Gemini API, only after the user enters their own API key.

Suggested answers once Blocker 1 is fixed: no data collected by the developer; audio is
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
- Full description (4000 max): to be adapted from the App Store text. It must not promise
  what Android lacks: there is no on-device Traditional Chinese model, translation needs
  the user's own Gemini key, and Apple Intelligence cues are iOS only.

Graphics Play requires:

| Asset | Requirement | State |
|---|---|---|
| App icon | 512 x 512 PNG | to export from `mobile/assets/easy2see/icon.png` (1024 x 1024) |
| Feature graphic | 1024 x 500 | missing |
| Phone screenshots | at least 2; each side 320 to 3840 px, long side at most twice the short side | Pixel captures exist in `~/Downloads/Easy2See-Android/screenshots/`; the outer display (1080 x 2342) is too tall and needs cropping |

## Blockers and decisions

1. **Blocker: Firebase Analytics is still linked on Android.** iOS already leaves it out
   for Easy2See (`mobile/plugins/ios-easy2see-pods.ts`); Android does not, so the release
   manifest carries the Ad Services permissions and the install-referrer service. This
   contradicts "no telemetry" and forces an advertising-ID declaration. The only JavaScript
   use is a lazy `require` in `mobile/src/utils/analytics.ts`.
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
7. **Missing listing assets.** Feature graphic, cropped screenshots, full description.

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
