#!/bin/bash
# CI build script for the native iOS app (unsigned).
# Called by .github/workflows/build-ios.yml with working-directory apps/ios.
# Kept in the repo (not in the workflow YAML) so the build command can be
# iterated through the contents API — workflow files cannot.
set -o pipefail
cd "$(dirname "$0")"
# 阶段标记走 ::notice:: 进 GitHub annotations：
# 步骤超时被取消、日志拉不到时，annotations
# 是唯一能看出卡在哪一阶段的证据，故每阶段
# 都打时间戳，且子脚本输出必须流式 tee、
# 不许重定向吞掉（notice 被吞正是上次无诊
# 断的主因）
stage() { echo "::notice::stage $(date +%H:%M:%S) $*"; }
stage "ci-start"
# Binary assets (AppIcon PNGs) travel as .b64 text in git; decode first.
stage "decode-assets"
python3 scripts/decode_assets.py
stage "resolve-packages"
# 先单独做一次依赖解析（与 Xcode GUI 的流程一致）：KSPlayer 的
# Package.swift 按同级目录是否存在 FFmpegKit checkout 决定用
# 本地路径还是 URL 依赖，先解析把 checkouts 铺满再构建。
xcodebuild -resolvePackageDependencies \
  -project LvguoNative.xcodeproj \
  -scheme LvguoNative \
  -derivedDataPath build/DerivedData \
  -scmProvider system
# No -destination: generic/platform=iOS 在本 runner 上找不到
# destination（exit 70，run 45966325409 实测）；-sdk iphoneos
# 是此前 20 次成功构建的原配。
BUILD_ARGS=(
  -project LvguoNative.xcodeproj
  -scheme LvguoNative
  -configuration Release
  -sdk iphoneos
  -derivedDataPath build/DerivedData
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  # 221：出 dSYM。崩溃日记只有帧偏移（#545/#546），
  # IPA 文本符号已剥离、CI 又不留 dSYM，偏移无从
  # 符号化；dSYM 随 CI artifact 上传留存
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym
  # arm64 宿主上不钉 ARCHS 时 App 可能按 arm64e 编，
  # 与 LibTorrent 框架的 arm64 swiftmodule 三元组对不上，
  # canImport(LibTorrent) 静默为假、引擎被排除（#431/#432
  # macos-26 实测；Intel 宿主 active arch 只有 arm64 故正常）。
  # 钉 arm64 与框架一致，侧载包本就只出 arm64。
  ARCHS=arm64
  ONLY_ACTIVE_ARCH=YES
)
# 日记令牌内置（预备）：workflow 把仓库 secret 映射
# 到同名环境变量时，经构建设置注入 Info.plist 的
# LvguoDiaryUploadToken；没映射/为空则用工程默认空
# 值，包内无令牌、行为同旧版。值绝不 echo（GitHub
# 对 secret 本身也会打码），日志只记注入与否
if [ -n "${LVGUO_DIARY_UPLOAD_TOKEN:-}" ]; then
  BUILD_ARGS+=(LVGUO_DIARY_UPLOAD_TOKEN="$LVGUO_DIARY_UPLOAD_TOKEN")
  echo "diary token: injected from CI secret (value not logged)"
else
  echo "diary token: not injected (no CI secret env)"
fi
# 磁力引擎现编：workflow 文件经 contents API 改不了
# （集成无 workflows 权限，push 403 实测），故编
# LibTorrent.xcframework 这步放 ci-build 里跑，
# 效果同 workflow step；无缓存每次现编。编失败
# 整包失败，不许静默出无磁力引擎的包。
if [ "${GITHUB_ACTIONS:-}" = "true" ] && [ ! -d Vendor/LibTorrent.xcframework ]; then
  stage "libtorrent-build"
  # 流式 tee：子脚本的 ::notice:: 阶段标记与
  # 编译进度实时进步骤日志/annotations，超
  # 时取消后也能定位卡点；同时落 libtorrent.log
  # 供失败时摘 error 行
  bash scripts/build-libtorrent.sh 2>&1 | tee libtorrent.log
  LT_RC=${PIPESTATUS[0]}
  if [ "$LT_RC" != "0" ]; then
    grep -E "error:|error " libtorrent.log | head -8 || true
    tail -30 libtorrent.log
    cp libtorrent.log build.log
    echo "::error::LibTorrent build failed (rc=$LT_RC)"
    exit 1
  fi
  stage "libtorrent-done"
