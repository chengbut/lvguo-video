#!/usr/bin/env bash
# 绿果安卓 Release 自动同步。
#
# 版本号唯一来源：android-native/app/build.gradle.kts。
# 手机与 TV 独立版本号、独立发布（用户定：互不影响）：
# - 手机：defaultConfig versionName/versionCode ->
#   tag v<手机版本>，资产 lvguo-<手机版本>-android-phone.apk，
#   --latest 只给手机 tag（iOS 同 tag 资产共存，口径不变）。
# - TV：tv flavor versionName/versionCode（10001 起偏移段）->
#   tag tv-v<TV版本>，资产 lvguo-tv-<TV版本>.apk，
#   永不标 --latest。TV 应用内更新只跟 tv-v* tag，
#   手机更新忽略 tv-v*（见 UpdateChecker）。
# 升版只改 gradle 对应 flavor 两行，本脚本自动读。
# Release 不存在自动建。TV 资产名含版本号，同版本
# 已在 Release 里就不重传（避免手机日常推送让 TV
# 用户反复收到同版本更新提示），TV 升版才换包。
# 手机保持原口径每次覆盖上传：手机同 versionName
# 只升 versionCode 是日常迭代，不能被跳过逻辑卡住。
# 发布逻辑全在
# 本脚本，workflow 保持静态；改发布方式只改本文件走
# 普通推送（workflow 触发路径含 ci/**）。
set -euo pipefail

GRADLE_FILE="android-native/app/build.gradle.kts"

