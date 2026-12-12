#!/usr/bin/env bash
# Fetch every offline input for the Easy2See Sotto release at a pinned
# revision and verify it by SHA-256 (files) or commit id (sources).
#
# Usage: fetch-native.sh <work-dir> <stage-dir>
#   <work-dir>  cache for source checkouts and downloads (reused when valid)
#   <stage-dir> Gradle staging tree consumed by local.gradle via -PsottoStage
set -euo pipefail

WORK_DIR="${1:?usage: fetch-native.sh <work-dir> <stage-dir>}"
STAGE_DIR="${2:?usage: fetch-native.sh <work-dir> <stage-dir>}"
DOWNLOAD_DIR="$WORK_DIR/downloads"
mkdir -p "$DOWNLOAD_DIR" "$STAGE_DIR/jniLibs/arm64-v8a" \
  "$STAGE_DIR/assets/stt_models/en-zipformer-320" \
  "$STAGE_DIR/assets/stt_models/en-kroko" \
  "$STAGE_DIR/offline/assets/stt_models/zh" \
  "$STAGE_DIR/packs/aimodels/src/main/assets/models" \
  "$STAGE_DIR/offline/assets/licenses"

# --- Pins -----------------------------------------------------------------
LLAMA_REPO="https://github.com/ggml-org/llama.cpp.git"
LLAMA_SHA="5ecbe1ac17ec0484c5b44af0bd580cdc9c428ed4"
TRANSCRIBE_REPO="https://github.com/handy-computer/transcribe.cpp.git"
TRANSCRIBE_SHA="fcdf11ce393741db1bf7a84c9d3b6d74c6684866"

SOTTO_FILE="Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf"
SOTTO_URL="https://huggingface.co/Aiden1020/Sotto-EN-ZH-TW-0.6B/resolve/d781691879b9c6bcc8c2fba56ca60160913c95eb/$SOTTO_FILE"
SOTTO_SHA256="4c4fc4dc1eb08ddf1e2c27b329c48882071dfd53150bba04846fdc4e17bc671a"
SOTTO_NOTICE_SHA256="e7310b092f34511558dc8634567af26ac941e24a7f00d8ea869614e034d3f0c2"

NANO_FILE="cohere-transcribe-2.0-nano-Q8_0.gguf"
NANO_URL="https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/e964315c3683c5c767418452ccce0819f455ac11/$NANO_FILE"
NANO_SHA256="2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89"

# LMT-60 GGUF (mradermacher conversion of NiuTrans/LMT-60-0.6B
# @dd189845cdc73346cef33c7a94f4b8bd8efdd4eb, Apache-2.0).
LMT_REV="86942b9f925bfccd4196d4982578b46413a1f73f"
LMT_FILE="LMT-60-0.6B.Q4_K_M.gguf"
LMT_URL="https://huggingface.co/mradermacher/LMT-60-0.6B-GGUF/resolve/$LMT_REV/$LMT_FILE"
LMT_SHA256="743c6cdc13294b5c470ec0e89e79d64f96ef0cab94ce1285c78da4dc0f56be5c"

ZIPFORMER_REV="672fbf1b30579d6585301139bb363f42a0ad4a24"
ZIPFORMER_BASE="https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-2023-06-26/resolve/$ZIPFORMER_REV"
ZIPFORMER_ENCODER_SHA256="563fde436d16cf7607cf408cd6b30909819d03162652ef389c2450ced3f45ac1"
ZIPFORMER_DECODER_SHA256="98da299f471e38bb4e1a8df579b8cc9122d6039576a77e357b3c60f17dd83b02"
ZIPFORMER_JOINER_SHA256="d944208d660d67c8d72cd2acaeac971fa5ceb8c80e76c1968148846fedd6e297"
ZIPFORMER_TOKENS_SHA256="49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb"

KROKO_ARCHIVE="sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06.tar.bz2"
KROKO_ARCHIVE_SHA256="c8676e5ff9ac2a85296e53ee0fd4d5fb1db6770e7a7647166eeafe349ade6834"
KROKO_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$KROKO_ARCHIVE"
KROKO_ENCODER_SHA256="d4881c57449d581e0770fd53fa66c2fdc6cd167d92ece7c715e603defc96d9d4"
KROKO_DECODER_SHA256="455ba38466fce8d5a57e7db68a323b684079ca4d9e1dd93a740d9b2429aae3b1"
KROKO_JOINER_SHA256="d406f616736350e2a7df3e39398b78eb2fc1a2ca6973a19d3853fa3227e25b52"
KROKO_TOKENS_SHA256="396dbeb5f4858875690716084f54e90d339679d0ba3e6b5b584f3d7589254d2d"

