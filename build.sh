#!/bin/bash
# Builds Headroom.app from the Swift sources with Apple's command-line tools (no Xcode project needed).
#
#   bash build.sh            build into ./build
#   bash build.sh --run      build, then quit the running copy and open the new one
#   bash build.sh --install  build, copy to /Applications and open it
#   bash build.sh --release  universal (Apple silicon + Intel) build, signed with Developer ID,
#                            notarized by Apple and zipped into ./dist
#
# Signing is your own. Copy release.env.example to release.env (it is not committed) and set:
#   SIGN_IDENTITY   a certificate name from `security find-identity -v -p codesigning`, such as
#                   "Developer ID Application: Your Name (TEAMID)". Leave it empty for an ad hoc
#                   signature, which runs only on the Mac that built it.
#   NOTARY_PROFILE  a notarytool keychain profile, made once with `xcrun notarytool store-credentials`.
#                   Needed only for --release.
# Values in the environment win over release.env.
set -euo pipefail
cd "$(dirname "$0")"
exec > >(tee build.log) 2>&1

APP_NAME="Headroom"
MIN_MACOS="13.0"
APP="build/${APP_NAME}.app"
MODE="${1:-}"

case "$MODE" in
  ""|--run|--install|--release) ;;
  *) echo "Unknown option: $MODE (use --run, --install or --release)"; exit 1 ;;
esac

# Signing settings: environment first, then release.env.
ENV_IDENTITY="${SIGN_IDENTITY-__unset__}"
ENV_PROFILE="${NOTARY_PROFILE-__unset__}"
if [ -f release.env ]; then
  # shellcheck disable=SC1091
  source release.env
fi
if [ "$ENV_IDENTITY" != "__unset__" ]; then SIGN_IDENTITY="$ENV_IDENTITY"; fi
if [ "$ENV_PROFILE" != "__unset__" ]; then NOTARY_PROFILE="$ENV_PROFILE"; fi
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "The Swift compiler isn't installed. Install Apple's command-line tools, then run this again:"
  echo "  xcode-select --install"
  exit 1
fi

if [ -n "$SIGN_IDENTITY" ]; then
  IDENTITIES="$(security find-identity -v -p codesigning || true)"
  if ! grep -qF "$SIGN_IDENTITY" <<< "$IDENTITIES"; then
    echo "No signing certificate matching \"$SIGN_IDENTITY\" in your keychain. Installed:"
    echo "$IDENTITIES"
    exit 1
  fi
fi

ARCHS="$(uname -m)"
if [ "$MODE" = "--release" ]; then
  case "$SIGN_IDENTITY" in
    "Developer ID Application"*) ;;
    *) echo "--release needs SIGN_IDENTITY set to a \"Developer ID Application\" certificate."; exit 1 ;;
  esac
  if [ -z "$NOTARY_PROFILE" ]; then
    echo "--release needs NOTARY_PROFILE. Make one with:"
    echo "  xcrun notarytool store-credentials headroom-notary --apple-id <Apple ID> --team-id <team ID>"
    exit 1
  fi
  ARCHS="arm64 x86_64"
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

SLICES=()
for ARCH in $ARCHS; do
  echo "Compiling for ${ARCH} (macOS ${MIN_MACOS} or later)..."
  xcrun swiftc \
    -swift-version 5 \
    -O \
    -parse-as-library \
    -sdk "$SDK" \
    -target "${ARCH}-apple-macos${MIN_MACOS}" \
    -o "build/obj/${APP_NAME}-${ARCH}" \
    Sources/*.swift
  SLICES+=("build/obj/${APP_NAME}-${ARCH}")
done
if [ "${#SLICES[@]}" -gt 1 ]; then
  lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/$APP_NAME"
else
  cp "${SLICES[0]}" "$APP/Contents/MacOS/$APP_NAME"
fi

cp -X Resources/Info.plist "$APP/Contents/Info.plist"
cp -X Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Clear download flags and Finder metadata, which codesign refuses.
xattr -cr "$APP"
if [ -n "$SIGN_IDENTITY" ]; then
  echo "Signing with \"$SIGN_IDENTITY\"..."
  # Hardened runtime always, so local builds behave like releases. Notarization also needs a secure timestamp.
  TIMESTAMP="--timestamp=none"
  if [ "$MODE" = "--release" ]; then TIMESTAMP="--timestamp"; fi
  codesign --force --options runtime "$TIMESTAMP" --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --strict --verbose=2 "$APP"
else
  echo "Signing ad hoc: runs on this Mac only. Set SIGN_IDENTITY in release.env to use your certificate."
  codesign --force --sign - "$APP"
fi
echo "Built: $(pwd)/$APP"

case "$MODE" in
  --run)
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
    sleep 1
    open "$APP"
    echo "Opened: $APP"
    ;;
  --install)
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP" /Applications/
    echo "Installed: /Applications/${APP_NAME}.app"
    open "/Applications/${APP_NAME}.app"
    ;;
  --release)
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
    ZIP="dist/${APP_NAME}-${VERSION}.zip"
    mkdir -p dist
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "Submitting to Apple's notary service (profile $NOTARY_PROFILE)..."
    RESULT="$(xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
    echo "$RESULT"
    if ! grep -q "status: Accepted" <<< "$RESULT"; then
      echo "Notarization failed. See: xcrun notarytool log <submission id> --keychain-profile $NOTARY_PROFILE"
      exit 1
    fi
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "Release: $(pwd)/$ZIP"
    ;;
esac
