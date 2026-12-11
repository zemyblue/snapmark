#!/bin/bash
# Snapmark.app 을 만들고 다른 맥에 옮길 압축 파일을 만든다.
# 사용: scripts/build-app.sh [--install]   (--install 이면 ~/Applications 에도 복사)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
APP_NAME="Snapmark"
BUNDLE_ID="com.zemyblue.snapmark"
VERSION="0.2.1"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"

echo "▶ 유니버설(애플 실리콘 + 인텔) 릴리스 빌드"
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "유니버설 빌드에는 Xcode 가 필요합니다(Command Line Tools 만으로는 안 됨)." >&2
  exit 1
fi
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$APP_NAME"
lipo -info "$BIN"

echo "▶ 앱 묶음 만들기"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"

echo "▶ 아이콘 만들기"
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
ICONSET="$ICON_TMP/$APP_NAME.iconset"
mkdir -p "$ICONSET"
"$BIN" --make-icon "$ICONSET/icon_512x512@2x.png" 1024
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/$APP_NAME.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleDevelopmentRegion</key><string>ko</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>개인용 화면 캡처·주석 도구</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Image</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array><string>public.image</string><string>com.adobe.pdf</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

echo "▶ 임시 서명(ad-hoc)"
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP"
codesign --verify --verbose=2 "$APP"

echo "▶ 다른 맥 설치용 압축 파일"
cp "$ROOT/scripts/install.sh" "$DIST/install.sh"
chmod +x "$DIST/install.sh"
ZIP="$DIST/$APP_NAME-$VERSION.zip"
rm -f "$ZIP"
(cd "$DIST" && rm -rf pkg && mkdir pkg && cp -R "$APP_NAME.app" install.sh pkg/ && \
  ditto -c -k --norsrc pkg "$ZIP" && rm -rf pkg)
echo "압축 파일: $ZIP"

if [[ "${1:-}" == "--install" ]]; then
  "$DIST/install.sh" "$APP"
fi
echo "✅ 완료: $APP"