# Mandarin streaming Zipformer (int8), converted from
# yuekai/icefall-asr-multi-zh-hans-zipformer-large (k2-fsa/icefall).
# Upstream names encoder.int8.onnx/joiner.int8.onnx are normalized to
# encoder.onnx/joiner.onnx in the staged stt_models/zh directory.
ZH_REV="a65c41b60ff6b0a4da38b0e64eabf038861c2318"
ZH_BASE="https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30/resolve/$ZH_REV"
ZH_ENCODER_SHA256="5ac51e27981bb4dab01bb9be4958453ba50c3b61c063ddda0eab23fd3671aa4f"
ZH_DECODER_SHA256="06522ad63cec0fdf6809f4e1db9bb4f7d710c34582e3b35db62ac60eccafac7e"
ZH_JOINER_SHA256="b34584dc6f561089e1d747fedebb3765f2caa72c927ef54d7ca55e5ae40a814b"
ZH_TOKENS_SHA256="6193c7ea1c96d0d9a1e9652789b40d13a8a913b434a5451e93158f5a09fd6652"

APACHE_SHA256="cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"

# --- Helpers --------------------------------------------------------------
sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

verify_sha256() {
  local file="$1" expected="$2"
  local actual
  actual="$(sha256_of "$file")"
  if [ "$actual" != "$expected" ]; then
    echo "SHA-256 mismatch for $file" >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
    exit 1
  fi
}

fetch_file() { # <url> <dest> <expected-sha256>
  local url="$1" dest="$2" expected="$3"
  if [ -f "$dest" ] && [ "$(sha256_of "$dest")" = "$expected" ]; then
    echo "cached: $dest"
    return 0
  fi
  local tmp="$dest.part"
  echo "download: $url"
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 -o "$tmp" "$url"
  verify_sha256 "$tmp" "$expected"
  mv "$tmp" "$dest"
}

fetch_git() { # <repo-url> <commit> <dest>
  local repo="$1" sha="$2" dest="$3"
  if [ ! -d "$dest/.git" ]; then
    git init -q "$dest"
    git -C "$dest" fetch -q --depth 1 "$repo" "$sha"
    git -C "$dest" checkout -q --detach "$sha"
  fi
  local actual
  actual="$(git -C "$dest" rev-parse HEAD)"
  if [ "$actual" != "$sha" ]; then
    echo "commit mismatch for $dest: expected $sha, got $actual" >&2
    exit 1
  fi
  git -C "$dest" diff --exit-code --quiet HEAD --
  echo "verified: $repo @ $sha"
}

# --- Native sources ---------------------------------------------------------
fetch_git "$LLAMA_REPO" "$LLAMA_SHA" "$WORK_DIR/llama"
fetch_git "$TRANSCRIBE_REPO" "$TRANSCRIBE_SHA" "$WORK_DIR/transcribe.cpp"

# --- Models -------------------------------------------------------------------
fetch_file "$SOTTO_URL" "$DOWNLOAD_DIR/$SOTTO_FILE" "$SOTTO_SHA256"
fetch_file "$NANO_URL" "$DOWNLOAD_DIR/$NANO_FILE" "$NANO_SHA256"
fetch_file "$LMT_URL" "$DOWNLOAD_DIR/$LMT_FILE" "$LMT_SHA256"
cp "$DOWNLOAD_DIR/$SOTTO_FILE" "$STAGE_DIR/packs/aimodels/src/main/assets/models/$SOTTO_FILE"
cp "$DOWNLOAD_DIR/$NANO_FILE" "$STAGE_DIR/packs/aimodels/src/main/assets/models/$NANO_FILE"
cp "$DOWNLOAD_DIR/$LMT_FILE" "$STAGE_DIR/packs/aimodels/src/main/assets/models/$LMT_FILE"

# --- Streaming Zipformer (320 ms chunks) --------------------------------------
ZIPFORMER_DIR="$STAGE_DIR/assets/stt_models/en-zipformer-320"
fetch_file "$ZIPFORMER_BASE/encoder-epoch-99-avg-1-chunk-16-left-128.int8.onnx" \
  "$ZIPFORMER_DIR/encoder.onnx" "$ZIPFORMER_ENCODER_SHA256"
fetch_file "$ZIPFORMER_BASE/decoder-epoch-99-avg-1-chunk-16-left-128.int8.onnx" \
  "$ZIPFORMER_DIR/decoder.onnx" "$ZIPFORMER_DECODER_SHA256"
fetch_file "$ZIPFORMER_BASE/joiner-epoch-99-avg-1-chunk-16-left-128.int8.onnx" \
  "$ZIPFORMER_DIR/joiner.onnx" "$ZIPFORMER_JOINER_SHA256"