# 手机版本：文件里第一处 versionName/versionCode 即
# defaultConfig（tv flavor 在其后，单独解析见下）。
VERSION=$(grep -oE 'versionName[[:space:]]*=[[:space:]]*"[^"]+"' "$GRADLE_FILE" | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
CODE=$(grep -oE 'versionCode[[:space:]]*=[[:space:]]*[0-9]+' "$GRADLE_FILE" | head -1 | grep -oE '[0-9]+$')

# TV 版本：只在 create("tv") { ... } 块内解析，防与手机串号。
TV_BLOCK=$(awk '/create\("tv"\)[[:space:]]*\{/,/^[[:space:]]*\}/' "$GRADLE_FILE")
TV_VERSION=$(echo "$TV_BLOCK" | grep -oE 'versionName[[:space:]]*=[[:space:]]*"[^"]+"' | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
TV_CODE=$(echo "$TV_BLOCK" | grep -oE 'versionCode[[:space:]]*=[[:space:]]*[0-9]+' | head -1 | grep -oE '[0-9]+$')

for pair in "手机:$VERSION:$CODE" "TV:$TV_VERSION:$TV_CODE"; do
  label="${pair%%:*}"; rest="${pair#*:}"
  ver="${rest%%:*}"; code="${rest##*:}"
  if ! echo "$ver" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    echo "::error::$label versionName 解析失败或格式不对: '$ver'"
    exit 1
  fi
  if ! echo "$code" | grep -qE '^[0-9]+$'; then
    echo "::error::$label versionCode 解析失败: '$code'"
    exit 1
  fi
done

TAG="v$VERSION"
PHONE="lvguo-$VERSION-android-phone.apk"
TV_TAG="tv-v$TV_VERSION"
TV="lvguo-tv-$TV_VERSION.apk"
REPO="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY 未设置}"

# 通配断言：每 flavor 必须恰好 1 个 APK。将来加 ABI splits
# 变多 APK 时在这里红，不许 cp 通配静默拷错/拷反。
copy_single_apk() {
  local dir="$1" dest="$2"
  local apks=("$dir"/*.apk)
  if [ "${#apks[@]}" -ne 1 ] || [ ! -f "${apks[0]}" ]; then
    echo "::error::$dir 下 APK 数应为 1，实为 ${#apks[@]}: ${apks[*]}"
    exit 1
  fi
  cp "${apks[0]}" "$dest"
}

echo "绿果手机 $VERSION ($CODE) -> Release $TAG"
echo "绿果TV $TV_VERSION ($TV_CODE) -> Release $TV_TAG"
copy_single_apk android-native/app/build/outputs/apk/phone/debug "$PHONE"
copy_single_apk android-native/app/build/outputs/apk/tv/debug "$TV"

# iOS 线先建了同 tag Release 就直接用；两边同时 create 撞车
# 时回退到 view，不互相打架。第 4 参 latest 标记：TV 创建
# 必须显式 --latest=false（gh 默认 automatic 可能把新建的
# TV Release 标成 latest，手机端会误读 TV 版本）；手机
# 不在创建时标，脚本末尾统一把 latest 标回手机 tag。
ensure_release() {
  local tag="$1" title="$2" notes="$3" latest="${4:-}"
  if ! gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
    local args=(
      --repo "$REPO"
      --target "${GITHUB_SHA:?GITHUB_SHA 未设置}"
      --title "$title"
      --notes "$notes"
    )
    if [ "$latest" = "false" ]; then
      args+=(--latest=false)
    fi
    gh release create "$tag" "${args[@]}" \
      || gh release view "$tag" --repo "$REPO" >/dev/null
  fi
}

# 按版本决定上传：资产名含版本号，Release 里已有同名
# 资产即同版本已发布，跳过不重传（digest 不变，已装
# 用户不会反复收到同版本更新提示）；没有才上传，
# --clobber 只在这条路径上（防并发刚传完的撞车）。
# 查资产失败直接红（fail-closed），不许查不到就盲传覆盖。
# 结果动作写入全局 UPLOAD_ACTION 供 summary 用。
UPLOAD_ACTION=""
upload_if_new_version() {
  local tag="$1" file="$2" label="$3"
  local assets
  if ! assets=$(gh release view "$tag" --repo "$REPO" \
      --json assets --jq '.assets[].name'); then
    echo "::error::$label 查 Release $tag 现有资产失败，拒绝盲传覆盖"
    exit 1
  fi
  if printf '%s\n' "$assets" | grep -Fxq "$file"; then
    echo "$label 同版本资产 $file 已在 $tag，跳过上传"
    UPLOAD_ACTION="跳过（同版本已发布）"
    return 0
  fi
  gh release upload "$tag" "$file" --clobber --repo "$REPO"
  echo "$label 新版本资产 $file 已上传到 $tag"
  UPLOAD_ACTION="已上传"
}

# 包内容核验（防 phone/tv 拷反）：tv 必须含 leanback 入口
# 与双 ABI，phone 不得含 leanback。aapt2 找不到即红，
# 不许跳过核验盲发。
AAPT2=$(ls "${ANDROID_HOME:-$HOME/Android/Sdk}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
if [ -z "$AAPT2" ]; then
  echo "::error::找不到 aapt2，拒绝跳过包内容核验发布"
  exit 1
fi
TV_BADGING=$("$AAPT2" dump badging "$TV")
PHONE_BADGING=$("$AAPT2" dump badging "$PHONE")
echo "$TV_BADGING" | grep -q "leanback-launchable-activity" || { echo "::error::TV 包缺 leanback 入口"; exit 1; }
echo "$TV_BADGING" | grep -q "native-code:.*arm64-v8a.*armeabi-v7a\|native-code:.*armeabi-v7a.*arm64-v8a" || { echo "::error::TV 包缺双 ABI"; exit 1; }
if echo "$PHONE_BADGING" | grep -q "leanback-launchable-activity"; then
  echo "::error::手机包含 leanback 入口，疑似拷反"
  exit 1
fi
echo "包内容核验通过：TV leanback+双 ABI，手机无 leanback"

ensure_release "$TAG" "绿果 $VERSION" \
  "安卓手机 $VERSION ($CODE) 自动构建。TV 版独立发布见 $TV_TAG。"
# 手机每次覆盖上传（同 versionName 升 versionCode 是日常迭代）。
gh release upload "$TAG" "$PHONE" --clobber --repo "$REPO"
echo "手机资产 $PHONE 已覆盖上传到 $TAG"
PHONE_ACTION="已上传"

ensure_release "$TV_TAG" "绿果 TV $TV_VERSION" \
  "安卓 TV $TV_VERSION ($TV_CODE) 自动构建，独立版本号，同版本资产不重复上传，升版才换包。" \
  "false"
upload_if_new_version "$TV_TAG" "$TV" "TV"
TV_ACTION="$UPLOAD_ACTION"

# --latest 只给手机 tag：手机/iOS 更新走 releases/latest。
# 放脚本末尾统一标回（TV Release 新建/手机 Release 被
# iOS 线先建都可能让 latest 落错）；失败告警并红，
# 不许吞掉——latest 落在 TV tag 上手机更新会误读。
if ! gh release edit "$TAG" --latest --repo "$REPO"; then
  echo "::error::把 latest 标回手机 tag $TAG 失败，手机更新可能误读 TV 版本，请手动修正"
  exit 1
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "Release $TAG：$PHONE（versionCode $CODE，$PHONE_ACTION）；$TV_TAG：$TV（versionCode $TV_CODE，$TV_ACTION）；latest=$TAG" >> "$GITHUB_STEP_SUMMARY"
fi
