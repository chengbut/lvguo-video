#!/usr/bin/env bash
# 绿果安卓 Release 自动同步。
#
# 版本号唯一来源：android-native/app/build.gradle.kts 的
# versionName / versionCode。升版只改那一处，本脚本自动读，
# 资产名与 Release tag 全动态；Release 不存在自动建，
# 存在就覆盖资产。发布逻辑全在本脚本，workflow 保持静态，
# 以后改发布方式只改本文件走普通推送，不再浏览器改 workflow。
set -euo pipefail

GRADLE_FILE="android-native/app/build.gradle.kts"
VERSION=$(grep -oE 'versionName[[:space:]]*=[[:space:]]*"[^"]+"' "$GRADLE_FILE" | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
CODE=$(grep -oE 'versionCode[[:space:]]*=[[:space:]]*[0-9]+' "$GRADLE_FILE" | head -1 | grep -oE '[0-9]+$')

if ! echo "$VERSION" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  echo "::error::versionName 解析失败或格式不对: '$VERSION'"
  exit 1
fi
if ! echo "$CODE" | grep -qE '^[0-9]+$'; then
  echo "::error::versionCode 解析失败: '$CODE'"
  exit 1
fi

TAG="v$VERSION"
PHONE="lvguo-$VERSION-android-phone.apk"
TV="lvguo-$VERSION-android-tv.apk"
REPO="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY 未设置}"

echo "绿果安卓 $VERSION ($CODE) -> Release $TAG"
cp android-native/app/build/outputs/apk/phone/debug/*.apk "$PHONE"
cp android-native/app/build/outputs/apk/tv/debug/*.apk "$TV"

# iOS 线先建了同 tag Release 就直接用；两边同时 create 撞车
# 时回退到 view，再 upload --clobber，不互相打架。
if ! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  gh release create "$TAG" --repo "$REPO" \
    --target "${GITHUB_SHA:?GITHUB_SHA 未设置}" \
    --title "绿果 $VERSION" \
    --notes "安卓 $VERSION ($CODE) 自动构建，资产随每次构建覆盖更新。" \
    || gh release view "$TAG" --repo "$REPO" >/dev/null
fi

gh release upload "$TAG" "$PHONE" "$TV" --clobber --repo "$REPO"
gh release edit "$TAG" --latest --repo "$REPO" || true

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "已同步 Release $TAG：$PHONE / $TV（versionCode $CODE）" >> "$GITHUB_STEP_SUMMARY"
fi
