#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="$(uname -m)"
if [[ "$ARCH" != arm64 && "$ARCH" != x86_64 ]]; then
  echo "Unsupported macOS architecture: $ARCH" >&2
  exit 1
fi
OUT="$PWD/dist"
APP="$OUT/Slipstream.app"
APP_RESOURCES="$APP/Contents/Resources"
# Runtimes are staged outside the app and published as separate release assets.
RUNTIME="$PWD/.runtime/ollama-root"
WHISPER_ROOT="$PWD/.runtime/whisper-root"
WHISPER_RUNTIME="$WHISPER_ROOT/whisper"
OFFICIAL_RUNTIME="$PWD/.runtime/ollama-official"
SIGN_IDENTITY="${SLIPSTREAM_SIGN_IDENTITY:--}"
NOTARY_PROFILE="${SLIPSTREAM_NOTARY_PROFILE:-}"
# Local package builds retain the old self-contained behavior. CI and releases
# default to the slim DMG; set SLIPSTREAM_BUNDLE_RUNTIMES=0 locally to test it.
BUNDLE_RUNTIMES="${SLIPSTREAM_BUNDLE_RUNTIMES:-}"
if [[ -z "$BUNDLE_RUNTIMES" ]]; then
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then BUNDLE_RUNTIMES=0; else BUNDLE_RUNTIMES=1; fi
fi
if [[ "$BUNDLE_RUNTIMES" != 0 && "$BUNDLE_RUNTIMES" != 1 ]]; then
  echo "SLIPSTREAM_BUNDLE_RUNTIMES must be 0 or 1." >&2
  exit 1
fi
DEVELOPER_ID=0
if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then DEVELOPER_ID=1; fi
if [[ -n "$NOTARY_PROFILE" && "$DEVELOPER_ID" != 1 ]]; then
  echo "Notarization requires a Developer ID Application identity." >&2
  exit 1
fi
size_of() {
  if [[ "$(uname -s)" == Darwin ]]; then stat -f%z "$1"; else stat -c%s "$1"; fi
}
# Keep repeat builds independent of earlier downloads, archives and signatures.
rm -rf "$APP" "$OUT/dmg-stage" "$OUT/Slipstream.iconset" \
  .runtime/whisper .runtime/whisper-build .runtime/ollama-root \
  .runtime/whisper-root .runtime/ollama-official
