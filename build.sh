#!/bin/zsh
# Usage: ./build.sh [build|install|check|icon|release]
#   build    Build build/MeshMonitor.app (default)
#   install  Build, copy to ~/Applications and launch
#   check    Run the grouping checks and render panel previews into build/previews
#   icon     Regenerate Resources/AppIcon.icns from Tools/MakeIcon.swift
#   release  Build a universal app and zip it into build/MeshMonitor-<version>.zip
#   site     Regenerate the website and README images from the checks' renders (needs cwebp)
#
# Environment:
#   VERSION        Version string written into the app (default: from Info.plist)
#   SIGN_IDENTITY  Code signing identity (default: "-" for ad-hoc signing)
#   ARCHS          Architectures to build (default: host arch; release builds arm64 and x86_64)
set -euo pipefail
cd "$(dirname "$0")"

APP=build/MeshMonitor.app
MIN_MACOS=14.0
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
COMMAND="${1:-build}"

swift_flags=(-O -swift-version 5 -parse-as-library
  -framework CoreWLAN -framework CoreLocation -framework ServiceManagement)

build_app() {
  local archs=(${=ARCHS:-$(uname -m)})
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj
  cp Info.plist "$APP/Contents/Info.plist"
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  if [[ -n "${VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${VERSION}" "$APP/Contents/Info.plist"
  fi

  local slices=()
  for arch in $archs; do
    swiftc $swift_flags -target "${arch}-apple-macos${MIN_MACOS}" Sources/*.swift -o "build/obj/MeshMonitor-${arch}"
    slices+=("build/obj/MeshMonitor-${arch}")
  done
  lipo -create $slices -output "$APP/Contents/MacOS/MeshMonitor"

  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --entitlements MeshMonitor.entitlements "$APP"
  else
    local timestamp=(--timestamp=none)
    [[ "$SIGN_IDENTITY" == Developer\ ID* ]] && timestamp=(--timestamp)
    codesign --force --options runtime $timestamp --sign "$SIGN_IDENTITY" \
      --entitlements MeshMonitor.entitlements "$APP"
  fi
  codesign --verify --strict "$APP"
  echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/MeshMonitor"), signed with: ${SIGN_IDENTITY})"
}

case "$COMMAND" in
  build)
    build_app
    ;;
  install)
    build_app
    mkdir -p ~/Applications
    pkill -x MeshMonitor 2>/dev/null || true
    rm -rf ~/Applications/MeshMonitor.app
    ditto "$APP" ~/Applications/MeshMonitor.app
    open ~/Applications/MeshMonitor.app
    echo "Installed to ~/Applications/MeshMonitor.app"
    ;;
  check)
    mkdir -p build/previews
    swiftc -swift-version 5 -parse-as-library -D PREVIEW -target "$(uname -m)-apple-macos${MIN_MACOS}" \
      Sources/*.swift Checks/*.swift -o build/obj-checks
    ./build/obj-checks build/previews
    ;;
  icon)
    mkdir -p build/icon/AppIcon.iconset
    swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos${MIN_MACOS}" \
      Tools/MakeIcon.swift -o build/icon/make-icon
    ./build/icon/make-icon build/icon/icon-1024.png
    for size in 16 32 128 256 512; do
      sips -z $size $size build/icon/icon-1024.png --out "build/icon/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
      sips -z $((size * 2)) $((size * 2)) build/icon/icon-1024.png --out "build/icon/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    mkdir -p Resources
    iconutil -c icns build/icon/AppIcon.iconset -o Resources/AppIcon.icns
    echo "Wrote Resources/AppIcon.icns"
    ;;
  site)
    "$0" check >/dev/null
    [[ -f build/icon/icon-1024.png ]] || "$0" icon >/dev/null
    mkdir -p site/img docs
    cp build/previews/panel-light.png build/previews/panel-dark.png docs/
    sips -z 256 256 build/icon/icon-1024.png --out docs/icon.png >/dev/null
    for scheme in light dark; do
      cwebp -quiet -q 90 "build/previews/panel-${scheme}.png" -o "site/img/panel-${scheme}.webp"
    done
    sips -z 630 1200 build/previews/share.png --out build/share-1200.png >/dev/null
    sips -s format jpeg -s formatOptions 88 build/share-1200.png --out site/img/og.jpg >/dev/null
    sips -z 640 1280 build/previews/github-social.png --out docs/social-preview.png >/dev/null
    sips -z 192 192 build/icon/icon-1024.png --out build/icon-192.png >/dev/null
    cwebp -quiet -q 90 build/icon-192.png -o site/img/icon-192.webp
    sips -z 180 180 build/icon/icon-1024.png --out site/apple-touch-icon.png >/dev/null
    sips -z 32 32 build/icon/icon-1024.png --out site/favicon-32.png >/dev/null
    echo "Updated site/img and docs images"
    ;;
  release)
    ARCHS="arm64 x86_64" build_app
    version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
    zip="build/MeshMonitor-${version}.zip"
    rm -f "$zip"
    ditto -c -k --keepParent "$APP" "$zip"
    echo "Packaged $zip"
    ;;
  *)
    echo "Unknown command: $COMMAND" >&2
    exit 2
    ;;
esac