fi
# 磁力引擎注入：Vendor/LibTorrent.xcframework
# 在场（CI 由 build-libtorrent.sh 产出）时把
# iphoneos 切片的框架目录加进搜索路径并静态
# 链接；MAGNET_PIECE_DEADLINES 开关告诉 Swift
# 侧补丁 API 在场。工程文件不引用该框架：
# 本地无框架构建照常编（canImport 为假，磁力
# 点播明确报未启用），有框架才启用引擎。
# 命令行 build settings 对全部 target 生效：
# 小组件/KSPlayer 包目标也会带上链接旗标，
# 静态库未引用符号由 dead strip 收掉。
# 三项都带 $(inherited) 拼接：本工程虽未设
# 这三项，KSPlayer/FFmpegKit 包目标的
# FRAMEWORK_SEARCH_PATHS/OTHER_LDFLAGS 是
# SPM 集成写进各自 target 的，命令行裸覆盖
# 会把包目标的搜索/链接旗标整片抹掉。
# 链接旗标口径：桥工程 Frameworks 阶段链
# 的是 libtorrent-rasterbar（已由
# build-libtorrent.sh 合进框架二进制）+
# SystemConfiguration/CoreFoundation/
# libiconv，C++ 运行时 -lc++，libtorrent
# gzip 的 zlib -lz（FFmpeg 链里多半已有，
# 写明不靠它兜底）
MAGNET_FRAMEWORK_DIR=""
if [ -d Vendor/LibTorrent.xcframework ]; then
  MAGNET_FRAMEWORK="$(find Vendor/LibTorrent.xcframework \
    -maxdepth 2 -name LibTorrent.framework -type d \
    | head -n 1)"
  if [ -n "$MAGNET_FRAMEWORK" ]; then
    MAGNET_FRAMEWORK_DIR="$(cd "$(dirname "$MAGNET_FRAMEWORK")" && pwd)"
    echo "magnet framework contents:"
    find "$MAGNET_FRAMEWORK" -maxdepth 3 | head -n 40
    if [ ! -d "$MAGNET_FRAMEWORK/Modules/LibTorrent.swiftmodule" ] && [ ! -f "$MAGNET_FRAMEWORK/Modules/module.modulemap" ]; then
      echo "::error::DIAG LibTorrent framework has no swiftmodule/modulemap under Modules"
      ls -la "$MAGNET_FRAMEWORK" "$MAGNET_FRAMEWORK/Modules" 2>&1 | head -n 40
    fi
    BUILD_ARGS+=(
      FRAMEWORK_SEARCH_PATHS="\$(inherited) $MAGNET_FRAMEWORK_DIR"
      OTHER_SWIFT_FLAGS="\$(inherited) -F $MAGNET_FRAMEWORK_DIR -D MAGNET_PIECE_DEADLINES"
      OTHER_LDFLAGS="\$(inherited) -ObjC -framework LibTorrent -lc++ -liconv -lz -framework SystemConfiguration -framework CoreFoundation"
      SWIFT_ACTIVE_COMPILATION_CONDITIONS="\$(inherited) MAGNET_PIECE_DEADLINES"
    )
    echo "magnet engine: LibTorrent injected from $MAGNET_FRAMEWORK_DIR"
  fi
fi
if [ -z "$MAGNET_FRAMEWORK_DIR" ]; then
  echo "magnet engine: LibTorrent.xcframework absent, building without magnet engine"
fi
stage "app-xcodebuild"
xcodebuild build "${BUILD_ARGS[@]}" -parallelizeTargets \
  -jobs "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)" \
  2>&1 | tee build.log
