#!/bin/bash
# Snapmark 설치 스크립트. 압축을 푼 폴더에서 실행한다: ./install.sh
# 기본은 ~/Applications 에 설치한다(관리자 권한 불필요). /Applications 에 두려면: ./install.sh --system
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/Snapmark.app"
DEST_DIR="$HOME/Applications"
for arg in "$@"; do
  case "$arg" in
    --system) DEST_DIR="/Applications" ;;
    *.app) SRC="$arg" ;;
  esac
done

if [[ ! -d "$SRC" ]]; then
  echo "Snapmark.app 을 찾지 못했습니다: $SRC" >&2
  exit 1
fi

mkdir -p "$DEST_DIR"
DEST="$DEST_DIR/Snapmark.app"
if pgrep -x Snapmark >/dev/null; then
  echo "실행 중인 Snapmark 에 종료를 요청합니다(저장하지 않은 주석이 있으면 앱이 물어봅니다)"
  osascript -e 'tell application id "com.zemyblue.snapmark" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do pgrep -x Snapmark >/dev/null || break; sleep 1; done
  if pgrep -x Snapmark >/dev/null; then
    echo "Snapmark 가 아직 실행 중입니다. 작업을 저장하고 앱을 종료한 뒤 다시 실행하세요." >&2
    exit 1
  fi
fi
rm -rf "$DEST"
ditto "$SRC" "$DEST"

# 인터넷·메신저로 받은 파일에 붙는 격리 표시를 지운다(개발자 서명이 없는 개인용 앱이라 필요).
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

echo "설치됨: $DEST"
echo "처음 캡처할 때 '화면 기록' 권한을 물으면 허용한 뒤 앱을 다시 켜세요."
echo "  (시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 기록 > Snapmark)"
open "$DEST"