rm -f "$OUT"/*.dmg "$OUT"/*.tar.gz "$OUT"/*.sha256
mkdir -p "$APP/Contents/MacOS" "$APP_RESOURCES/Licenses" "$RUNTIME" "$WHISPER_RUNTIME" .runtime
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Slipstream"
cp "$BIN" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
REVISION="${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo local)}"
REVISION="${REVISION:0:12}"
plutil -insert SlipstreamRevision -string "$REVISION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "${GITHUB_RUN_NUMBER:-2}" "$APP/Contents/Info.plist"
# The app and its first-run runtime assets use the same release tag. CI creates
# that release only after both architecture jobs have uploaded their artifacts.
RELEASE_TAG="${SLIPSTREAM_RELEASE_TAG:-}"
if [[ -z "$RELEASE_TAG" && "${GITHUB_REF:-}" == refs/tags/v* ]]; then
  RELEASE_TAG="${GITHUB_REF#refs/tags/}"
fi
if [[ -z "$RELEASE_TAG" ]]; then RELEASE_TAG="preview-$REVISION"; fi
REPOSITORY="${GITHUB_REPOSITORY:-teckedd-code2save/slipstream}"
RUNTIME_BASE="https://github.com/$REPOSITORY/releases/download/$RELEASE_TAG"
# Pinned official universal archive. CI thins compatible Mach-O files to the
# runner architecture and excludes optional slices for the other CPU before
# creating the architecture-specific first-run asset.
OLLAMA_VERSION=v0.40.10
OLLAMA_SHA=ac4f4d012a6d156718eef9aa8f2c7dd7e1f5c47362faf84d3eed412d805f2e2b
OLLAMA_OFFICIAL_SIZE=181123017
curl --fail --location --retry 3 -o .runtime/ollama-official.tgz "https://github.com/ollama/ollama/releases/download/$OLLAMA_VERSION/ollama-darwin.tgz"
test "$(size_of .runtime/ollama-official.tgz)" = "$OLLAMA_OFFICIAL_SIZE"
echo "$OLLAMA_SHA  .runtime/ollama-official.tgz" | shasum -a 256 -c -
mkdir -p "$OFFICIAL_RUNTIME"
tar -xzf .runtime/ollama-official.tgz -C "$OFFICIAL_RUNTIME"
OFFICIAL_OLLAMA="$OFFICIAL_RUNTIME/ollama"
if [[ ! -x "$OFFICIAL_OLLAMA" ]]; then OFFICIAL_OLLAMA="$OFFICIAL_RUNTIME/bin/ollama"; fi
if [[ ! -x "$OFFICIAL_OLLAMA" ]]; then
  echo "Unexpected Ollama archive layout: missing ollama executable" >&2
  exit 1
fi
# Copy the archive contents without depending on ditto's destination semantics.
(cd "$OFFICIAL_RUNTIME" && tar -cf - .) | (cd "$RUNTIME" && tar -xf -)
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then
    if ! lipo "$f" -verify_arch "$ARCH" >/dev/null 2>&1; then
      case "$f" in
        "$RUNTIME/ollama"|"$RUNTIME/bin/ollama"|"$RUNTIME/llama-server"|"$RUNTIME/bin/llama-server"|"$RUNTIME/llama-quantize"|"$RUNTIME/bin/llama-quantize")
          echo "Required Ollama executable does not contain $ARCH: $f" >&2
          exit 1
          ;;
        *)
          # The universal archive also carries optional payloads for the other
          # CPU. They are not usable on this runner and must not be published.
          echo "Excluding incompatible Ollama payload: $f"
          rm -f "$f"
          ;;
      esac
      continue
    fi
    info="$(lipo -info "$f")"
    if [[ "$info" != *"Non-fat file"* ]]; then
      thin="$f.slipstream-thin"
      lipo "$f" -thin "$ARCH" -output "$thin"
      if [[ -x "$f" ]]; then chmod +x "$thin"; fi
      mv "$thin" "$f"
    fi
  fi
done < <(find "$RUNTIME" -type f ! -name '*.slipstream-thin' -print0)
# Do not leave links to optional payloads excluded for this architecture.
while IFS= read -r -d '' f; do
  if [[ ! -e "$f" ]]; then rm -f "$f"; fi
done < <(find "$RUNTIME" -type l -print0)
# Check every payload Mach-O, not just the main executable.
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then lipo "$f" -verify_arch "$ARCH" >/dev/null; fi
done < <(find "$RUNTIME" -type f -print0)
OLLAMA="$RUNTIME/ollama"
if [[ ! -x "$OLLAMA" ]]; then OLLAMA="$RUNTIME/bin/ollama"; fi
test -x "$OLLAMA"
lipo "$OLLAMA" -verify_arch "$ARCH"
# Build a native resident Whisper worker, with embedded Metal shaders on arm64.
WHISPER_VERSION=v1.8.3
WHISPER_COMMIT=2eeeba56e9edd762b4b38467bab96c2517163158
git clone --depth 1 --branch "$WHISPER_VERSION" https://github.com/ggml-org/whisper.cpp.git .runtime/whisper
# Tags are mutable; verify the archive resolves to the reviewed commit.
test "$(git -C .runtime/whisper rev-parse HEAD)" = "$WHISPER_COMMIT"
cp scripts/whisper-stream.cpp .runtime/whisper/
cat >>.runtime/whisper/CMakeLists.txt <<'CMAKE'

add_executable(slipstream-whisper whisper-stream.cpp)
target_link_libraries(slipstream-whisper PRIVATE whisper)
target_compile_features(slipstream-whisper PRIVATE cxx_std_17)
CMAKE
METAL=OFF
NATIVE=OFF
if [[ "$ARCH" == arm64 ]]; then METAL=ON; NATIVE=ON; fi
cmake -S .runtime/whisper -B .runtime/whisper-build -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE="$NATIVE" -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DGGML_METAL="$METAL" -DGGML_METAL_EMBED_LIBRARY=ON
cmake --build .runtime/whisper-build --config Release --target slipstream-whisper -j 4
# Whisper scans its executable directory and cwd for GGML plugins before parsing --help.
# Keep it separate from Ollama, which bundles a different GGML version.
cp .runtime/whisper-build/bin/slipstream-whisper "$WHISPER_RUNTIME/"
lipo "$WHISPER_RUNTIME/slipstream-whisper" -verify_arch "$ARCH"
mkdir -p "$APP_RESOURCES/Licenses"
cp .runtime/whisper/LICENSE "$APP_RESOURCES/Licenses/whisper.cpp.txt"
curl --fail --location --retry 3 "https://raw.githubusercontent.com/ollama/ollama/$OLLAMA_VERSION/LICENSE" -o "$APP_RESOURCES/Licenses/ollama.txt"
cp LICENSE "$APP_RESOURCES/Licenses/Slipstream.txt"
cp Resources/Freefall-LICENSE.txt "$APP_RESOURCES/Licenses/Freefall.txt"
swift scripts/icon.swift "$OUT"
iconutil -c icns "$OUT/Slipstream.iconset" -o "$APP_RESOURCES/Slipstream.icns"
sign_code() {
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$1"
  elif [[ "$1" == "$APP" ]]; then
    if [[ "$DEVELOPER_ID" == 1 ]]; then
      codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" \
        --entitlements Resources/Slipstream.entitlements "$APP"
    else
      # Self-signed local identity: stable permissions across rebuilds, no timestamp.
      codesign --force --timestamp=none --options runtime --sign "$SIGN_IDENTITY" \
        --entitlements Resources/Slipstream.entitlements "$APP"
    fi
  else
    if [[ "$DEVELOPER_ID" == 1 ]]; then
      codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" "$1"
    else
      codesign --force --timestamp=none --options runtime --sign "$SIGN_IDENTITY" "$1"
    fi
  fi
}
# Sign the staged payloads before archiving them; the app itself is signed below.
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then sign_code "$f"; fi
done < <(find "$RUNTIME" -type f -print0)
while IFS= read -r -d '' framework; do
  sign_code "$framework"
done < <(find "$RUNTIME" -depth -type d -name '*.framework' -print0)
sign_code "$WHISPER_RUNTIME/slipstream-whisper"
notarize_runtime() {
  local source="$1" archive=".runtime/$2-notary.zip"
  rm -f "$archive"
  # notarytool accepts a ZIP container for standalone signed executables.
  ditto -c -k --keepParent "$source" "$archive"
  xcrun notarytool submit "$archive" --keychain-profile "$NOTARY_PROFILE" --wait
  rm -f "$archive"
}
if [[ -n "$NOTARY_PROFILE" && "$BUNDLE_RUNTIMES" == 0 ]]; then
  # Bare Mach-O files cannot be stapled. Their tickets are available online for
  # the network-required first run; installed runtimes work offline afterward.
  notarize_runtime "$RUNTIME" ollama
  notarize_runtime "$WHISPER_RUNTIME" whisper
fi
# Publish immutable, per-architecture runtime archives outside the DMG.
OLLAMA_ARCHIVE="Slipstream-runtime-ollama-$REVISION-$ARCH.tar.gz"
WHISPER_ARCHIVE="Slipstream-runtime-whisper-$REVISION-$ARCH.tar.gz"
tar -czf "$OUT/$OLLAMA_ARCHIVE" -C "$RUNTIME" .
tar -czf "$OUT/$WHISPER_ARCHIVE" -C "$WHISPER_ROOT" .
tar -tzf "$OUT/$OLLAMA_ARCHIVE" | grep -E '^(\./)?(ollama|bin/ollama)$' >/dev/null
tar -tzf "$OUT/$WHISPER_ARCHIVE" | grep -E '^(\./)?whisper/slipstream-whisper$' >/dev/null
OLLAMA_ARCHIVE_SHA="$(shasum -a 256 "$OUT/$OLLAMA_ARCHIVE" | awk '{print $1}')"
WHISPER_ARCHIVE_SHA="$(shasum -a 256 "$OUT/$WHISPER_ARCHIVE" | awk '{print $1}')"
OLLAMA_ARCHIVE_SIZE="$(size_of "$OUT/$OLLAMA_ARCHIVE")"
WHISPER_ARCHIVE_SIZE="$(size_of "$OUT/$WHISPER_ARCHIVE")"
cat > "$APP_RESOURCES/RuntimeManifest.json" <<JSON
[{"component":"ollama","archive":"$OLLAMA_ARCHIVE","url":"$RUNTIME_BASE/$OLLAMA_ARCHIVE","sha256":"$OLLAMA_ARCHIVE_SHA","size":$OLLAMA_ARCHIVE_SIZE,"architecture":"$ARCH"},{"component":"whisper","archive":"$WHISPER_ARCHIVE","url":"$RUNTIME_BASE/$WHISPER_ARCHIVE","sha256":"$WHISPER_ARCHIVE_SHA","size":$WHISPER_ARCHIVE_SIZE,"architecture":"$ARCH"}]
JSON
(cd "$OUT" && shasum -a 256 "$OLLAMA_ARCHIVE" > "$OLLAMA_ARCHIVE.sha256")
(cd "$OUT" && shasum -a 256 "$WHISPER_ARCHIVE" > "$WHISPER_ARCHIVE.sha256")
if [[ "$BUNDLE_RUNTIMES" == 1 ]]; then
  # Backwards-compatible local builds remain runnable without a release upload.
  mkdir -p "$APP_RESOURCES/Runtime/whisper"
  (cd "$RUNTIME" && tar -cf - .) | (cd "$APP_RESOURCES/Runtime" && tar -xf -)
  cp "$WHISPER_RUNTIME/slipstream-whisper" "$APP_RESOURCES/Runtime/whisper/"
fi
sign_code "$APP"
codesign --verify --deep --strict "$APP"
lipo "$APP/Contents/MacOS/Slipstream" -verify_arch "$ARCH"
"$OLLAMA" --version
# Never ship a speech runtime that cannot start. Preserve diagnostics on failure.
(cd "$WHISPER_RUNTIME" && /usr/bin/env -u GGML_BACKEND_PATH ./slipstream-whisper --help)
# Smoke-test the staged local server without downloading a model in CI.
PORT=39871
OLLAMA_HOST="127.0.0.1:$PORT" OLLAMA_NO_CLOUD=1 OLLAMA_MODELS="$PWD/.runtime/smoke-models" "$OLLAMA" serve >.runtime/ollama.log 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT
for i in {1..30}; do
  if curl --silent --fail "http://127.0.0.1:$PORT/api/version" >.runtime/version.json; then break; fi
  sleep 1
done
if [[ ! -s .runtime/version.json ]] || ! kill -0 "$PID" 2>/dev/null; then
  cat .runtime/ollama.log >&2
  exit 1
fi
kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
trap - EXIT
STAGE="$OUT/dmg-stage"; mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Slipstream.app"
ln -s /Applications "$STAGE/Applications"
FILE="Slipstream-$REVISION-macos-$ARCH"
DMG="$OUT/$FILE.dmg"
# DiskImages can briefly retain the device after staging. Retry only the transient failure.
for attempt in 1 2 3; do
  if hdiutil create -volname "Slipstream $REVISION" -srcfolder "$STAGE" -format UDZO -ov "$DMG" >.runtime/hdiutil.log 2>&1; then
    cat .runtime/hdiutil.log
    break
  fi
  cat .runtime/hdiutil.log >&2
  if [[ "$attempt" == 3 ]] || ! grep -qi "resource busy" .runtime/hdiutil.log; then
    exit 1
  fi
  rm -f "$DMG"
  sleep "$((attempt * 5))"
done
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  if [[ "$DEVELOPER_ID" == 1 ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  else
    codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$DMG"
  fi
  codesign --verify --strict "$DMG"
fi
if [[ -n "$NOTARY_PROFILE" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
  spctl --assess --type execute --verbose=2 "$APP"
fi
hdiutil verify "$DMG"
test "$(plutil -extract SlipstreamRevision raw "$STAGE/Slipstream.app/Contents/Info.plist")" = "$REVISION"
(cd "$OUT" && shasum -a 256 "$FILE.dmg" > "$FILE.sha256")