BUILD_RC=${PIPESTATUS[0]}
stage "app-xcodebuild-done rc=$BUILD_RC"
if [ "$BUILD_RC" != "0" ] && grep -q "Build input files cannot be found" build.log; then
  # 已知形态（run 45966946541 诊断 + 45968109032 复证）：
  # -sdk 构建下 SPM 包目标的全部产物落在带 -iphoneos 后缀
  # 的目录里，而应用侧按 SPM 集成约定计算的路径不带后缀
  # ——包本身编译无误，缺的只是路径别名。用符号链接把
  # 不带后缀的路径桥接到实际产物目录后重跑构建（包目标
  # 已最新，第二遍只补链接与应用组装）：
  #   Build/Products/Release            → Release-iphoneos
  #   Intermediates.noindex/{KSPlayer,FFmpegKit}.build/Release
  #                                       → Release-iphoneos
  DD="build/DerivedData/Build"
  if [ -d "$DD/Products/Release-iphoneos" ]; then
    ln -sfn Release-iphoneos "$DD/Products/Release"
    for B in KSPlayer FFmpegKit; do
      if [ -d "$DD/Intermediates.noindex/$B.build/Release-iphoneos" ]; then
        ln -sfn Release-iphoneos "$DD/Intermediates.noindex/$B.build/Release"
      fi
    done
    echo "error: DIAG bridged: products=$(readlink "$DD/Products/Release" 2>/dev/null) ksplayer=$(readlink "$DD/Intermediates.noindex/KSPlayer.build/Release" 2>/dev/null) ffmpegkit=$(readlink "$DD/Intermediates.noindex/FFmpegKit.build/Release" 2>/dev/null)" | tee -a build.log
    stage "app-xcodebuild-retry"
    xcodebuild build "${BUILD_ARGS[@]}" -parallelizeTargets \
      -jobs "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)" \
      2>&1 | tee -a build.log
    BUILD_RC=${PIPESTATUS[0]}
  fi
fi
if [ "$BUILD_RC" = "0" ]; then
  # 日记令牌注入核验（预备）：只报成品 Info.plist
  # 里该键的长度，绝不打印值——注入链断了在 CI 日
  # 志当场可见，不等真机「令牌为空」才发现
  APP_PLIST="build/DerivedData/Build/Products/Release-iphoneos/LvguoNative.app/Info.plist"
  if [ -f "$APP_PLIST" ]; then
    TOKEN_LEN="$(plutil -extract LvguoDiaryUploadToken raw -o - "$APP_PLIST" 2>/dev/null | wc -c | tr -d ' ')"
    echo "diary token in built app: length=${TOKEN_LEN:-0} (0/1 = not injected)"
  fi
  # 磁力引擎编入核验（fail-closed）：注入了
  # 框架却没把引擎编进主程序（canImport 假/
  # 搜索路径错）时整包判失败，不静默出无磁力
  # 的包。认 Caches 子目录名字面量 lvguo-magnet
  # （MagnetEngine 独有字符串，strip 前查）
  if [ -n "$MAGNET_FRAMEWORK_DIR" ]; then
    APP_BIN="build/DerivedData/Build/Products/Release-iphoneos/LvguoNative.app/LvguoNative"
    if [ -f "$APP_BIN" ] && grep -a -q "lvguo-magnet" "$APP_BIN"; then
      echo "magnet engine: verified in app binary"
    elif [ -f "$APP_BIN" ] && nm "$APP_BIN" 2>/dev/null | grep -q "_OBJC_CLASS_\$_Session"; then
      echo "magnet engine: Session class verified in app binary (string marker absent)"
    else
      echo "::error::DIAG magnet missing: bin=$(ls -l "$APP_BIN" 2>/dev/null) session_sym=$(nm "$APP_BIN" 2>/dev/null | grep -c Session) magnet_str=$(grep -a -c "lvguo-magnet" "$APP_BIN" 2>/dev/null) diary_str=$(grep -a -c "磁力引擎" "$APP_BIN" 2>/dev/null)"
      echo "error: magnet engine injected but not found in app binary" | tee -a build.log
      exit 1
    fi
  fi
  # 体积收口（修复轮 32）：xcodebuild build 不做安装期
  # strip，主可执行带着完整符号表出厂（2.1.1 实测
  # __LINKEDIT 约 12.3 MB、16 万符号）。打包前对主程
  # 序与小组件可执行做 strip -S -x（去调试与本地符
  # 号，保留动态链接所需部分，等价 Xcode 发布
  # strip）；本包为 unsigned、安装时由侧载工具重签，
  # 无签名顺序问题。strip 失败不拖垮构建，只记日志
  while IFS= read -r app; do
    for exe in "$app/LvguoNative" \
      "$app/PlugIns/LvguoWidgets.appex/LvguoWidgets"; do
      if [ -f "$exe" ]; then
        if strip -S -x "$exe"; then
          echo "stripped: $exe" | tee -a build.log
        else
          echo "strip failed (ignored): $exe" | tee -a build.log
        fi
      fi
    done
    # 精简：FFmpegKit 的 23 个框架真代码已静态链进主
    # 程序，Frameworks/ 里只剩约 32 KB 的空壳桩（实
    # 测主程序与小组件的 LC_LOAD_DYLIB 全是系统库，
    # 无一 @rpath 引用它们，-dead_strip_dylibs 的效
    # 果链接期已达成，剩的是嵌入拷贝）。逐个核对引
    # 用：主程序/小组件 otool -L 里查不到的才删，被
    # 引用的保留，删错导致 dyld 启动失败的风险由此
    # 挡住。unsigned 包侧载时重签，无签名顺序问题
    if [ -d "$app/Frameworks" ]; then
      # fail-closed：otool 任一失败或引用集为空时整
      # 段跳过删除只记日志，绝不凭空集全删（将来
      # FFmpegKit 若变动态形态，误删被引用框架会
      # dyld 启动失败）。引用集除主程序/小组件外
      # 并入每个框架自身二进制的 otool -L，覆盖框
      # 架间传递引用；过保留是安全方向
      REFS=""
      OTOOL_OK=1
      for exe in "$app/LvguoNative" \
        "$app/PlugIns/LvguoWidgets.appex/LvguoWidgets"; do
        if [ -f "$exe" ]; then
          if out="$(otool -L "$exe" 2>/dev/null)"; then
            REFS="$REFS
