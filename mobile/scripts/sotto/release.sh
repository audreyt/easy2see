#!/usr/bin/env bash
# Run in a fresh source export. Signing is a separate operation on verified outputs.
set -euo pipefail
cache="${1:?release.sh CACHE BUILD OUTPUT}"
build="${2:?missing build directory}"
out="${3:?missing output directory}"
stage="$build/stage"
cd "$(dirname "$0")/../.."
export CI=1 EASY2SEE=1 EASY2SEE_SOTTO_ONLY=1 EXPO_NO_DOTENV=1 EXPO_NO_TELEMETRY=1
export MENTRAOS_PINNED_BUILD_NUMBER=307000001 SENTRY_DISABLE_AUTO_UPLOAD=true
export TZ=UTC SOURCE_DATE_EPOCH=1704067200
unset NODE_ENV MENTRA_MOBILE_FINGERPRINT
mkdir -p "$out" "$build"
mkdir "$stage"
(cd .. && bun install --frozen-lockfile)
bun install --frozen-lockfile
export NODE_ENV=production
bun --no-env-file ./scripts/prepare-easy2see-miniapps.ts
bun expo prebuild --platform android --no-install

echo "b3a875ddc1f044746e1b1a55f645584505f4a10438c1afea9f15e92a7c42ec13  android/gradle/wrapper/gradle-wrapper.jar" | shasum -a 256 -c -
printf '\ndistributionSha256Sum=2ab2958f2a1e51120c326cad6f385153bb11ee93b3c216c5fccebfdfbb7ec6cb\n' >> android/gradle/wrapper/gradle-wrapper.properties
bash scripts/sotto/fetch-native.sh "$cache" "$stage"
cp scripts/sotto/ai-pack/build.gradle "$stage/packs/aimodels/build.gradle"
bash scripts/sotto/build-native.sh "$cache" "$stage" "$build/native"

cd android
gradle=(./gradlew --no-daemon --no-build-cache --console plain --max-workers=8
  -I ../scripts/sotto/local.gradle -PsottoStage="$stage" -PsottoVersionCode="$MENTRAOS_PINNED_BUILD_NUMBER"
  -PsottoVersionName=3.7.0 -PreactNativeArchitectures=arm64-v8a)
"${gradle[@]}" -Peasy2seeOfflineAppId=app.easy2see :app:assembleRelease
cp app/build/outputs/apk/release/app-release-unsigned.apk "$out/Easy2See-unsigned.apk"
"${gradle[@]}" -Peasy2seeOfflineAppId=org.audreyt.easy2see :app:clean :app:bundleRelease
cp app/build/outputs/bundle/release/app-release.aab "$out/easy2see-3.7.0-play.aab"
(cd "$out" && shasum -a 256 Easy2See-unsigned.apk easy2see-3.7.0-play.aab > SHA256SUMS.txt)
