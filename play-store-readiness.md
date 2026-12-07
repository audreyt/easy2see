# Easy2See on Google Play: readiness

What is ready, what Play will ask, and what is still open before Easy2See
(`org.audreyt.easy2see`) can be published. Checked on 2026-12-07 against the release
bundle built from `182900fe11`. For what the Android app does and does not do, see
[`android-parity.md`](android-parity.md).

The app record exists in Play Console and an internal testing release is live; see
"Play Console state". Publishing to production is a separate decision.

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
| Version         | 3.6.0, code 306004209                                                                                                            | `bundletool dump manifest`                                                     |
| SDK levels      | min 28, target 36, compile 37                                                                                                    | `bundletool dump manifest`                                                     |
| Signature       | verified, signer SHA-256 `9be8b510…63094c` = the upload keystore                                                                 | `jarsigner -verify`, `keytool -printcert -jarfile`                             |
| Bundle validity | valid                                                                                                                            | `bundletool validate`                                                          |
| Bundle file     | 140.1 MB, SHA-256 `94171bf5237c5cfaaafaf0aa46b3cceb1a00e2fe270dbe58d936b0051a982e9f`                                             | file size, `shasum -a 256`                                                     |
| Download size   | 123.8 to 124.2 MB                                                                                                                | `bundletool build-apks` + `get-size total`                                     |
| 16 KB pages     | all 58 native libraries in the bundle have 16 KB ELF segment alignment, and the bundle config sets `PAGE_ALIGNMENT_16K` for them | `llvm-objdump -p` on every `base/lib/arm64-v8a/*.so`, `bundletool dump config` |
| ABIs            | `arm64-v8a` only                                                                                                                 | native library folders in the bundle                                           |

Play's limit for the base module is 200 MB of compressed download, so the size is fine
without Play Asset Delivery. A universal APK made from the bundle for
sideloading is 232 MB, mostly because its native libraries are stored uncompressed.

## Signing

- Upload key: `~/.mentra/credentials/easy2see-upload-keystore.jks`, alias `upload`. The
  password is in the macOS Keychain (service `zshrc:EASY2SEE_ANDROID_KEYSTORE_PASSWORD`)
  and nowhere else. **Back this file up**: without it no update can be uploaded until
  Google resets the upload key.
- Play App Signing is required for new apps. Two ways to enrol on the first upload; the
  owner chose the first on 2026-12-07:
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

| Permission                                                                                 | Comes from                                                                                                           | Play consequence                                                                          |
| ------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| Install-referrer service, `c2dm.permission.RECEIVE`                                        | `expo-application` (`installreferrer` 2.2) and `expo-notifications` (`firebase-messaging` 25.0.1)                    | None. Since `2781d0786c` the bundle requests no Ad Services or advertising-ID permission. |
| `FOREGROUND_SERVICE_CONNECTED_DEVICE`, `_MICROPHONE`, `_MEDIA_PLAYBACK`                    | `mobile/plugins/android.ts`; for Easy2See, `com.mentra.bluetoothsdk.services.ForegroundService` declares these three | One declaration per type, each with a description and a video.                            |
| `READ_PHONE_STATE`, `READ_CALENDAR`, `WRITE_CALENDAR`                                      | the app's generated manifest; pairing checks phone state, and calendar events are sent to the glasses                | No form, but reviewed against the listing.                                                |
| `RECORD_AUDIO`, `CAMERA`, fine and coarse location, Bluetooth, nearby Wi-Fi, notifications | core features                                                                                                        | Data safety answers and in-app permission prompts.                                        |
| Notification listener service                                                              | Crust notification bridge                                                                                            | Covered by the privacy policy; user grants it in system settings.                         |

Not requested: background location, SMS, call log, all-files access, install packages,
accessibility service.

Fine location is asked for at pairing because Android's Bluetooth scan requires it; no
Easy2See feature reads the position. `AD_ID` is removed in `mobile/plugins/android.ts`, so
the bundle cannot read the advertising ID.

Removed for Easy2See in `5acdac8998`: `QUERY_ALL_PACKAGES` (a launcher-intent `<queries>`
entry keeps app names for notifications), `FOREGROUND_SERVICE_DATA_SYNC`,
`SYSTEM_ALERT_WINDOW` and `NFC`. In `9fc965c26c` the location service type and
`FOREGROUND_SERVICE_LOCATION` went too. The bundle requests 56 permissions. The Mentra App's
manifest is unchanged.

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

Decided on 2026-12-07: declare Audio (voice or sound recordings) as collected, optional,
for app functionality and encrypted in transit. It is not declared as shared, because the
user starts the transfer with their own key, and not as ephemeral, because how long Google
keeps it is not ours to state. There is no deletion-request mechanism: the developer holds
no data. The privacy policy at <https://easy2see.app/privacy/> covers Android since
`d206d1643b` and says this about Gemini. These are legal declarations made in the owner's
name.

### Other forms

Decided on 2026-12-07:

- Content rating questionnaire (IARC): utility app, "No" to every content question.
- Target audience: 13 and over; not designed for children.
- Ads: none. App access: everything is usable without sign-in; reviewers can choose
  "Set up without glasses".
- Government apps: no. Financial features: none. Health features: none.
- Privacy policy: <https://easy2see.app/privacy/>. Support: <https://easy2see.app/support/>.

## Store listing

Drafts, limited to what `android-parity.md` says the Android app does.

