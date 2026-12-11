#!/usr/bin/env bash
set -euo pipefail

APP="${INSTALL_DIR:-$HOME/Applications}/WeChatRelay.app"
BUNDLE_ID="com.wechatrelay.app"
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [[ ! -d "$APP" ]]; then
  echo "Error: $APP not found. Run ./build.sh first." >&2
  exit 1
fi

echo "==> Registering app with LaunchServices..."
"$LSREG" -f "$APP"

echo "==> Registering Share Extensions with PlugInKit..."
pluginkit -a "$APP/Contents/PlugIns/WeChatToPDF.appex"
pluginkit -a "$APP/Contents/PlugIns/WeChatToAI.appex"

echo "==> Enabling Share Extensions..."
pluginkit -e use -i "${BUNDLE_ID}.ToPDF"
pluginkit -e use -i "${BUNDLE_ID}.ToAI"

echo "==> Registered extensions:"
pluginkit -m -v -i "${BUNDLE_ID}.ToPDF" || true
pluginkit -m -v -i "${BUNDLE_ID}.ToAI" || true
