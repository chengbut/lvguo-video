#!/usr/bin/env bash
# 绿果安卓 Release 自动同步。
#
# 版本号唯一来源：apps/android/app/build.gradle.kts。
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
# 手机同版本资产不重传，TV 推送不影响手机包。
# 发布逻辑全在
# 本脚本，workflow 保持静态；改发布方式只改本文件走
# 普通推送（workflow 触发路径含 ci/**）。
set -euo pipefail

GRADLE_FILE="apps/android/app/build.gradle.kts"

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
  if ! echo "$ver" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$'; then
    echo "::error::$label versionName 解析失败或格式不对: '$ver'"
    exit 1
  fi
  if ! echo "$code" | grep -qE '^[0-9]+$'; then
    echo "::error::$label versionCode 解析失败: '$code'"
    exit 1
  fi
done

# 内测构建守卫：ci/beta/android-beta-build.txt
# 标记的手机/TV versionCode 与当前一致时，本次只产
# CI artifact 供内测下发，绝不发公开 Release（内测包
# 只走 lvguo-sync 签名直链按账号推送）。转正前删标记
# 文件或升版本号，正式发布自动恢复。
BETA_MARKER="ci/beta/android-beta-build.txt"
PHONE_BETA=0; TV_BETA=0
if [ -f "$BETA_MARKER" ]; then
  grep -Fxq "phone=$CODE" "$BETA_MARKER" && PHONE_BETA=1
  grep -Fxq "tv=$TV_CODE" "$BETA_MARKER" && TV_BETA=1
fi
if [ "$PHONE_BETA" = 1 ] && [ "$TV_BETA" = 1 ]; then
  echo "内测构建（手机 $VERSION/$CODE、TV $TV_VERSION/$TV_CODE）：跳过公开 Release 发布，只留 CI artifact"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "内测构建：已跳过公开 Release（手机 $VERSION/$CODE、TV $TV_VERSION/$TV_CODE）" >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 0
fi
[ "$PHONE_BETA" = 1 ] && echo "手机 $VERSION/$CODE 为内测构建：跳过手机公开 Release，只留 CI artifact"
[ "$TV_BETA" = 1 ] && echo "TV $TV_VERSION/$TV_CODE 为内测构建：跳过 TV 公开 Release，只留 CI artifact"

