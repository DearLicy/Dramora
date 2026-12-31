#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 1 ]]; then
  echo "用法：$0 <ipa 文件>" >&2
  exit 2
fi
IPA="$1"
[[ -f "$IPA" ]] || { echo "找不到 IPA：$IPA" >&2; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$ROOT/.tmp"
TMP="$(mktemp -d "$ROOT/.tmp/ipa-verify.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
unzip -q "$IPA" -d "$TMP"

APP_INFO="$TMP/Payload/Runner.app/Info.plist"
WIDGET_INFO="$TMP/Payload/Runner.app/PlugIns/GuomuWidget.appex/Info.plist"
[[ -f "$APP_INFO" ]] || { echo "IPA 缺少主 App Info.plist" >&2; exit 1; }
[[ -f "$WIDGET_INFO" ]] || { echo "IPA 缺少 GuomuWidget Info.plist" >&2; exit 1; }

APP_MIN_OS="$(plutil -extract MinimumOSVersion raw -o - "$APP_INFO")"
WIDGET_MIN_OS="$(plutil -extract MinimumOSVersion raw -o - "$WIDGET_INFO")"
[[ "$APP_MIN_OS" == "14.0" && "$WIDGET_MIN_OS" == "14.0" ]] || {
  echo "最低系统版本异常：App=$APP_MIN_OS Widget=$WIDGET_MIN_OS" >&2
  exit 1
}

APP_NAME="$(plutil -extract CFBundleName raw -o - "$APP_INFO")"
WIDGET_NAME="$(plutil -extract CFBundleName raw -o - "$WIDGET_INFO")"
[[ -n "$APP_NAME" && -n "$WIDGET_NAME" ]] || {
  echo "CFBundleName 为空：App=$APP_NAME Widget=$WIDGET_NAME" >&2
  exit 1
}

echo "IPA 结构校验通过：最低 iOS 14.0，Widget 与主 App 名称完整。"
