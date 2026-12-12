#!/usr/bin/env bash
# Generate an SPDX 2.3 SBOM (JSON) for one Easy2See release artifact.
#
# Usage: sbom.sh <artifact> <output.spdx.json> [repo-root]
#   <artifact>  .apk/.aab file, or a staging directory with the same layout
#   <repo-root> checkout root (default: derived from this script's location)
#
# The base inventory comes from Syft (JSON SPDX output). This script then
# enriches it with facts Syft cannot see inside a built artifact:
#   - SHA-256 of every shipped model file and of libsotto.so/libnano_asr.so,
#     computed from the artifact bytes themselves and checked against the
#     pins in fetch-native.sh (a mismatch fails the run);
#   - the pinned native source commits (llama.cpp, transcribe.cpp);
#   - the resolved JavaScript dependencies from mobile/bun.lock;
#   - the toolchain actually present (Bun, Node, Java, Android SDK/NDK, Syft).
#
# Env: SYFT_BIN (default: syft), E2S_FETCH_NATIVE, E2S_BUN_LOCK override the
# pin/lockfile inputs (used by sbom.test.sh with fixtures).
set -euo pipefail

ARTIFACT="${1:?usage: sbom.sh <artifact> <output.spdx.json> [repo-root]}"
OUTPUT="${2:?usage: sbom.sh <artifact> <output.spdx.json> [repo-root]}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${3:-$(cd "$SCRIPT_DIR/../../.." && pwd)}"
FETCH_NATIVE="${E2S_FETCH_NATIVE:-$REPO_ROOT/mobile/scripts/sotto/fetch-native.sh}"
BUN_LOCK="${E2S_BUN_LOCK:-$REPO_ROOT/mobile/bun.lock}"

if [ ! -e "$ARTIFACT" ]; then echo "artifact not found: $ARTIFACT" >&2; exit 1; fi
if [ ! -f "$FETCH_NATIVE" ]; then echo "fetch-native.sh not found: $FETCH_NATIVE" >&2; exit 1; fi

SYFT_BIN="${SYFT_BIN:-syft}"
if ! SYFT_RESOLVED="$(command -v "$SYFT_BIN" 2>/dev/null)"; then
  echo "syft not found (set SYFT_BIN): $SYFT_BIN" >&2; exit 1
fi
SYFT_VERSION="$("$SYFT_RESOLVED" --version 2>/dev/null | awk '{print $NF}')"
[ -n "$SYFT_VERSION" ] || SYFT_VERSION="unknown"

E2S_BUN_VERSION="$(bun --version)"
E2S_NODE_VERSION="$(node -p process.versions.node)"
E2S_JAVA_VERSION="$(java -version 2>&1 | awk -F'"' 'NR==1 {print $2}')"
E2S_NDK_VERSION=27.1.12297006
E2S_BUILD_TOOLS_VERSION=37.0.0
export E2S_SYFT_VERSION="$SYFT_VERSION" E2S_BUN_VERSION E2S_NODE_VERSION E2S_JAVA_VERSION \
  E2S_NDK_VERSION E2S_BUILD_TOOLS_VERSION

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
BASE_JSON="$WORK_DIR/syft-base.json"

echo "== syft scan $ARTIFACT (syft $SYFT_VERSION) =="
if ! "$SYFT_RESOLVED" scan "$ARTIFACT" -o spdx-json -q > "$BASE_JSON" 2> "$WORK_DIR/syft.log"; then
  cat "$WORK_DIR/syft.log" >&2
  echo "syft scan failed for $ARTIFACT" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUTPUT")"
echo "== enrich SBOM -> $OUTPUT =="
python3 - "$BASE_JSON" "$OUTPUT" "$ARTIFACT" "$FETCH_NATIVE" "$BUN_LOCK" <<'PY'
import base64, hashlib, json, os, re, sys, zipfile
from urllib.parse import quote

base_path, out_path, artifact, fetch_native_path, bun_lock_path = sys.argv[1:6]

def fail(msg):
    print(f"sbom: {msg}", file=sys.stderr)
    sys.exit(1)

