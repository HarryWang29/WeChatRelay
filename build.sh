#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$ROOT_DIR/Sources"
RES_DIR="$ROOT_DIR/Resources"
BUILD_DIR="$ROOT_DIR/build"
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
UNIVERSAL="${UNIVERSAL:-0}"
SKIP_INSTALL="${SKIP_INSTALL:-0}"
APP_VERSION="${VERSION:-1.0.0}"
APP_VERSION="${APP_VERSION#v}"
MIN_MACOS="13.0"

APP_NAME="WeChatRelay.app"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
BUNDLE_ID="com.wechatrelay.app"
HANDOFF_UTI="com.wechatrelay.handoff"
SDK_PATH="$(xcrun --show-sdk-path)"

MODULE_CACHE="${TMPDIR:-/tmp}/wechatrelay-module-cache"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$MODULE_CACHE" "$RES_DIR"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE"

compile_binary() {
  local OUTPUT="$1"
  shift
  if [[ "$UNIVERSAL" == "1" ]]; then
    local ARM_OUT="${OUTPUT}.arm64"
    local X86_OUT="${OUTPUT}.x86_64"
    swiftc -O -sdk "$SDK_PATH" -target "arm64-apple-macos${MIN_MACOS}" -module-cache-path "$MODULE_CACHE" "$@" -o "$ARM_OUT"
    swiftc -O -sdk "$SDK_PATH" -target "x86_64-apple-macos${MIN_MACOS}" -module-cache-path "$MODULE_CACHE" "$@" -o "$X86_OUT"
    lipo -create -output "$OUTPUT" "$ARM_OUT" "$X86_OUT"
    rm -f "$ARM_OUT" "$X86_OUT"
  else
    swiftc -O -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE" "$@" -o "$OUTPUT"
  fi
}

echo "==> 1. Generating app & extension icons..."
swiftc -O -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE" "$SRC_DIR/IconGenerator.swift" -framework AppKit -o "$BUILD_DIR/icon_gen"
"$BUILD_DIR/icon_gen" "$RES_DIR"

echo "==> 2. Building WeChatRelay host binary (version ${APP_VERSION}, universal=${UNIVERSAL})..."
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/PlugIns"
compile_binary "$APP_BUNDLE/Contents/MacOS/WeChatRelay" \
  -parse-as-library \
  "$SRC_DIR/ChatProcessor.swift" \
  "$SRC_DIR/PDFRenderer.swift" \
  "$SRC_DIR/HUDToast.swift" \
  "$SRC_DIR/MainApp.swift" \
  -framework AppKit \
  -framework Foundation \
  -framework WebKit

cp "$RES_DIR/HostIcon.icns" "$APP_BUNDLE/Contents/Resources/HostIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>WeChatRelay</string>
    <key>CFBundleExecutable</key>
    <string>WeChatRelay</string>
    <key>CFBundleIconFile</key>
    <string>HostIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>WeChatRelay</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>${BUNDLE_ID}</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>wechatrelay</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>WeChatRelay Handoff Package</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>LSTypeIsPackage</key>
            <true/>
            <key>LSItemContentTypes</key>
            <array>
                <string>${HANDOFF_UTI}</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>${HANDOFF_UTI}</string>
            <key>UTTypeDescription</key>
            <string>WeChatRelay Handoff Package</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>com.apple.package</string>
                <string>public.directory</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>wechatrelay</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

cat > "$BUILD_DIR/ShareExtension.entitlements" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <key>com.apple.security.files.user-selected.read-only</key>
    <true/>
</dict>
</plist>
ENT

build_extension() {
  local EXT_NAME="$1"
  local EXT_BUNDLE_ID="$2"
  local DISPLAY_NAME="$3"
  local ICON_NAME="$4"
  local MODE="$5"

  echo "==> Building Share Extension: $EXT_NAME ($DISPLAY_NAME)..."
  local EXT_DIR="$APP_BUNDLE/Contents/PlugIns/$EXT_NAME.appex"
  mkdir -p "$EXT_DIR/Contents/MacOS" "$EXT_DIR/Contents/Resources"

  compile_binary "$EXT_DIR/Contents/MacOS/$EXT_NAME" \
    -parse-as-library \
    -application-extension \
    -Xlinker -e -Xlinker _NSExtensionMain \
    "$SRC_DIR/ShareExtension.swift" \
    -framework AppKit \
    -framework Foundation \
    -framework UniformTypeIdentifiers

  cp "$RES_DIR/$ICON_NAME.icns" "$EXT_DIR/Contents/Resources/$ICON_NAME.icns"

  cat > "$EXT_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXT_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>${ICON_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${EXT_BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>WeChatRelayMode</key>
    <string>${MODE}</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>NSExtensionActivationRule</key>
            <dict>
                <key>NSExtensionActivationSupportsAttachmentsWithMaxCount</key>
                <integer>100</integer>
                <key>NSExtensionActivationSupportsFileWithMaxCount</key>
                <integer>100</integer>
                <key>NSExtensionActivationSupportsImageWithMaxCount</key>
                <integer>100</integer>
                <key>NSExtensionActivationSupportsText</key>
                <true/>
                <key>NSExtensionActivationSupportsWebURLWithMaxCount</key>
                <integer>20</integer>
            </dict>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.share-services</string>
        <key>NSExtensionPrincipalClass</key>
        <string>ShareViewController</string>
    </dict>
</dict>
</plist>
PLIST

  codesign --force --sign "$SIGN_IDENTITY" --entitlements "$BUILD_DIR/ShareExtension.entitlements" --options runtime "$EXT_DIR"
}

build_extension "WeChatToPDF" "${BUNDLE_ID}.ToPDF" "聊天记录转 PDF" "PDFIcon" "pdf"
build_extension "WeChatToAI"  "${BUNDLE_ID}.ToAI"  "聊天记录发给 AI" "AIIcon"  "ai"

echo "==> 3. Signing host app..."
codesign --force --sign "$SIGN_IDENTITY" --options runtime "$APP_BUNDLE"

if [[ "$SKIP_INSTALL" == "1" ]]; then
  echo "==> Done! Built at: $APP_BUNDLE"
else
  echo "==> 4. Installing to $INSTALL_DIR/$APP_NAME..."
  mkdir -p "$INSTALL_DIR"
  rm -rf "$INSTALL_DIR/$APP_NAME"
  cp -R "$APP_BUNDLE" "$INSTALL_DIR/$APP_NAME"
  echo "==> Done! Installed at: $INSTALL_DIR/$APP_NAME"
fi
