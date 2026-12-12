#!/usr/bin/env bash
# Local only. Use Build Tools 37 and a JDK with ML-DSA support.
set -euo pipefail
input="${1:?sign-apk.sh UNSIGNED_APK SIGNED_APK}"
output="${2:?missing signed APK destination}"
tools="${ANDROID_HOME:?}/build-tools/37.0.0"
keys="$HOME/.mentra/credentials/easy2see-sotto"
test ! -e "$output"
"$tools/zipalign" -c -P 16 4 "$input"
signer=(--ks "$keys/local.p12" --ks-pass stdin --ks-key-alias)
for alias in original classical pqc; do
  head -n 1 "$keys/local.pass"
done | "$tools/apksigner" sign --v4-signing-enabled false \
  "${signer[@]}" original \
  --next-signer --hybrid-signer-role classical --signer-lineage "$keys/classical.lineage" "${signer[@]}" classical \
  --next-signer --hybrid-signer-role pqc --signer-lineage "$keys/pqc.lineage" "${signer[@]}" pqc \
  --out "$output" "$input"
for api in 35 37; do
  "$tools/apksigner" verify --verbose --print-certs --min-sdk-version "$api" --max-sdk-version "$api" \
    "$output" > "$output.api-$api.txt"
done
grep -Fq 'certificate SHA-256 digest: f343ce2c49b4fa54ccba29d736e24c41f558349efa6be965b5168bcf71ca51d9' "$output.api-35.txt"
grep -Fq 'Verified using v3.2 scheme (APK Signature Scheme v3.2): true' "$output.api-37.txt"
grep -Fq 'certificate SHA-256 digest: e909ad06cce9bb6fc1ee4420c62913bae474744e83b04b9579032eb5ecfe2fc7' "$output.api-37.txt"
grep -Fq 'certificate SHA-256 digest: 7cb26bd0b7748a7984f91b7c3f4c318a5ea8315a3ecacb333868c8dc5bf1a398' "$output.api-37.txt"