# --- pins from fetch-native.sh -------------------------------------------
pins = dict(re.findall(r'^([A-Z][A-Z0-9_]*)="([^"]*)"', open(fetch_native_path).read(), re.M))
for _ in range(4):  # expand references such as $ZIPFORMER_REV inside URLs
    pins = {k: re.sub(r"\$([A-Z][A-Z0-9_]*)", lambda m: pins.get(m.group(1), m.group(0)), v) for k, v in pins.items()}
for needed in ("LLAMA_REPO", "LLAMA_SHA", "TRANSCRIBE_REPO", "TRANSCRIBE_SHA"):
    if needed not in pins:
        fail(f"pin {needed} missing from {fetch_native_path}")

# --- shipped files: hash from the artifact bytes --------------------------
def is_model_or_lib(path):
    parts = path.split("/")
    base = parts[-1]
    if base.endswith((".gguf", ".onnx")):
        return True
    if "stt_models" in parts and (base.endswith(".onnx") or base == "tokens.txt"):
        return True
    return base in ("libsotto.so", "libnano_asr.so")

def hash_zip(zf, info):
    h = hashlib.sha256()
    with zf.open(info) as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def hash_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

shipped = []  # (artifact-internal path, sha256)
if os.path.isdir(artifact):
    for root, _dirs, files in os.walk(artifact):
        for name in sorted(files):
            full = os.path.join(root, name)
            rel = os.path.relpath(full, artifact).replace(os.sep, "/")
            if is_model_or_lib(rel):
                shipped.append((rel, hash_file(full)))
elif zipfile.is_zipfile(artifact):
    with zipfile.ZipFile(artifact) as zf:
        for info in zf.infolist():
            if not info.is_dir() and is_model_or_lib(info.filename):
                shipped.append((info.filename, hash_zip(zf, info)))
else:
    fail(f"artifact is neither a directory nor a zip: {artifact}")
shipped.sort()

def expected_for(path):
    """(sha256, downloadLocation, versionInfo) pinned for a shipped path."""
    parts = path.split("/")
    base = parts[-1]
    if path.endswith("assets/vad/silero_vad.onnx"):
        return ("a35ebf52fd3ce5f1469b2a36158dba761bc47b973ea3382b3186ca15b1f5af28", None, None)
    if "stt_models" in parts:
        i = parts.index("stt_models")
        model_dir = parts[i + 1] if i + 1 < len(parts) else ""
        kind = {"encoder.onnx": "ENCODER", "decoder.onnx": "DECODER",
                "joiner.onnx": "JOINER", "tokens.txt": "TOKENS"}.get(base)
        if kind and model_dir == "en-zipformer-320":
            return (pins.get(f"ZIPFORMER_{kind}_SHA256"), pins.get("ZIPFORMER_BASE"),
                    pins.get("ZIPFORMER_REV"))
        if kind and model_dir == "zh":
            return (pins.get(f"ZH_{kind}_SHA256"), pins.get("ZH_BASE"),
                    pins.get("ZH_REV"))
        if kind and model_dir == "en-kroko":
            version = None
            m = re.search(r"-(\d{4}-\d{2}-\d{2})\.tar\.bz2$", pins.get("KROKO_ARCHIVE", ""))
            if m:
                version = m.group(1)
            return (pins.get(f"KROKO_{kind}_SHA256"), pins.get("KROKO_URL"), version)
        return (None, None, None)
    if base == pins.get("SOTTO_FILE"):
        return (pins.get("SOTTO_SHA256"), pins.get("SOTTO_URL"), "d781691879b9c6bcc8c2fba56ca60160913c95eb")
    if base == pins.get("NANO_FILE"):
        return (pins.get("NANO_SHA256"), pins.get("NANO_URL"), "e964315c3683c5c767418452ccce0819f455ac11")
    if base == pins.get("LMT_FILE"):
        return (pins.get("LMT_SHA256"), pins.get("LMT_URL"), pins.get("LMT_REV"))
    return (None, None, None)

mismatches, missing_pins = [], []
model_names_found = set()
for path, digest in shipped:
    expected, _url, _ver = expected_for(path)
    model_names_found.add(path.split("/")[-1])
    if expected is None:
        if not path.endswith(("libsotto.so", "libnano_asr.so")):
            missing_pins.append(path)
    elif expected != digest:
        mismatches.append(f"{path}: expected {expected}, artifact has {digest}")
