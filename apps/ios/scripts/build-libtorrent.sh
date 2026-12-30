#!/bin/bash
# CI 构建 LibTorrent.xcframework（磁力引擎依赖）。
#
# 选型：XITRIX/LibTorrent-Swift（iTorrent 同作者，
# ObjC++ 桥 libtorrent，仓库无 Package.swift、
# 只有 Xcode 工程，故不用 SPM，CI 现编
# xcframework 再由 ci-build.sh 注入链接）。
# 版本钉死 commit，升级时改 PINNED 并复验补丁
# 锚点。产物放 apps/ios/Vendor/（gitignore，
# 不进仓库；workflow 用 actions/cache 缓存）。
#
# 两处本地补丁（只打在 CI 克隆的副本上）：
# 1) piece deadline API：上游公开层没有
#    piece 级优先接口，当前窗口优先靠给
#    TorrentHandle 补 setPieceDeadline /
#    clearPieceDeadlines 两个薄封装（直通
#    libtorrent torrent_handle 同名方法）。
#    Swift 侧以 MAGNET_PIECE_DEADLINES 编译
#    开关认它，补丁没打上时自动降级顺序下载。
# 2) 加密口径对齐：libtorrent 以
#    encryption=OFF 构建（不依赖 OpenSSL，
#    CI 不必交叉编译 OpenSSL；代价是无 MSE
#    混淆加密与 HTTPS tracker——magnetagg
#    下发的 tracker 全是 UDP，DHT 照常）。
#    桥工程默认定义 TORRENT_USE_OPENSSL /
#    TORRENT_USE_LIBCRYPTO，与库本体口径不
#    一致会 ABI 错位，统一改
#    TORRENT_DISABLE_ENCRYPTION；同时整段
#    摘掉桥工程的 OpenSSL SPM 包依赖——
#    上游 pbxproj 里有 3 个 OpenSSL 产品
#    依赖、其中 2 个没有 package= 回链，
#    Package.resolved 钉的还是 XITRIX 分叉
#    而 pbxproj 写 krzyzanowskim，单独编
#    LibTorrent.xcodeproj（不在 iTorrent
#    工作区里）这套解析面不可靠、还要白下
#    一份 OpenSSL xcframework；桥源码不 import
#    任何 OpenSSL 头，摘掉不丢符号。将来
#    要开加密：交叉编译 OpenSSL 静态库 +
#    encryption=ON + 还原桥定义，三处同改。
#    顺带把桥工程写死的 /opt/homebrew/
#    include 换成本机 boost 的 include
#    （arm64 runner 本就是 /opt/homebrew，
#    换掉后 Intel runner 也成立）。
set -euo pipefail
cd "$(dirname "$0")/.."
IOS_DIR="$PWD"
VENDOR="$IOS_DIR/Vendor"
XCFRAMEWORK="$VENDOR/LibTorrent.xcframework"
PINNED="3fb5883196f02108d3ae4bc712cc8b1dba620504"

if [ -d "$XCFRAMEWORK" ]; then
  echo "LibTorrent.xcframework 已存在（缓存），跳过构建"
  ls -lh "$XCFRAMEWORK"
  exit 0
fi

# 依赖：cmake + boost 头文件（libtorrent 只用
# boost 头文件，桥工程 HEADER_SEARCH_PATHS
# 已含 /opt/homebrew/include）
echo "::notice::stage $(date +%H:%M:%S) if"
if ! command -v cmake >/dev/null 2>&1; then
  brew install cmake
fi
if ! brew list boost >/dev/null 2>&1; then
  brew install boost
fi
BOOST_ROOT="$(brew --prefix boost)"
echo "boost: $BOOST_ROOT"
cmake --version | head -n 1
xcodebuild -version

WORK="$(mktemp -d)"
echo "workdir: $WORK"
echo "::notice::stage $(date +%H:%M:%S) git"
git clone --filter=blob:none \
  https://github.com/XITRIX/LibTorrent-Swift.git \
  "$WORK/src"
git -C "$WORK/src" checkout "$PINNED"
git -C "$WORK/src" submodule update \
  --init --recursive --depth 1

BOOST_INCLUDE="$BOOST_ROOT/include" \
python3 - "$WORK/src" <<'PYEOF'
import os, pathlib, re, sys
src = pathlib.Path(sys.argv[1])

