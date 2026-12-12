#!/usr/bin/env bash
# Build the Easy2See 3.7.0 offline release for both channels from pinned
# inputs: direct (app.easy2see, universal APK, hybrid RSA+ML-DSA signed when
# keys are present) and Google Play (org.audreyt.easy2see AAB, AI pack split).
#
# Usage: release.sh <work-dir> <stage-dir> <build-root> <out-dir>
# Env: EASY2SEE_SIGN_DIRECT=1|0 (default: sign when the local keystore exists)
#      EASY2SEE_VERSION_CODE (default 307000001), EASY2SEE_VERSION_NAME (3.7.0)
set -euo pipefail

WORK_DIR="${1:?usage: release.sh <work-dir> <stage-dir> <build-root> <out-dir>}"
STAGE_DIR="${2:?usage: release.sh <work-dir> <stage-dir> <build-root> <out-dir>}"
BUILD_ROOT="${3:?usage: release.sh <work-dir> <stage-dir> <build-root> <out-dir>}"
OUT_DIR="${4:?usage: release.sh <work-dir> <stage-dir> <build-root> <out-dir>}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
VERSION_NAME="${EASY2SEE_VERSION_NAME:-3.7.0}"
VERSION_CODE="${EASY2SEE_VERSION_CODE:-307000001}"
mkdir -p "$OUT_DIR" "$STAGE_DIR/packs/aimodels"

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
if [ -z "${JAVA_HOME:-}" ] && [ -d /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home ]; then
  export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
fi
export PATH="$JAVA_HOME/bin:$PATH"
export EASY2SEE=1 EASY2SEE_SOTTO_ONLY=1 EASY2SEE_STAGE="$STAGE_DIR"
export EXPO_NO_DOTENV=1 NODE_ENV=production SENTRY_DISABLE_AUTO_UPLOAD=true

echo "== fetch pinned inputs =="
bash "$SCRIPT_DIR/fetch-native.sh" "$WORK_DIR" "$STAGE_DIR"
if [ ! -f "$STAGE_DIR/packs/aimodels/build.gradle" ]; then
  cp "$SCRIPT_DIR/ai-pack/build.gradle" "$STAGE_DIR/packs/aimodels/build.gradle"
fi

echo "== build native libraries =="
bash "$SCRIPT_DIR/build-native.sh" "$WORK_DIR" "$STAGE_DIR" "$BUILD_ROOT"

echo "== prepare offline miniapp catalog =="
(cd "$REPO_ROOT/mobile" && EASY2SEE_SOTTO_ONLY=1 bun ./scripts/prepare-easy2see-miniapps.ts)

if [ ! -x "$REPO_ROOT/mobile/android/gradlew" ]; then
  echo "== generate Android project (expo prebuild) =="
  (cd "$REPO_ROOT/mobile" && bun expo prebuild --platform android)
fi

APK_SIGNER="$(ls -d "$ANDROID_HOME"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -n 1)"
ZIPALIGN="$(ls -d "$ANDROID_HOME"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -n 1)"

build_channel() { # <app-id> <label>
  local app_id="$1" label="$2"
  echo "== bundleRelease for $label ($app_id) =="
  (cd "$REPO_ROOT/mobile/android" && \
    if [ "$label" = play ] && command -v security >/dev/null 2>&1; then
      upload_pw="$(security find-generic-password -a "$USER" -s 'zshrc:EASY2SEE_ANDROID_KEYSTORE_PASSWORD' -w 2>/dev/null || true)"
      if [ -n "$upload_pw" ]; then
        export ORG_GRADLE_PROJECT_MENTRAOS_UPLOAD_STORE_PASSWORD="$upload_pw"
        export ORG_GRADLE_PROJECT_MENTRAOS_UPLOAD_KEY_PASSWORD="$upload_pw"
      fi
    fi && \
    ./gradlew --console plain --max-workers=8 \
    -I ../scripts/sotto/local.gradle \
    -Peasy2seeOfflineAppId="$app_id" \
    -PsottoStage="$STAGE_DIR" \
    -PsottoVersionCode="$VERSION_CODE" -PsottoVersionName="$VERSION_NAME" \
    -PreactNativeArchitectures=arm64-v8a \
    :app:clean :app:bundleRelease)
  cp "$REPO_ROOT/mobile/android/app/build/outputs/bundle/release/app-release.aab" \
    "$OUT_DIR/easy2see-$VERSION_NAME-$label.aab"
}

build_channel app.easy2see direct
build_channel org.audreyt.easy2see play

echo "== universal APK from the direct bundle =="
BUNDLETOOL_JAR="${BUNDLETOOL_JAR:-$(find "$HOME/.gradle/caches" -name 'bundletool-*.jar' 2>/dev/null | sort -V | tail -n 1)}"
if [ -z "$BUNDLETOOL_JAR" ]; then echo "bundletool jar not found under ~/.gradle/caches" >&2; exit 1; fi
java -jar "$BUNDLETOOL_JAR" build-apks \
  --bundle="$OUT_DIR/easy2see-$VERSION_NAME-direct.aab" \
  --output="$BUILD_ROOT/direct.apks" --mode=universal
(cd "$BUILD_ROOT" && unzip -o -q direct.apks universal.apk)
"$ZIPALIGN" -f -p 4 "$BUILD_ROOT/universal.apk" "$BUILD_ROOT/universal-aligned.apk"

SIGN_DIRECT="${EASY2SEE_SIGN_DIRECT:-auto}"
KS_DIR="$HOME/.mentra/credentials/easy2see-sotto"
if [ "$SIGN_DIRECT" != "0" ] && [ -f "$KS_DIR/local.p12" ] && [ -n "$APK_SIGNER" ]; then
  echo "== hybrid-sign direct APK (RSA + ML-DSA) =="
  export KS_PASS="$(cat "$KS_DIR/local.pass")"
  "$APK_SIGNER" sign --ks "$KS_DIR/local.p12" --ks-pass env:KS_PASS --ks-key-alias classical \
    --next-signer --ks "$KS_DIR/local.p12" --ks-pass env:KS_PASS --ks-key-alias pqc \
    --out "$OUT_DIR/Easy2See.apk" "$BUILD_ROOT/universal-aligned.apk"
  "$APK_SIGNER" verify --verbose --print-certs "$OUT_DIR/Easy2See.apk" > "$OUT_DIR/Easy2See-signers.txt" 2>&1
  unset KS_PASS
else
  cp "$BUILD_ROOT/universal-aligned.apk" "$OUT_DIR/Easy2See-unsigned.apk"
  echo "WARNING: direct APK left unsigned (EASY2SEE_SIGN_DIRECT=$SIGN_DIRECT)" >&2
fi

echo "== checksums and summary =="
(cd "$OUT_DIR" && shasum -a 256 easy2see-*.aab Easy2See*.apk > SHA256SUMS.txt)
{
  echo "Easy2See $VERSION_NAME ($VERSION_CODE) offline release"
  echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ) (informational; not embedded in artifacts)"
  echo "java: $(java -version 2>&1 | head -n 1)"
  echo "cmake: $(cmake --version | head -n 1)"
  echo "ndk: $(basename "${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/27.1.12297006}")"
  echo "direct app id: app.easy2see; play app id: org.audreyt.easy2see; pack: aimodels (install-time)"
  echo "artifacts:"; cat "$OUT_DIR/SHA256SUMS.txt"
} > "$OUT_DIR/SUMMARY.txt"

echo "RELEASE_OK out=$OUT_DIR"
cat "$OUT_DIR/SHA256SUMS.txt"