fetch_file "$ZIPFORMER_BASE/tokens.txt" \
  "$ZIPFORMER_DIR/tokens.txt" "$ZIPFORMER_TOKENS_SHA256"

# --- Kroko English (Captions default) ------------------------------------------
KROKO_DIR="$STAGE_DIR/assets/stt_models/en-kroko"
KROKO_ARCHIVE_PATH="$DOWNLOAD_DIR/$KROKO_ARCHIVE"
fetch_file "$KROKO_URL" "$KROKO_ARCHIVE_PATH" "$KROKO_ARCHIVE_SHA256"
tar -xjf "$KROKO_ARCHIVE_PATH" -C "$KROKO_DIR" --strip-components=1 \
  "${KROKO_ARCHIVE%.tar.bz2}"/{encoder.onnx,decoder.onnx,joiner.onnx,tokens.txt}
verify_sha256 "$KROKO_DIR/encoder.onnx" "$KROKO_ENCODER_SHA256"
verify_sha256 "$KROKO_DIR/decoder.onnx" "$KROKO_DECODER_SHA256"
verify_sha256 "$KROKO_DIR/joiner.onnx" "$KROKO_JOINER_SHA256"
verify_sha256 "$KROKO_DIR/tokens.txt" "$KROKO_TOKENS_SHA256"

# --- Mandarin streaming Zipformer (offline base assets only) ------------------
# Staged under offline/assets (not assets/) so the zh transducer ships in the
# offline base APK only; Live builds never see it.
ZH_DIR="$STAGE_DIR/offline/assets/stt_models/zh"
fetch_file "$ZH_BASE/encoder.int8.onnx" "$ZH_DIR/encoder.onnx" "$ZH_ENCODER_SHA256"
fetch_file "$ZH_BASE/decoder.onnx" "$ZH_DIR/decoder.onnx" "$ZH_DECODER_SHA256"
fetch_file "$ZH_BASE/joiner.int8.onnx" "$ZH_DIR/joiner.onnx" "$ZH_JOINER_SHA256"
fetch_file "$ZH_BASE/tokens.txt" "$ZH_DIR/tokens.txt" "$ZH_TOKENS_SHA256"

# --- Licenses -------------------------------------------------------------------
LICENSE_DIR="$STAGE_DIR/offline/assets/licenses"
cp "$WORK_DIR/transcribe.cpp/LICENSE" "$LICENSE_DIR/transcribe.cpp.txt"
cp "$WORK_DIR/transcribe.cpp/THIRD-PARTY-LICENSES.md" "$LICENSE_DIR/transcribe.third-party.txt"
cp "$WORK_DIR/llama/LICENSE" "$LICENSE_DIR/llama.cpp.txt"
fetch_file "https://huggingface.co/Aiden1020/Sotto-EN-ZH-TW-0.6B/resolve/d781691879b9c6bcc8c2fba56ca60160913c95eb/NOTICE" \
  "$LICENSE_DIR/Sotto-NOTICE.txt" "$SOTTO_NOTICE_SHA256"
fetch_file "https://www.apache.org/licenses/LICENSE-2.0.txt" \
  "$LICENSE_DIR/Apache-2.0.txt" "$APACHE_SHA256"
cat > "$LICENSE_DIR/models.txt" <<EOF
Sotto-EN-ZH-TW-0.6B Q5_K_M — Aiden1020/Sotto-EN-ZH-TW-0.6B, revision d781691879b9c6bcc8c2fba56ca60160913c95eb. Apache-2.0; see Sotto-NOTICE.txt.
Cohere Transcribe 2 Nano Q8_0 — CohereLabs/cohere-transcribe-2.0-nano, converted by handy-computer, revision e964315c3683c5c767418452ccce0819f455ac11. Apache-2.0.
Streaming Zipformer EN — csukuangfj/sherpa-onnx-streaming-zipformer-en-2023-06-26, revision $ZIPFORMER_REV. Apache-2.0.
LMT-60-0.6B Q4_K_M — mradermacher/LMT-60-0.6B-GGUF, revision $LMT_REV, quantized by mradermacher from NiuTrans/LMT-60-0.6B (revision dd189845cdc73346cef33c7a94f4b8bd8efdd4eb) and NiuTrans/LMT-60-sft-data. Upstream NiuTrans/LMT-60-0.6B is Apache-2.0; see Apache-2.0.txt.
Streaming Zipformer ZH (Mandarin, int8) — csukuangfj/sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30, revision $ZH_REV, converted from yuekai/icefall-asr-multi-zh-hans-zipformer-large (training code: k2-fsa/icefall). Apache-2.0; see Apache-2.0.txt.
EOF

echo "FETCH_OK work=$WORK_DIR stage=$STAGE_DIR"