# 补丁 1：piece deadline 薄封装
header = src / "LibTorrent/Core/TorrentHandle/TorrentHandle.h"
text = header.read_text()
anchor = "- (void)setFirstLastPriorityDownload:(BOOL)enabled;"
assert anchor in text, "TorrentHandle.h 锚点不存在，上游已变更"
text = text.replace(anchor, anchor + """
- (void)setPieceDeadline:(NSInteger)piece deadlineMs:(NSInteger)deadlineMs;
- (void)clearPieceDeadlines;""", 1)
header.write_text(text)

impl = src / "LibTorrent/Core/TorrentHandle/TorrentHandle.mm"
text = impl.read_text()
anchor = "- (void)setFilePriority:(FilePriority)priority at:(NSInteger)fileIndex {"
assert anchor in text, "TorrentHandle.mm 锚点不存在，上游已变更"
addition = """- (void)setPieceDeadline:(NSInteger)piece deadlineMs:(NSInteger)deadlineMs {
    [self performOperation:@"setPieceDeadline" action:^(lt::torrent_handle const &handle) {
        if (piece < 0) { return; }
        handle.set_piece_deadline(static_cast<lt::piece_index_t>(piece), static_cast<int>(deadlineMs));
    }];
}

- (void)clearPieceDeadlines {
    [self performOperation:@"clearPieceDeadlines" action:^(lt::torrent_handle const &handle) {
        handle.clear_piece_deadlines();
    }];
}

"""
text = text.replace(anchor, addition + anchor, 1)
impl.write_text(text)

# 补丁 2：加密口径对齐 encryption=OFF，
# 摘 OpenSSL SPM 依赖，boost 头路径本机化
pbxproj = src / "LibTorrent.xcodeproj/project.pbxproj"
text = pbxproj.read_text()
assert "TORRENT_USE_OPENSSL" in text, "pbxproj 加密定义不存在，上游已变更"
text = text.replace("TORRENT_USE_OPENSSL,", "TORRENT_DISABLE_ENCRYPTION,")
text = text.replace("TORRENT_USE_LIBCRYPTO,\n", "")
assert "OpenSSL" in text, "pbxproj OpenSSL 依赖不存在，上游已变更"
# 删两个 SPM 段（远程包引用 + 产品依赖对象）
for section in ("XCRemoteSwiftPackageReference",
                "XCSwiftPackageProductDependency"):
    text, n = re.subn(
        r"/\* Begin " + section + r" section \*/.*?"
        r"/\* End " + section + r" section \*/\n",
        "", text, flags=re.S)
    assert n == 1, f"pbxproj {section} 段不存在，上游已变更"
# 删其余单行引用：PBXBuildFile 定义、Frameworks
# 阶段条目、packageProductDependencies /
# packageReferences 条目（均整行含 OpenSSL）
lines = [ln for ln in text.splitlines(keepends=True)
         if "OpenSSL" not in ln]
text = "".join(lines)
assert "OpenSSL" not in text, "pbxproj OpenSSL 引用未摘净"
boost_include = os.environ["BOOST_INCLUDE"]
assert "/opt/homebrew/include" in text, \
    "pbxproj boost 头路径锚点不存在，上游已变更"
text = text.replace("/opt/homebrew/include", boost_include)
pbxproj.write_text(text)
# Package.resolved 钉的是已摘掉的 OpenSSL 包，
# 留着会让 Xcode 继续按它解析，一并删
resolved = (src / "LibTorrent.xcodeproj/project.xcworkspace"
            / "xcshareddata/swiftpm/Package.resolved")
resolved.unlink(missing_ok=True)
print("patches applied")
PYEOF

# 生成 libtorrent 的 Xcode 工程到桥工程预期的
# libtorrent-build/（桥 pbxproj 以相对路径引用
# libtorrent-build/libtorrent.xcodeproj）
echo "::notice::stage $(date +%H:%M:%S) cmake"
cmake -S "$WORK/src/Thirdparty/libtorrent" \
  -B "$WORK/src/libtorrent-build" \
  -G Xcode \
  -DCMAKE_BUILD_TYPE=MinSizeRel \
  -DCMAKE_CXX_STANDARD=17 \
  -DBUILD_SHARED_LIBS=OFF \
  -Ddeprecated-functions=OFF \
  -Dwebtorrent=OFF \
  -Dencryption=OFF \
  -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_LibGcrypt=ON \
  -DBOOST_ROOT="$BOOST_ROOT" \
  -DCMAKE_CXX_FLAGS="-DTORRENT_HAVE_MMAP=0 -DNDEBUG" \
  -DCMAKE_XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS="iphoneos iphonesimulator" \
  -DCMAKE_XCODE_ATTRIBUTE_ARCHS="\$(ARCHS_STANDARD)"

