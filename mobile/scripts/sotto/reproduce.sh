#!/usr/bin/env bash
# Each pass extracts a separate source tree and builds all native and application code.
set -euo pipefail
work="${1:?reproduce.sh WORK OUTPUT}"
out="${2:?missing output directory}"
mkdir -p "$work" "$out"
work="$(cd "$work" && pwd -P)"
out="$(cd "$out" && pwd -P)"
cd "$(dirname "$0")/../../.."
revision="$(git rev-parse HEAD)"
echo "Source: $revision"
git archive "$revision" package.json bun.lock bunfig.toml .github/scripts mobile miniapps \
  sdk/miniapp-cli cloud-v2 examples/miniapp scripts LICENSE > "$work/source.tar"
for pass in first second; do
  dir="$work/$pass"
  mkdir "$dir"
  tar -xf "$work/source.tar" -C "$dir"
  bash "$dir/mobile/scripts/sotto/release.sh" "$work/cache" "$dir/build" "$dir/out"
  (cd "$dir/out" && shasum -a 256 -c SHA256SUMS.txt)
done
for artifact in Easy2See-unsigned.apk easy2see-3.7.0-play.aab SHA256SUMS.txt; do
  cmp "$work/first/out/$artifact" "$work/second/out/$artifact"
done
cp "$work/first/out/"* "$out/"
echo "Reproduced: $revision"
(cd "$out" && shasum -a 256 -c SHA256SUMS.txt)