$out"
          else
            OTOOL_OK=0
          fi
        fi
      done
      for fw in "$app/Frameworks"/*.framework; do
        [ -d "$fw" ] || continue
        fw_name="$(basename "$fw" .framework)"
        if [ -f "$fw/$fw_name" ]; then
          if out="$(otool -L "$fw/$fw_name" 2>/dev/null)"; then
            # 只留缩进的依赖行：otool 首行是文件全
            # 路径（含 /名字.framework/），不滤会把
            # 自己误判被引用；再滤掉自身 LC_ID_DYLIB
            # 自引用行。别的框架对它的依赖行不受影响
            out="$(printf '%s\n' "$out" | grep '^[[:space:]]' | grep -v \
              -e "/$fw_name\.framework/$fw_name (" \
              -e "/$fw_name\.framework/$fw_name\$" || true)"
            REFS="$REFS
$out"
          else
            OTOOL_OK=0
          fi
        fi
      done
      if [ "$OTOOL_OK" -ne 1 ] || [ -z "$(printf '%s' "$REFS" | tr -d '[:space:]')" ]; then
        echo "skip stub framework removal (otool failed or empty refs): $app" | tee -a build.log
      else
      for fw in "$app/Frameworks"/*.framework; do
        [ -d "$fw" ] || continue
        fw_name="$(basename "$fw" .framework)"
        if printf '%s\n' "$REFS" | grep -q "/$fw_name\.framework/"; then
          echo "kept referenced framework: $fw_name" | tee -a build.log
        else
          rm -rf "$fw"
          echo "removed stub framework: $fw_name" | tee -a build.log
        fi
      done
      fi
      rmdir "$app/Frameworks" 2>/dev/null || true
    fi
  done < <(find build/DerivedData/Build/Products -maxdepth 2 \
    -name "LvguoNative.app" -type d 2>/dev/null | sort -u)
fi
exit $BUILD_RC
# ios build264 retrigger sequential after android 516 (mac runner not assigned)