# 编桥框架（静态形态：链进主程序，不需嵌入
# Frameworks，侧载重签少一处动态库签名面；
# 同一 CI 工具链编框架与 App，swiftmodule
# 非 resilient 也能 import）。模块验证器关：
# 上游开着它编的是动态框架，静态形态下
# 验证器多一处无谓失败面，头文件问题消费
# 侧编译照样会报
echo "::notice::stage $(date +%H:%M:%S) xcodebuild"
xcodebuild build -parallelizeTargets \
  -project "$WORK/src/LibTorrent.xcodeproj" \
  -scheme LibTorrent \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath "$WORK/dd" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  MACH_O_TYPE=staticlib \
  ENABLE_MODULE_VERIFIER=NO \
  IPHONEOS_DEPLOYMENT_TARGET=15.0 \
  ONLY_ACTIVE_ARCH=YES \
  ARCHS=arm64 \
  COMPILER_INDEX_STORE_ENABLE=NO \
  GCC_OPTIMIZATION_LEVEL=s \
  2>&1 | tee "$WORK/libtorrent-build.log"

FRAMEWORK="$(find "$WORK/dd/Build/Products" \
  -maxdepth 3 -name "LibTorrent.framework" \
  -type d | head -n 1)"
if [ -z "$FRAMEWORK" ]; then
  echo "::error::LibTorrent.framework 未产出"
  grep -E "error:|BUILD FAILED" \
    "$WORK/libtorrent-build.log" | head -n 20 || true
  exit 1
fi
echo "framework: $FRAMEWORK"
file "$FRAMEWORK/LibTorrent" || true
lipo -info "$FRAMEWORK/LibTorrent" || true

# 静态框架不自动合并它链接的静态库：
# MACH_O_TYPE=staticlib 产物只有桥层对象，
# libtorrent-rasterbar.a 不在里面，App 只
# -framework LibTorrent 链接会整片未定义
# lt:: 符号。把 rasterbar 显式 libtool 合
# 进框架二进制，xcframework 自包含；合并
# 前先查符号，Xcode 若已合并则跳过，防
# 重复成员。合并后双符号核验 fail-closed
nm -gU "$FRAMEWORK/LibTorrent" > "$WORK/nm.txt" 2>/dev/null || true
if ! grep -q "libtorrent7session" "$WORK/nm.txt"; then
  RASTERBAR="$(find "$WORK/dd/Build/Products" \
    "$WORK/src/libtorrent-build" \
    -name "libtorrent-rasterbar.a" -type f 2>/dev/null \
    | sort | head -n 1)"
  if [ -z "$RASTERBAR" ]; then
    echo "::error::libtorrent-rasterbar.a 未找到，框架内也无 lt 符号"
    find "$WORK/dd" "$WORK/src/libtorrent-build" \
      -name "*.a" 2>/dev/null | head -n 20 || true
    exit 1
  fi
  echo "merging rasterbar: $RASTERBAR"
  libtool -static -o "$WORK/LibTorrent-merged" \
    "$FRAMEWORK/LibTorrent" "$RASTERBAR"
  mv "$WORK/LibTorrent-merged" "$FRAMEWORK/LibTorrent"
  nm -gU "$FRAMEWORK/LibTorrent" > "$WORK/nm.txt" 2>/dev/null || true
fi
for SYMBOL in "_OBJC_CLASS_\$_Session" \
              "_OBJC_CLASS_\$_TorrentHandle" \
              "libtorrent7session"; do
  if ! grep -q "$SYMBOL" "$WORK/nm.txt"; then
    echo "::error::框架二进制缺符号 $SYMBOL，合并/构建不完整"
    exit 1
  fi
done
echo "framework symbols verified (bridge + libtorrent)"

mkdir -p "$VENDOR"
rm -rf "$XCFRAMEWORK"
xcodebuild -create-xcframework \
  -framework "$FRAMEWORK" \
  -output "$XCFRAMEWORK"
ls -lh "$XCFRAMEWORK"
find "$XCFRAMEWORK" -maxdepth 3 | head -n 20
echo "LibTorrent.xcframework 构建完成"
