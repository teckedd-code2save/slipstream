#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="$(uname -m)"
OUT="$PWD/dist"
APP="$OUT/Slipstream.app"
RUNTIME="$APP/Contents/Resources/Runtime"
WHISPER_RUNTIME="$RUNTIME/whisper"
SIGN_IDENTITY="${SLIPSTREAM_SIGN_IDENTITY:--}"
NOTARY_PROFILE="${SLIPSTREAM_NOTARY_PROFILE:-}"
DEVELOPER_ID=0
if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then DEVELOPER_ID=1; fi
if [[ -n "$NOTARY_PROFILE" && "$DEVELOPER_ID" != 1 ]]; then
  echo "Notarization requires a Developer ID Application identity." >&2
  exit 1
fi
# Keep repeat builds independent of earlier downloads and signatures.
rm -rf "$APP" "$OUT/dmg-stage" "$OUT/Slipstream.iconset" .runtime/whisper .runtime/whisper-build
mkdir -p "$APP/Contents/MacOS" "$RUNTIME" "$WHISPER_RUNTIME" .runtime
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Slipstream"
cp "$BIN" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
REVISION="${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo local)}"
REVISION="${REVISION:0:12}"
plutil -insert SlipstreamRevision -string "$REVISION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "${GITHUB_RUN_NUMBER:-2}" "$APP/Contents/Info.plist"
# Pinned official runtime asset; do not silently accept a different binary.
OLLAMA_VERSION=v0.40.10
OLLAMA_SHA=ac4f4d012a6d156718eef9aa8f2c7dd7e1f5c47362faf84d3eed412d805f2e2b
curl --fail --location --retry 3 -o .runtime/ollama.tgz "https://github.com/ollama/ollama/releases/download/$OLLAMA_VERSION/ollama-darwin.tgz"
echo "$OLLAMA_SHA  .runtime/ollama.tgz" | shasum -a 256 -c -
tar -xzf .runtime/ollama.tgz -C "$RUNTIME"
OLLAMA="$(find "$RUNTIME" -type f -name ollama | head -n1)"
test -n "$OLLAMA"
if [[ "$OLLAMA" != "$RUNTIME/ollama" && "$OLLAMA" != "$RUNTIME/bin/ollama" ]]; then
  echo "Unexpected Ollama archive layout: $OLLAMA"; exit 1
fi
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
mkdir -p "$APP/Contents/Resources/Licenses"
cp .runtime/whisper/LICENSE "$APP/Contents/Resources/Licenses/whisper.cpp.txt"
curl --fail --location --retry 3 "https://raw.githubusercontent.com/ollama/ollama/$OLLAMA_VERSION/LICENSE" -o "$APP/Contents/Resources/Licenses/ollama.txt"
cp LICENSE "$APP/Contents/Resources/Licenses/Slipstream.txt"
cp Resources/Freefall-LICENSE.txt "$APP/Contents/Resources/Licenses/Freefall.txt"
swift scripts/icon.swift "$OUT"
iconutil -c icns "$OUT/Slipstream.iconset" -o "$APP/Contents/Resources/Slipstream.icns"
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
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then sign_code "$f"; fi
done < <(find "$RUNTIME" -type f -print0)
while IFS= read -r -d '' framework; do
  sign_code "$framework"
done < <(find "$RUNTIME" -depth -type d -name '*.framework' -print0)
sign_code "$APP"
codesign --verify --deep --strict "$APP"
lipo "$APP/Contents/MacOS/Slipstream" -verify_arch "$ARCH"
"$OLLAMA" --version
# Never ship a speech runtime that cannot start. Preserve diagnostics on failure.
(cd "$WHISPER_RUNTIME" && /usr/bin/env -u GGML_BACKEND_PATH ./slipstream-whisper --help)
# Smoke-test the bundled local server without downloading a model in CI.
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
