#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/opt/homebrew/bin:$PATH"

MAKE_DMG=0
OUT_DIR="$ROOT/dist"
VERSION_LABEL=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dmg)
      MAKE_DMG=1
      shift
      if [[ $# -gt 0 && "$1" != --* ]]; then
        OUT_DIR="$1"
        shift
      fi
      if [[ $# -gt 0 && "$1" != --* ]]; then
        VERSION_LABEL="$1"
        shift
      fi
      ;;
    --out)
      OUT_DIR="$2"
      shift 2
      ;;
    --version)
      VERSION_LABEL="$2"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done

if [[ -z "$VERSION_LABEL" ]]; then
  VERSION_LABEL="$(awk '/^version:/{print $2; exit}' "$ROOT/pubspec.yaml" | cut -d+ -f1)"
  VERSION_LABEL="${VERSION_LABEL:-1.0.0}"
fi
VERSION_LABEL="${VERSION_LABEL#v}"

echo "==> [1/3] Building Rust idj_core (release)..."
(cd "$ROOT/rust" && cargo build --locked --release)

echo "==> [2/3] Staging libidj_core.dylib for macOS..."
mkdir -p "$ROOT/macos/Frameworks"
cp "$ROOT/rust/target/release/libidj_core.dylib" "$ROOT/macos/Frameworks/libidj_core.dylib"

echo "==> [3/3] Building Flutter macOS desktop app..."
(cd "$ROOT" && flutter pub get && flutter build macos --release)

APP_BUNDLE="$ROOT/build/macos/Build/Products/Release/iduanju_desktop.app"
if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "ERROR: Expected app bundle not found at $APP_BUNDLE" >&2
  exit 1
fi

mkdir -p "$APP_BUNDLE/Contents/Frameworks"
cp "$ROOT/rust/target/release/libidj_core.dylib" "$APP_BUNDLE/Contents/Frameworks/libidj_core.dylib"
install_name_tool -id "@rpath/libidj_core.dylib" "$APP_BUNDLE/Contents/Frameworks/libidj_core.dylib" || true
codesign --force --sign - "$APP_BUNDLE/Contents/Frameworks/libidj_core.dylib" || true
codesign --force --deep --sign - "$APP_BUNDLE" || true
echo "==> Built macOS bundle cleanly: $APP_BUNDLE"

if [[ "$MAKE_DMG" -eq 1 ]]; then
  ARCH="$(uname -m)"
  mkdir -p "$OUT_DIR"
  STAGE_DIR="$(mktemp -d)"
  trap 'rm -rf "$STAGE_DIR"' EXIT

  # Present cleanly as `i短剧.app` inside the DMG with drag-to-Applications shortcut
  cp -R "$APP_BUNDLE" "$STAGE_DIR/i短剧.app"
  ln -s /Applications "$STAGE_DIR/Applications"

  DMG_NAME="iDuanJu-${VERSION_LABEL}-macos-${ARCH}.dmg"
  DMG_PATH="$OUT_DIR/$DMG_NAME"
  rm -f "$DMG_PATH"

  echo "==> [4/4] Creating compressed macOS DMG: $DMG_PATH ..."
  for attempt in 1 2 3; do
    if hdiutil create \
      -volname "i短剧 ${VERSION_LABEL}" \
      -srcfolder "$STAGE_DIR" \
      -ov \
      -format UDZO \
      "$DMG_PATH"; then
      break
    fi
    if [[ "$attempt" -eq 3 ]]; then
      echo "ERROR: hdiutil create failed after 3 attempts" >&2
      exit 1
    fi
    sleep $((attempt * 5))
  done

  (cd "$OUT_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")
  echo "==> Created DMG cleanly: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
fi