- Title (30 max): `Easy2See`
- Short description (80 max): `Live captions, translation and a teleprompter for display glasses.`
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
| Feature graphic   | 1024 x 500                                                                   | candidate made from the icon's mark on its background colour; kept outside the repo               |
| Phone screenshots | at least 2; each side 320 to 3840 px, long side at most twice the short side | six emulator captures padded from 1080 x 2424 to 1212 x 2424 as candidates; kept outside the repo |

## Blockers and decisions

1. **Resolved in `2781d0786c`: Firebase Analytics on Android.** Easy2See now leaves it out
   of Android autolinking (`mobile/react-native.config.js`), as
   `mobile/plugins/ios-easy2see-pods.ts` does for iOS. The bundle has no Ad Services
   permission and no `play-services-measurement`, and the build starts on an emulator
   without a crash.
2. **Resolved in `5acdac8998`: `QUERY_ALL_PACKAGES`.** Replaced by a launcher-intent
   `<queries>` entry, so notification app names still resolve for apps with a launcher
   icon. Not checked: labels of apps that have no launcher icon.
3. **Decided: foreground service types.** Three remain: connected device, microphone and
   media playback. The location type was dropped in `9fc965c26c`: no bundled miniapp uses
   location, and the engine now refuses location streams in Easy2See on Android. Each
   remaining type needs a declaration with a description and a video; demonstration clips
   are recorded and kept outside the repo.
4. **Kept: phone state and calendar permissions.** Pairing refuses to scan without phone
   state (`mobile/src/utils/pairing/preparePairingScan.ts`), and calendar events are sent
   to the glasses. The overlay permission was removed in `5acdac8998`.
5. **Decision: ABIs.** The bundle is `arm64-v8a` only, which covers current phones and
   excludes 32-bit ARM phones and x86 Chromebooks.
6. **Decided: app signing key.** Google generates it; see "Signing".
7. **Listing graphics are candidates.** The icon export, a feature graphic made from the
   icon, and six emulator screenshots in phone mode. Captures with glasses connected
   would show the product better.
8. **Optional: size.** Android still ships the Teams-calling SDK that iOS now leaves out
   (`libACSCallingShared.so`, 15.7 MB). Easy2See does not use it; excluding it would
   shrink the download.

## Play Console state

As of 2026-12-07:

- The app record exists: Easy2See, `org.audreyt.easy2see`, English (United States), app,
  free, on a personal developer account. Play Console asks for the package name when the
  app is created.
- Internal testing is active since 2026-12-07, with one tester. The live release is 306004209
  (3.6.0), the third one, published 2026-12-08. No release needed a review. The opt-in link is on
  the track's Testers tab. Until the app is reviewed, testers see the temporary name
  "org.audreyt.easy2see (unreviewed)".
- Play signs releases with a key it generated; no choice or terms dialog appeared. The app
  signing certificate's SHA-256 is
  `FF:E2:F9:0E:C2:DA:90:E8:98:F2:10:C0:E8:9D:A8:73:2C:F7:FF:B3:F3:8B:55:D9:1C:62:BD:57:11:FC:2F:58`.
  The upload certificate is the keystore under "Signing".
- At this first release Play flagged the version code as "significantly higher than your
  previous version code" and asked for an acknowledgement that version codes cannot be
  reduced later. Play's maximum is 2,100,000,000; the scheme under "Version codes"
  reaches it at major version 21.
- Play asked for no privacy policy and no permission or foreground service declaration
  before the internal release.
- The store listing is saved as a draft and not sent for review: descriptions, icon,
  feature graphic, six phone screenshots, six 7-inch and six 10-inch tablet screenshots,
  the Productivity category and the privacy
  policy link. The contact details (email and website) are saved and published.
- The App content forms are saved with the answers under "Data safety" and "Other forms",
  and not sent for review. Content rating is complete: ESRB Everyone, PEGI 3, USK all
  ages, IARC 3+. The questionnaire required accepting the IARC Terms of Use.
- "Set up your app" shows 10 of 11 complete; "Set up your store listing" is the one left. It
  waits for the owner's answer to the listing's AI asset declaration. Until setup is
  complete, Play keeps "Send app for review" disabled; eight changes are listed as not sent.
- Demonstration clips for the three foreground service types are in the owner's Google
  Drive. Two open by link; the microphone clip still needs link sharing turned on. The
  three declarations are approved but not entered.
- App content lists three declarations under "Need attention", none started: Advertising
  ID, Location permissions and Foreground service permissions. Play detects
  `ACCESS_FINE_LOCATION`. The foreground service form wants one task chosen per type before
  it shows its text and video fields.

## Only you can do, in Play Console

1. Done on 2026-12-07: the app record, Play App Signing with a Google-generated key, and
   the first internal testing release.
2. Fill in the app-content forms: privacy policy, app access, ads, content rating, target
   audience, data safety, government apps, financial features and health.
3. Complete the three declarations Play lists under "Need attention": Advertising ID
   (whether the app uses it), Location permissions (which feature needs fine location, and
   why coarse location is not enough), and the foreground service declarations for the
   three types, each with a task chosen from Play's list, a description and a demonstration
   video.
4. Review the listing text and graphics before the listing goes public.
5. Decide countries, then send the app for review. Play showed no closed-testing
   requirement for this account, but it shows production's conditions only once the setup
   tasks are complete.