if mismatches:
    fail("shipped file hash mismatch(es):\n  " + "\n  ".join(mismatches))
if missing_pins:
    fail("unrecognized models: " + ", ".join(missing_pins))
for key in ("SOTTO_FILE", "NANO_FILE", "LMT_FILE"):
    name = pins[key]
    locations = [path for path, _ in shipped if path.split("/")[-1] == name]
    if len(locations) != 1:
        fail(f"expected exactly one {name}: {locations}")
    if artifact.endswith((".aab", ".apk")):
        prefix = "aimodels/" if artifact.endswith(".aab") else ""
        if locations[0] != prefix + "assets/models/" + name:
            fail(f"wrong model location: {locations[0]}")
# Every Mandarin transducer file must be present exactly once (offline base).
for zh_name in ("encoder.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt"):
    suffix = f"stt_models/zh/{zh_name}"
    locations = [path for path, _ in shipped if path.endswith(suffix)]
    if len(locations) != 1:
        fail(f"expected exactly one {suffix}: {locations}")
for lib in ("libsotto.so", "libnano_asr.so"):
    if lib not in model_names_found:
        fail(f"missing native library: {lib}")

# --- load Syft base ---------------------------------------------------------
doc = json.load(open(base_path))
if doc.get("spdxVersion") != "SPDX-2.3":
    fail(f"expected SPDX-2.3 from Syft, got {doc.get('spdxVersion')!r}")
packages = doc.setdefault("packages", [])
relationships = doc.setdefault("relationships", [])
existing_ids = {p.get("SPDXID") for p in packages}
existing_purls = set()
for p in packages:
    for ref in p.get("externalRefs", []):
        if ref.get("referenceLocator", "").startswith("pkg:npm/"):
            existing_purls.add(ref["referenceLocator"])

def sanitize(text):
    return re.sub(r"[^A-Za-z0-9.\-]", "-", text).strip("-") or "x"

def add_package(pkg):
    if pkg["SPDXID"] in existing_ids:
        return None
    existing_ids.add(pkg["SPDXID"])
    packages.append(pkg)
    relationships.append({
        "spdxElementId": "SPDXRef-DOCUMENT",
        "relatedSpdxElement": pkg["SPDXID"],
        "relationshipType": "DESCRIBES",
    })
    return pkg

def make_package(name, suffix, version=None, download="NOASSERTION", checksums=None,
                 refs=None, license_=None):
    pkg = {
        "name": name,
        "SPDXID": "SPDXRef-E2S-" + sanitize(suffix),
        "supplier": "NOASSERTION",
        "downloadLocation": download,
        "filesAnalyzed": False,
        "licenseConcluded": license_ or "NOASSERTION",
        "licenseDeclared": license_ or "NOASSERTION",
        "copyrightText": "NOASSERTION",
    }
    if version:
        pkg["versionInfo"] = version
    if checksums:
        pkg["checksums"] = checksums
    if refs:
        pkg["externalRefs"] = refs
    return pkg

def purl_ref(locator):
    return [{"referenceCategory": "PACKAGE-MANAGER", "referenceType": "purl",
             "referenceLocator": locator}]

# --- shipped models and native libraries ------------------------------------
for path, digest in shipped:
    base = path.split("/")[-1]
    expected, url, version = expected_for(path)
    is_lib = base in ("libsotto.so", "libnano_asr.so")
    add_package(make_package(
        base, path,
        version=version,
        download=url or "NOASSERTION",
        checksums=[{"algorithm": "SHA256", "checksumValue": digest}],
        license_="Apache-2.0" if base in (pins.get("SOTTO_FILE"), pins.get("NANO_FILE"), pins.get("LMT_FILE")) or "sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30" in (url or "") else None,
    ))

