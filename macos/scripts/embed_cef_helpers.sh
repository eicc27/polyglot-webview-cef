#!/usr/bin/env bash
# Modified by Polyglot Contributors (2026) from hlwhl/webview_cef (Apache-2.0):
# framework quoting and SwiftPM helper embedding fixes.
#
# Embed the CEF helper sub-process apps into the host application bundle, so CEF
# runs multi-process on macOS. Invoked as a build phase of the host app's Runner
# target (installed via the Podfile post_install hook in macos/embed_cef_helpers.rb).
#
# It clones the prebuilt helper executable (macos/third/cef/cef_helper, produced
# by download_cef.sh) into the five CEF-named ".app" bundles inside the host
# app's Frameworks dir, writes a minimal Info.plist for each, and code-signs them.
#
# If the prebuilt helper is missing, it does nothing — the plugin then falls back
# to single-process at runtime, so the build still succeeds.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_MACOS="${WEBVIEW_CEF_MACOS_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
CEF_FW_SRC="${PLUGIN_MACOS}/third/cef/Chromium Embedded Framework.framework"
HELPER_BIN="${PLUGIN_MACOS}/third/cef/cef_helper"
ENT="${PLUGIN_MACOS}/helper/Helper.entitlements"
VERSION_FILE="${PLUGIN_MACOS}/third/cef/version.txt"

BASE="${EXECUTABLE_NAME} Helper"
DEST="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
mkdir -p "${DEST}"

# Embed Chromium Embedded Framework.framework (needed when built via Swift
# Package Manager without CocoaPods' [CP] Embed Pods Frameworks phase).
# Stamp lives in DERIVED_FILE_DIR (outside the .app bundle) so incremental
# builds avoid re-copying and re-signing the ~280 MB framework on every run.
CEF_FW_DST="${DEST}/Chromium Embedded Framework.framework"
if [ -d "${CEF_FW_SRC}" ]; then
  STAMP_DIR="${DERIVED_FILE_DIR:-${TMPDIR:-/tmp}}"
  mkdir -p "${STAMP_DIR}"
  FW_STAMP="${STAMP_DIR}/webview_cef_framework.stamp"
  WANT_FW_STAMP="$(cat "${VERSION_FILE}" 2>/dev/null || echo unknown)|${IDENTITY}|${CEF_FW_SRC}"
  if [ -e "${CEF_FW_DST}/Versions/Current/Chromium Embedded Framework" ] \
     && [ -f "${FW_STAMP}" ] \
     && [ "$(cat "${FW_STAMP}" 2>/dev/null)" = "${WANT_FW_STAMP}" ]; then
    echo "Chromium Embedded Framework.framework already embedded and signed"
  else
    rsync -a --delete "${CEF_FW_SRC}/" "${CEF_FW_DST}/"
    /usr/bin/codesign --force --deep --sign "${IDENTITY}" --timestamp=none "${CEF_FW_DST}"
    printf '%s' "${WANT_FW_STAMP}" > "${FW_STAMP}"
    echo "embedded Chromium Embedded Framework.framework"
  fi
fi

if [ ! -f "${HELPER_BIN}" ]; then
  echo "warning: webview_cef helper not found at ${HELPER_BIN}; skipping helper embed (CEF will run single-process)."
  exit 0
fi

# The helper is prepared by download_cef.sh for the architectures selected with
# WEBVIEW_CEF_MACOS_ARCH. If the app is being built for an architecture the
# helper does not contain, the bundles would embed fine and then fail to launch
# at runtime on that architecture, so fail the build with an actionable message.
if [ -n "${ARCHS:-}" ]; then
  helper_archs="$(lipo -archs "${HELPER_BIN}" 2>/dev/null || echo "")"
  for arch in ${ARCHS}; do
    case " ${helper_archs} " in
      *" ${arch} "*) ;;
      *)
        echo "error: webview_cef helper has no ${arch} slice (has: ${helper_archs:-none}) while building for '${ARCHS}'." >&2
        echo "note: re-run download_cef.sh with WEBVIEW_CEF_MACOS_ARCH=universal to prepare a universal CEF." >&2
        exit 1
        ;;
    esac
  done
fi

# "<name suffix>:<bundle-id suffix>" — see CEF_HELPER_APP_SUFFIXES.
for spec in ":" " (GPU):.gpu" " (Plugin):.plugin" " (Renderer):.renderer" " (Alerts):.alerts"; do
  suffix="${spec%%:*}"
  idsuffix="${spec##*:}"
  name="${BASE}${suffix}"
  app="${DEST}/${name}.app"

  rm -rf "${app}"
  mkdir -p "${app}/Contents/MacOS"
  cp "${HELPER_BIN}" "${app}/Contents/MacOS/${name}"

  cat > "${app}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleDisplayName</key><string>${name}</string>
	<key>CFBundleExecutable</key><string>${name}</string>
	<key>CFBundleIdentifier</key><string>${PRODUCT_BUNDLE_IDENTIFIER}.helper${idsuffix}</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>${name}</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1.0</string>
	<key>LSMinimumSystemVersion</key><string>12.0</string>
	<key>LSUIElement</key><true/>
	<key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST

  if [ -f "${ENT}" ]; then
    /usr/bin/codesign --force --sign "${IDENTITY}" --entitlements "${ENT}" --timestamp=none "${app}"
  else
    /usr/bin/codesign --force --sign "${IDENTITY}" --timestamp=none "${app}"
  fi
  echo "embedded ${name}.app"
done