TAG="v$VERSION"
PHONE="lvguo-$VERSION-android-phone.apk"
TV_TAG="tv-v$TV_VERSION"
TV_ARM64="lvguo-tv-$TV_VERSION-arm64-v8a.apk"
TV_V7A="lvguo-tv-$TV_VERSION-armeabi-v7a.apk"
TV="$TV_ARM64"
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
cp apps/android/app/build/outputs/apk/phone/debug/*arm64-v8a*.apk "$PHONE"
# 10125 分架构：TV 两包按 ABI token 拷，缺一即红
TV_DIR=apps/android/app/build/outputs/apk/tv/debug
cp "$TV_DIR"/*arm64-v8a*.apk "$TV_ARM64"
cp "$TV_DIR"/*armeabi-v7a*.apk "$TV_V7A"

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
  local assets remote_digest local_digest
  if ! assets=$(gh release view "$tag" --repo "$REPO" \
      --json assets --jq '.assets[] | .name + " " + (.digest // "")'); then
    echo "::error::$label 查 Release $tag 现有资产失败，拒绝盲传覆盖"
    exit 1
  fi
  remote_digest=$(printf '%s\n' "$assets" | awk -v f="$file" '$1 == f {print $2; exit}')
  if printf '%s\n' "$assets" | awk '{print $1}' | grep -Fxq "$file"; then
    # 同名资产已存在但内容不同：双端共仓，另一端推送
    # 重编本端包 digest 必变，不能直接红（会误伤正常
    # 推送）；但若本意是发新版却没升 versionName，跳过
    # 上传就是假绿（CI 绿、用户拿不到新包）。强警告 +
    # summary 标明未上传，汇报时不许只看绿/看 tag。
    local_digest="sha256:$(sha256sum "$file" | awk '{print $1}')"
    if [ "$remote_digest" != "$local_digest" ]; then
      echo "::warning::$label 同版本资产 $file 已在 $tag 但内容不同，本次新包未上传（要发新版升 versionName）"
      UPLOAD_ACTION="跳过（同版本已发布，内容已变未上传）"
      return 0
    fi
    echo "$label 同版本资产 $file 已在 $tag 且 digest 一致，跳过上传"
    UPLOAD_ACTION="跳过（同版本已发布）"
    return 0
  fi
  gh release upload "$tag" "$file" --clobber --repo "$REPO"
  # 上传后回查资产在册：upload 返回 0 不等于资产可见
  # （并发取消/竞态下曾出现 tag 在、资产不在的假绿）
  if ! gh release view "$tag" --repo "$REPO" --json assets \
      --jq '.assets[].name' | grep -Fxq "$file"; then
    echo "::error::$label 上传后回查不到资产 $file（$tag），拒绝假绿"
    exit 1
  fi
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
TV_BADGING=$("$AAPT2" dump badging "$TV_ARM64")
TV_V7A_BADGING=$("$AAPT2" dump badging "$TV_V7A")
PHONE_BADGING=$("$AAPT2" dump badging "$PHONE")
echo "$TV_BADGING" | grep -q "leanback-launchable-activity" || { echo "::error::TV 包缺 leanback 入口"; exit 1; }
echo "$TV_BADGING" | grep -q "native-code:.*arm64-v8a" || { echo "::error::TV arm64 包缺 arm64"; exit 1; }
echo "$TV_V7A_BADGING" | grep -q "native-code:.*armeabi-v7a" || { echo "::error::TV v7a 包缺 armeabi-v7a"; exit 1; }
echo "$TV_V7A_BADGING" | grep -q "leanback-launchable-activity" || { echo "::error::TV v7a 包缺 leanback"; exit 1; }
if echo "$PHONE_BADGING" | grep -q "leanback-launchable-activity"; then
  echo "::error::手机包含 leanback 入口，疑似拷反"
  exit 1
fi
# APK 内版本必须与 gradle 解析一致：sed 升版没命中/
# 拷错包时 CI 照样绿、资产名与包内版本对不上是假绿
check_badging_version() {
  local badging="$1" ver="$2" code="$3" label="$4"
  echo "$badging" | grep -q "versionCode='$code'" || {
    echo "::error::$label 包内 versionCode 与 gradle $code 不一致"; exit 1; }
  echo "$badging" | grep -q "versionName='$ver'" || {
    echo "::error::$label 包内 versionName 与 gradle $ver 不一致"; exit 1; }
}
check_badging_version "$PHONE_BADGING" "$VERSION" "$CODE" "手机"
check_badging_version "$TV_BADGING" "$TV_VERSION" "$TV_CODE" "TV"
check_badging_version "$TV_V7A_BADGING" "$TV_VERSION" "$TV_CODE" "TV-v7a"
echo "包内容核验通过：TV leanback+双 ABI，手机无 leanback，双端包内版本与 gradle 一致"

if [ "$PHONE_BETA" = 1 ]; then
  PHONE_ACTION="内测构建跳过公开 Release"
else
  ensure_release "$TAG" "绿果 $VERSION" \
    "安卓手机 $VERSION ($CODE) 自动构建。TV 版独立发布见 $TV_TAG。"
  # 手机资产同版本不重传：TV 独立迭代的推送不覆盖手机包，
  # 手机发新包升 versionName（资产名变化）才上传。
  upload_if_new_version "$TAG" "$PHONE" "手机"
  PHONE_ACTION="$UPLOAD_ACTION"
fi

if [ "$TV_BETA" = 1 ]; then
  TV_ACTION="内测构建跳过公开 Release"
else
  ensure_release "$TV_TAG" "绿果 TV $TV_VERSION" \
    "安卓 TV $TV_VERSION ($TV_CODE) 自动构建，独立版本号，同版本资产不重复上传，升版才换包。" \
    "false"
  upload_if_new_version "$TV_TAG" "$TV_ARM64" "TV-arm64"
  TV_ACTION="$UPLOAD_ACTION"
  upload_if_new_version "$TV_TAG" "$TV_V7A" "TV-v7a"
  TV_ACTION="$TV_ACTION/$UPLOAD_ACTION"
fi

# --latest 只给手机 tag：手机/iOS 更新走 releases/latest。
# 放脚本末尾统一标回（TV Release 新建/手机 Release 被
# iOS 线先建都可能让 latest 落错）；失败告警并红，
# 不许吞掉——latest 落在 TV tag 上手机更新会误读。
# 并发竞态：本 run 构建期间已有更新的手机版发布时，
# 把 latest 标回本 run 的旧 tag 会让手机更新倒退。
# 先比当前 latest 手机版本，本版更旧就跳过标记。
if [ "$PHONE_BETA" = 1 ]; then
  echo "手机为内测构建：不标 latest（latest 保持现有正式版）"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "Release $TAG：$PHONE（versionCode $CODE，$PHONE_ACTION）；$TV_TAG：$TV（versionCode $TV_CODE，$TV_ACTION）；latest 未改（手机内测）" >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 0
fi
CURRENT_LATEST=$(gh api "repos/$REPO/releases/latest" --jq '.tag_name' 2>/dev/null || echo "")
CURRENT_VER="${CURRENT_LATEST#v}"
# 版本纪元切换：四段版（1.0.0.0 起）恒新于旧三段版，
# sort -V 会把 2.9.81 排在 1.0.0.0 前面，四段版跳过此守卫
if [ -n "$CURRENT_VER" ] && [ "$CURRENT_VER" != "$VERSION" ] && \
   ! printf '%s' "$VERSION" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' && \
   [ "$(printf '%s\n%s\n' "$CURRENT_VER" "$VERSION" | sort -V | tail -1)" = "$CURRENT_VER" ] && \
   ! printf '%s' "$CURRENT_LATEST" | grep -q '^tv-'; then
  echo "当前 latest $CURRENT_LATEST 比本版 $TAG 新，跳过 latest 标记防倒退"
elif ! gh release edit "$TAG" --latest --repo "$REPO"; then
  echo "::error::把 latest 标回手机 tag $TAG 失败，手机更新可能误读 TV 版本，请手动修正"
  exit 1
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "Release $TAG：$PHONE（versionCode $CODE，$PHONE_ACTION）；$TV_TAG：$TV（versionCode $TV_CODE，$TV_ACTION）；latest=$TAG" >> "$GITHUB_STEP_SUMMARY"
fi

# 2026-12-24 repo unify: trigger android CI verify 1.0.0.0 (479/10097)

# 10125 retrigger cloud build