# --- pinned native sources ---------------------------------------------------
for name, repo_key, sha_key, purl_repo in (
    ("llama.cpp", "LLAMA_REPO", "LLAMA_SHA", "ggml-org/llama.cpp"),
    ("transcribe.cpp", "TRANSCRIBE_REPO", "TRANSCRIBE_SHA", "handy-computer/transcribe.cpp"),
):
    sha = pins[sha_key]
    add_package(make_package(
        name, f"{name}-{sha}",
        version=sha,
        download=pins[repo_key],
        refs=purl_ref(f"pkg:github/{purl_repo}@{sha}"),
    ))

# --- JavaScript dependencies from mobile/bun.lock ---------------------------
def load_jsonc(path):
    text = open(path).read()
    return json.loads(re.sub(r",(\s*[}\]])", r"\1", text))

if os.path.exists(bun_lock_path):
    lock = load_jsonc(bun_lock_path)
    seen = set()
    for _key, value in (lock.get("packages") or {}).items():
        if not isinstance(value, list) or not value or not isinstance(value[0], str):
            continue
        ident = value[0]
        at = ident.rfind("@")
        if at <= 0:
            continue
        name, version = ident[:at], ident[at + 1:]
        if version.startswith(("workspace:", "file:", "link:", "portal:")):
            continue
        if (name, version) in seen:
            continue
        seen.add((name, version))
        purl = f"pkg:npm/{quote(name, safe='/')}@{quote(version, safe='.-')}"
        if purl in existing_purls:
            continue
        checksums = None
        for item in value[1:]:
            if isinstance(item, str) and item.startswith("sha512-"):
                try:
                    checksums = [{"algorithm": "SHA512",
                                  "checksumValue": base64.b64decode(item[7:]).hex()}]
                except Exception:
                    checksums = None
                break
        short = name.rsplit("/", 1)[-1]
        download = f"https://registry.npmjs.org/{name}/-/{short}-{version}.tgz"
        # Scoped tarball file name drops the scope: @scope/name/-/name-ver.tgz
        add_package(make_package(
            name, f"npm-{name}-{version}", version=version, download=download,
            checksums=checksums, refs=purl_ref(purl)))
else:
    print(f"sbom: warning: bun.lock not found at {bun_lock_path}", file=sys.stderr)

# --- toolchain actually present ---------------------------------------------
for name, suffix, version in (
    ("bun", "bun", os.environ.get("E2S_BUN_VERSION", "1.4.4")),
    ("node", "node", os.environ.get("E2S_NODE_VERSION", "26")),
    ("OpenJDK", "openjdk", os.environ["E2S_JAVA_VERSION"]),
    ("Android NDK", "android-ndk", os.environ.get("E2S_NDK_VERSION", "27.1.12297006")),
    ("Android SDK build-tools", "android-build-tools", os.environ.get("E2S_BUILD_TOOLS_VERSION", "37.0.0")),
    ("Android SDK platform", "android-platform-37", "37"),
    ("syft", "syft", os.environ.get("E2S_SYFT_VERSION", "unknown")),
):
    add_package(make_package(name, suffix, version=version))

# --- finalize, deterministically ordered -------------------------------------
creators = doc.setdefault("creationInfo", {}).setdefault("creators", [])
if "Tool: easy2see-sbom.sh" not in creators:
    creators.append("Tool: easy2see-sbom.sh")
packages.sort(key=lambda p: p.get("SPDXID", ""))
seen_rel = set()
unique_rels = []
for rel in relationships:
    key = (rel.get("spdxElementId"), rel.get("relationshipType"), rel.get("relatedSpdxElement"))
    if key not in seen_rel:
        seen_rel.add(key)
        unique_rels.append(rel)
doc["relationships"] = sorted(
    unique_rels, key=lambda r: (r.get("spdxElementId", ""), r.get("relationshipType", ""), r.get("relatedSpdxElement", "")))
with open(out_path, "w") as f:
    json.dump(doc, f, indent=2)
    f.write("\n")
print(f"SBOM_OK packages={len(packages)} shipped_files={len(shipped)} output={out_path}")
PY

SIZE="$(wc -c < "$OUTPUT" | tr -d ' ')"
if [ "$SIZE" -gt 16777216 ]; then
  echo "SBOM exceeds the 16 MiB attestation limit: $OUTPUT ($SIZE bytes)" >&2
  exit 1
fi
echo "SBOM_WRITTEN $OUTPUT ($SIZE bytes)"
