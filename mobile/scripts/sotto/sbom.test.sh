#!/usr/bin/env bash
# Tests for sbom.sh using a tiny fixture artifact, fixture pins and a
# fixture bun.lock. Requires: syft (or $SYFT_BIN), python3.
# Run: bash mobile/scripts/sotto/sbom.test.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SBOM_SH="$SCRIPT_DIR/sbom.sh"
SYFT_BIN="${SYFT_BIN:-syft}"
command -v "$SYFT_BIN" >/dev/null 2>&1 || command -v syft >/dev/null 2>&1 || {
  echo "syft not found (set SYFT_BIN)" >&2; exit 1; }
SYFT_BIN="$(command -v "$SYFT_BIN" || command -v syft)"

sha256() { python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FIX="$WORK/fixture"
mkdir -p "$FIX/stage/base/assets/stt_models/en-kroko" \
         "$FIX/stage/base/assets/stt_models/en-zipformer-320" \
         "$FIX/stage/base/assets/stt_models/zh" \
         "$FIX/stage/base/lib/arm64-v8a" \
         "$FIX/stage/aimodels/assets/models"

printf 'fake sotto gguf' > "$FIX/stage/aimodels/assets/models/Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf"
printf 'fake nano gguf' > "$FIX/stage/aimodels/assets/models/cohere-transcribe-2.0-nano-Q8_0.gguf"
printf 'fake lmt gguf' > "$FIX/stage/aimodels/assets/models/LMT-60-0.6B.Q4_K_M.gguf"
printf 'kroko encoder' > "$FIX/stage/base/assets/stt_models/en-kroko/encoder.onnx"
printf 'kroko decoder' > "$FIX/stage/base/assets/stt_models/en-kroko/decoder.onnx"
printf 'kroko joiner' > "$FIX/stage/base/assets/stt_models/en-kroko/joiner.onnx"
printf 'kroko tokens' > "$FIX/stage/base/assets/stt_models/en-kroko/tokens.txt"
printf 'zipformer encoder' > "$FIX/stage/base/assets/stt_models/en-zipformer-320/encoder.onnx"
printf 'zipformer decoder' > "$FIX/stage/base/assets/stt_models/en-zipformer-320/decoder.onnx"
printf 'zipformer joiner' > "$FIX/stage/base/assets/stt_models/en-zipformer-320/joiner.onnx"
printf 'zipformer tokens' > "$FIX/stage/base/assets/stt_models/en-zipformer-320/tokens.txt"
printf 'zh encoder' > "$FIX/stage/base/assets/stt_models/zh/encoder.onnx"
printf 'zh decoder' > "$FIX/stage/base/assets/stt_models/zh/decoder.onnx"
printf 'zh joiner' > "$FIX/stage/base/assets/stt_models/zh/joiner.onnx"
printf 'zh tokens' > "$FIX/stage/base/assets/stt_models/zh/tokens.txt"
printf 'fake libsotto' > "$FIX/stage/base/lib/arm64-v8a/libsotto.so"
printf 'fake libnano' > "$FIX/stage/base/lib/arm64-v8a/libnano_asr.so"
printf 'fake manifest' > "$FIX/stage/AndroidManifest.xml"

SOTTO_SHA="$(sha256 "$FIX/stage/aimodels/assets/models/Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf")"
NANO_SHA="$(sha256 "$FIX/stage/aimodels/assets/models/cohere-transcribe-2.0-nano-Q8_0.gguf")"
KROKO_ENC_SHA="$(sha256 "$FIX/stage/base/assets/stt_models/en-kroko/encoder.onnx")"
KROKO_TOK_SHA="$(sha256 "$FIX/stage/base/assets/stt_models/en-kroko/tokens.txt")"
ZF_ENC_SHA="$(sha256 "$FIX/stage/base/assets/stt_models/en-zipformer-320/encoder.onnx")"
LMT_SHA="$(sha256 "$FIX/stage/aimodels/assets/models/LMT-60-0.6B.Q4_K_M.gguf")"
ZH_ENC_SHA="$(sha256 "$FIX/stage/base/assets/stt_models/zh/encoder.onnx")"
ZH_TOK_SHA="$(sha256 "$FIX/stage/base/assets/stt_models/zh/tokens.txt")"
LIB_SOTTO_SHA="$(sha256 "$FIX/stage/base/lib/arm64-v8a/libsotto.so")"
LLAMA_SHA="5ecbe1ac17ec0484c5b44af0bd580cdc9c428ed4"
TRANSCRIBE_SHA="fcdf11ce393741db1bf7a84c9d3b6d74c6684866"
INTEGRITY="$(python3 -c 'import base64,hashlib; print(base64.b64encode(hashlib.sha512(b"react-19.2.0").digest()).decode())')"

cat > "$FIX/fetch-native.sh" <<EOF
LLAMA_REPO="https://github.com/ggml-org/llama.cpp.git"
LLAMA_SHA="$LLAMA_SHA"
TRANSCRIBE_REPO="https://github.com/handy-computer/transcribe.cpp.git"
TRANSCRIBE_SHA="$TRANSCRIBE_SHA"
SOTTO_FILE="Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf"
SOTTO_URL="https://huggingface.co/Aiden1020/Sotto-EN-ZH-TW-0.6B/resolve/d781691879b9c6bcc8c2fba56ca60160913c95eb/\$SOTTO_FILE"
SOTTO_SHA256="$SOTTO_SHA"
NANO_FILE="cohere-transcribe-2.0-nano-Q8_0.gguf"
NANO_URL="https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/e964315c3683c5c767418452ccce0819f455ac11/\$NANO_FILE"
NANO_SHA256="$NANO_SHA"
ZIPFORMER_REV="672fbf1b30579d6585301139bb363f42a0ad4a24"
ZIPFORMER_BASE="https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-2023-06-26/resolve/\$ZIPFORMER_REV"
ZIPFORMER_ENCODER_SHA256="$ZF_ENC_SHA"
ZIPFORMER_DECODER_SHA256="$(sha256 "$FIX/stage/base/assets/stt_models/en-zipformer-320/decoder.onnx")"
ZIPFORMER_JOINER_SHA256="$(sha256 "$FIX/stage/base/assets/stt_models/en-zipformer-320/joiner.onnx")"
ZIPFORMER_TOKENS_SHA256="$(sha256 "$FIX/stage/base/assets/stt_models/en-zipformer-320/tokens.txt")"
KROKO_ARCHIVE="sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06.tar.bz2"
KROKO_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/\$KROKO_ARCHIVE"
KROKO_ENCODER_SHA256="$KROKO_ENC_SHA"
KROKO_DECODER_SHA256="$(sha256 "$FIX/stage/base/assets/stt_models/en-kroko/decoder.onnx")"
KROKO_JOINER_SHA256="$(sha256 "$FIX/stage/base/assets/stt_models/en-kroko/joiner.onnx")"
KROKO_TOKENS_SHA256="$KROKO_TOK_SHA"
LMT_REV="86942b9f925bfccd4196d4982578b46413a1f73f"
LMT_FILE="LMT-60-0.6B.Q4_K_M.gguf"
LMT_URL="https://huggingface.co/mradermacher/LMT-60-0.6B-GGUF/resolve/\$LMT_REV/\$LMT_FILE"
LMT_SHA256="$LMT_SHA"
ZH_REV="a65c41b60ff6b0a4da38b0e64eabf038861c2318"
ZH_BASE="https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30/resolve/\$ZH_REV"
ZH_ENCODER_SHA256="$ZH_ENC_SHA"
ZH_DECODER_SHA256="$(sha256 "$FIX/stage/base/assets/stt_models/zh/decoder.onnx")"
ZH_JOINER_SHA256="$(sha256 "$FIX/stage/base/assets/stt_models/zh/joiner.onnx")"
ZH_TOKENS_SHA256="$ZH_TOK_SHA"
EOF

cat > "$FIX/bun.lock" <<EOF
{
  "lockfileVersion": 1,
  "packages": {
    "react": ["react@19.2.0", "", {}, "sha512-$INTEGRITY"],
    "@scope/pkg": ["@scope/pkg@2.0.0", "", {}],
    "@mentra/engine": ["@mentra/engine@workspace:../../modules/engine", "", {}],
  },
}
EOF

build_zip() { # <zip-path> <sotto-content>
  python3 - "$1" "$2" "$FIX/stage" <<'PY'
import os, sys, zipfile
out, sotto_content, stage = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(out, "w") as z:
    for root, _dirs, files in os.walk(stage):
        for name in sorted(files):
            full = os.path.join(root, name)
            arc = os.path.relpath(full, stage)
            if arc.endswith("Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf"):
                z.writestr(arc, sotto_content)
            else:
                z.write(full, arc)
PY
}

build_zip_replace() { # <zip-path> <arc-suffix> <replacement-content>
  python3 - "$1" "$2" "$3" "$FIX/stage" <<'PY'
import os, sys, zipfile
out, suffix, content, stage = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
with zipfile.ZipFile(out, "w") as z:
    for root, _dirs, files in os.walk(stage):
        for name in sorted(files):
            full = os.path.join(root, name)
            arc = os.path.relpath(full, stage)
            if arc.endswith(suffix):
                z.writestr(arc, content)
            else:
                z.write(full, arc)
PY
}

run_sbom() { # <artifact> <output>
  SYFT_BIN="$SYFT_BIN" E2S_FETCH_NATIVE="$FIX/fetch-native.sh" E2S_BUN_LOCK="$FIX/bun.lock" \
    bash "$SBOM_SH" "$1" "$2" "$WORK"
}

# --- happy path: zip artifact -----------------------------------------------
build_zip "$WORK/fake-play.aab" "$(cat "$FIX/stage/aimodels/assets/models/Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf")"
run_sbom "$WORK/fake-play.aab" "$WORK/play.spdx.json"

python3 - "$WORK/play.spdx.json" "$SOTTO_SHA" "$KROKO_ENC_SHA" "$LIB_SOTTO_SHA" "$LLAMA_SHA" "$TRANSCRIBE_SHA" "$ZF_ENC_SHA" "$LMT_SHA" "$ZH_ENC_SHA" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
sotto_sha, kroko_enc_sha, lib_sha, llama_sha, trans_sha, zf_enc_sha, lmt_sha, zh_enc_sha = sys.argv[2:10]
assert doc["spdxVersion"] == "SPDX-2.3", doc.get("spdxVersion")
pkgs = {p["name"]: p for p in doc["packages"]}
def checksum(pkg):
    return {c["algorithm"]: c["checksumValue"] for c in pkg.get("checksums", [])}
sotto = pkgs["Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf"]
assert checksum(sotto)["SHA256"] == sotto_sha, sotto
assert sotto["licenseConcluded"] == "Apache-2.0", sotto
assert "d781691879b9c6bcc8c2fba56ca60160913c95eb" in sotto["downloadLocation"], sotto
assert checksum(pkgs["encoder.onnx"])["SHA256"] in (kroko_enc_sha, zf_enc_sha, zh_enc_sha), "encoder.onnx package hash unexpected"
lmt = pkgs["LMT-60-0.6B.Q4_K_M.gguf"]
assert checksum(lmt)["SHA256"] == lmt_sha, lmt
assert lmt["licenseConcluded"] == "Apache-2.0", lmt
assert "86942b9f925bfccd4196d4982578b46413a1f73f" in lmt["downloadLocation"], lmt
zh_encs = [p for p in doc["packages"] if p["name"] == "encoder.onnx" and checksum(p)["SHA256"] == zh_enc_sha]
assert len(zh_encs) == 1, zh_encs
assert zh_encs[0]["licenseConcluded"] == "Apache-2.0", zh_encs[0]
assert "sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30" in zh_encs[0]["downloadLocation"], zh_encs[0]
assert zh_encs[0]["versionInfo"] == "a65c41b60ff6b0a4da38b0e64eabf038861c2318", zh_encs[0]
assert checksum(pkgs["libsotto.so"])["SHA256"] == lib_sha, pkgs["libsotto.so"]
assert pkgs["llama.cpp"]["versionInfo"] == llama_sha, pkgs["llama.cpp"]
assert pkgs["transcribe.cpp"]["versionInfo"] == trans_sha, pkgs["transcribe.cpp"]
assert pkgs["react"]["versionInfo"] == "19.2.0", pkgs["react"]
assert len(checksum(pkgs["react"])["SHA512"]) == 128, pkgs["react"]
purls = {ref["referenceLocator"] for p in doc["packages"] for ref in p.get("externalRefs", [])}
assert "pkg:npm/react@19.2.0" in purls, purls
assert "pkg:npm/%40scope/pkg@2.0.0" in purls, purls
assert f"pkg:github/ggml-org/llama.cpp@{llama_sha}" in purls, purls
assert not any(str(p.get("versionInfo", "")).startswith("workspace:") for p in doc["packages"])
assert "bun" in pkgs and "syft" in pkgs, sorted(pkgs)
described = {r["relatedSpdxElement"] for r in doc["relationships"] if r["relationshipType"] == "DESCRIBES"}
assert sotto["SPDXID"] in described, "model package not described by document"
names = [p["SPDXID"] for p in doc["packages"]]
assert len(names) == len(set(names)), "duplicate SPDXIDs"
print("PASS zip artifact SBOM content")
PY

# encoder.onnx appears three times (kroko + zipformer + zh): all checksum packages exist
ENC_COUNT="$(python3 -c '
import json,sys
doc=json.load(open(sys.argv[1]))
encs=[p for p in doc["packages"] if p["name"]=="encoder.onnx"]
assert len(encs)==3, encs
print(len(encs))' "$WORK/play.spdx.json")"
[ "$ENC_COUNT" = "3" ] && echo "PASS duplicate-basename model packages kept separate"

# --- mismatch: tampered model bytes must fail -------------------------------
build_zip "$WORK/tampered.aab" "tampered sotto bytes"
if run_sbom "$WORK/tampered.aab" "$WORK/tampered.spdx.json" > "$WORK/mismatch.log" 2>&1; then
  echo "FAIL: tampered artifact unexpectedly produced an SBOM" >&2; exit 1
fi
grep -q "mismatch" "$WORK/mismatch.log"
echo "PASS tampered model rejected"

cp "$WORK/fake-play.aab" "$WORK/missing.aab"
zip -dq "$WORK/missing.aab" 'aimodels/assets/models/cohere-transcribe-2.0-nano-Q8_0.gguf'
if run_sbom "$WORK/missing.aab" "$WORK/missing.spdx.json" > "$WORK/missing.log" 2>&1; then
  echo "FAIL: missing model unexpectedly produced an SBOM" >&2; exit 1
fi
grep -q "expected exactly one cohere" "$WORK/missing.log"
echo "PASS incomplete model pack rejected"

# --- mismatch: tampered LMT bytes must fail ---------------------------------
build_zip_replace "$WORK/tampered-lmt.aab" "LMT-60-0.6B.Q4_K_M.gguf" "tampered lmt bytes"
if run_sbom "$WORK/tampered-lmt.aab" "$WORK/tampered-lmt.spdx.json" > "$WORK/mismatch-lmt.log" 2>&1; then
  echo "FAIL: tampered LMT artifact unexpectedly produced an SBOM" >&2; exit 1
fi
grep -q "mismatch" "$WORK/mismatch-lmt.log"
echo "PASS tampered LMT model rejected"

cp "$WORK/fake-play.aab" "$WORK/missing-zh.aab"
zip -dq "$WORK/missing-zh.aab" 'base/assets/stt_models/zh/joiner.onnx'
if run_sbom "$WORK/missing-zh.aab" "$WORK/missing-zh.spdx.json" > "$WORK/missing-zh.log" 2>&1; then
  echo "FAIL: missing zh model unexpectedly produced an SBOM" >&2; exit 1
fi
grep -q "expected exactly one stt_models/zh/joiner.onnx" "$WORK/missing-zh.log"
echo "PASS incomplete Mandarin model rejected"

# --- directory artifact (stage layout) --------------------------------------
run_sbom "$FIX/stage" "$WORK/stage.spdx.json"
python3 - "$WORK/stage.spdx.json" "$KROKO_TOK_SHA" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
tokes = [p for p in doc["packages"] if p["name"] == "tokens.txt"]
assert len(tokes) == 3, tokes
hashes = {p["checksums"][0]["checksumValue"] for p in tokes}
assert sys.argv[2] in hashes, hashes
print("PASS directory artifact SBOM content")
PY

echo "SBOM_TEST_ALL_PASS"
