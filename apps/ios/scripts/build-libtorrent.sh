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
# 本地补丁（只打在 CI 克隆的副本上）：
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
#    include 换成本脚本下载的 boost 头
#    目录（见下，不再 brew 装 boost）。
# 3) rasterbar 引用改直连预编 .a：上游
#    pbxproj（钉版 3fb5883 实查）以子工程
#    引用 libtorrent-build/libtorrent.xcodeproj，
#    产品经 PBXReferenceProxy（BUILT_PRODUCTS_DIR/
#    libtorrent-rasterbar.a）链入 Frameworks。
#    本脚本改 Ninja 预编 libtorrent 本体，
#    故摘掉子工程引用/proxy，把 Frameworks
#    里已有的 libtorrent-rasterbar.a 文件引用
#    改指 libtorrent-build/libtorrent-rasterbar.a
#    （<group> 相对工程目录，Ninja 产物正落
#    构建根目录）。
#
# 提速口径（macos-26-intel 4 核，45 分钟
# 超时两次的教训）：
# - boost 只用头文件：下官方 nodocs tarball
#   （71MB，全量 211MB）只解 boost/ 目录，
#   不再 brew install boost（Intel 上无瓶
#   子要现编整套 boost 库，是超时大头）。
#   CMake>=3.30 已移除 FindBoost、runner
#   预装 CMake 4.4.3 只认 BoostConfig.cmake，
#   故解压后自写最小 BoostConfig（只给
#   Boost::headers 接口目标，libtorrent
#   CMakeLists 只链它，Boost>=1.69 时
#   system 也是头文件形态）。
# - cmake/ninja 均为 macos-26 镜像预装
#   （runner-images macos-26-Readme：CMake
#   4.4.3 / Ninja 1.13.2），缺了才 brew
#   装（瓶子快装，不编译）。
# - libtorrent 本体 Ninja 并行编（-j 核数），
#   不再经 Xcode 生成器子工程串行调度；
#   MinSizeRel（-Os）且不再在 CXX_FLAGS 里
#   写 -O0——旧写法 -O0 在前、Release 的
#   -O3 在后，实际按 -O3 编，是超时另一头。
# - 每阶段 ::notice:: 时间戳，ci-build 流
#   式 tee，超时取消也能从 annotations
#   看出卡在哪一阶段。
set -euo pipefail
cd "$(dirname "$0")/.."
IOS_DIR="$PWD"
VENDOR="$IOS_DIR/Vendor"
XCFRAMEWORK="$VENDOR/LibTorrent.xcframework"
PINNED="3fb5883196f02108d3ae4bc712cc8b1dba620504"
# boost 头文件钉版：libtorrent 2.1.3（子模块
# 87b77c0）CMake 只要求 Boost::headers、
# >=1.69 不再链 system 库；1.90.0 是首个
# 有官方 nodocs 包的版本（71MB vs 全量
# 211MB），且早于该 libtorrent 版本近一年、
# 与 Xcode 26 clang 同期，兼容面最稳。
# URL 已 curl HEAD 实测 200，sha256 为
# 本地下载实算钉入，升级时三处同改
BOOST_VERSION="1.90.0"
BOOST_URL="https://archives.boost.io/release/1.90.0/source-nodocs/boost_1_90_0.tar.gz"
BOOST_SHA256="b572b87209b12f11c7fe999edbf768d691f8e151ef564f6507343299a830bcbd"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
stage() { echo "::notice::stage $(date +%H:%M:%S) $*"; }
trap 'echo "::error::libtorrent-script failed rc=$? line=$LINENO cmd=$BASH_COMMAND"' ERR

stage "libtorrent-start arch=$(uname -m) jobs=$JOBS"
if [ -d "$XCFRAMEWORK" ]; then
  echo "LibTorrent.xcframework 已存在（缓存），跳过构建"
  ls -lh "$XCFRAMEWORK"
  exit 0
fi

WORK="$(mktemp -d)"
echo "workdir: $WORK"

# 依赖：cmake + ninja（macos-26 镜像预装
# CMake 4.4.3 / Ninja 1.13.2，缺了才 brew
# 瓶子快装）；boost 不 brew（Intel 现编
# 整套库是 45 分钟超时的主因），下官方
# nodocs tarball 只解 boost/ 头目录
stage "deps-check"
if ! command -v cmake >/dev/null 2>&1; then
  brew install cmake
fi
if ! command -v ninja >/dev/null 2>&1; then
  brew install ninja
fi
cmake --version | head -n 1
ninja --version
xcodebuild -version

stage "boost-download $BOOST_VERSION"
BOOST_ROOT="$WORK/boost"
mkdir -p "$BOOST_ROOT/include" \
  "$BOOST_ROOT/lib/cmake/Boost-$BOOST_VERSION"
curl -fsSL --retry 3 -o "$WORK/boost.tar.gz" "$BOOST_URL"
echo "$BOOST_SHA256  $WORK/boost.tar.gz" | shasum -a 256 -c -
tar -xzf "$WORK/boost.tar.gz" -C "$BOOST_ROOT/include" \
  --strip-components=1 "boost_${BOOST_VERSION//./_}/boost"
rm -f "$WORK/boost.tar.gz"
test -f "$BOOST_ROOT/include/boost/version.hpp"
grep -m1 'BOOST_LIB_VERSION "' \
  "$BOOST_ROOT/include/boost/version.hpp"
# CMake>=3.30 移除 FindBoost 只认
# BoostConfig.cmake（runner CMake 4.4.3），
# 头文件包没有它，自写最小 config：只给
# libtorrent 要的 Boost::headers 接口目标
# 与版本变量（其 CMakeLists 以
# Boost_MINOR_VERSION<69 决定是否链
# system，变量缺失会误判）
cat > "$BOOST_ROOT/lib/cmake/Boost-$BOOST_VERSION/BoostConfig.cmake" <<'EOF'
get_filename_component(_boost_root
  "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
if(NOT TARGET Boost::headers)
  add_library(Boost::headers INTERFACE IMPORTED)
  set_target_properties(Boost::headers PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${_boost_root}/include")
endif()
set(Boost_FOUND TRUE)
set(Boost_VERSION "1.90.0")
set(Boost_MAJOR_VERSION 1)
set(Boost_MINOR_VERSION 90)
set(Boost_SUBMINOR_VERSION 0)
set(Boost_INCLUDE_DIRS "${_boost_root}/include")
EOF
cat > "$BOOST_ROOT/lib/cmake/Boost-$BOOST_VERSION/BoostConfigVersion.cmake" <<'EOF'
set(PACKAGE_VERSION "1.90.0")
if(PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
else()
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
  if(PACKAGE_VERSION VERSION_EQUAL PACKAGE_FIND_VERSION)
    set(PACKAGE_VERSION_EXACT TRUE)
  endif()
endif()
EOF
echo "boost: $BOOST_ROOT (headers only)"

stage "clone-pinned $PINNED"
git clone --filter=blob:none \
  https://github.com/XITRIX/LibTorrent-Swift.git \
  "$WORK/src"
git -C "$WORK/src" checkout "$PINNED"
git -C "$WORK/src" submodule update \
  --init --recursive --depth 1

stage "apply-patches"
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
- (void)clearPieceDeadlines;
- (void)connectPeer:(NSString *)host port:(NSInteger)port;""", 1)
header.write_text(text)

impl = src / "LibTorrent/Core/TorrentHandle/TorrentHandle.mm"
_impl_text = impl.read_text()
if "boost/asio/ip/address.hpp" not in _impl_text:
    _impl_text = "#import <boost/asio/ip/address.hpp>\n#import <libtorrent/socket.hpp>\n" + _impl_text
    impl.write_text(_impl_text)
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

- (void)connectPeer:(NSString *)host port:(NSInteger)port {
    // Lvguo #838: peers learned via system-network
    // tracker announce are injected here when
    // libtorrent's own tracker sockets are blocked.
    std::string hostStr = host.UTF8String ? host.UTF8String : "";
    [self performOperation:@"connectPeer" action:^(lt::torrent_handle const &handle) {
        boost::system::error_code ec;
        auto addr = boost::asio::ip::make_address(hostStr, ec);
        if (ec || port <= 0 || port > 65535) { return; }
        // 1.0.8: connect_peer on a removed/invalid
        // handle throws lt::system_error; uncaught
        // C++ exception across ObjC = instant crash
        // (boss 1.0.7 tap-play crash suspect). Never
        // let it escape.
        try {
            if (!handle.is_valid()) { return; }
            handle.connect_peer(lt::tcp::endpoint(addr, static_cast<unsigned short>(port)));
        } catch (...) { }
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
text = text.replace("TORRENT_USE_OPENSSL,",
    'TORRENT_DISABLE_ENCRYPTION,\n\t\t\t\t\t"TORRENT_USE_RTC=0",')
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

# 补丁 3：rasterbar 改直连 Ninja 预编 .a。
# 钉版 pbxproj 实查结构：子工程引用
# libtorrent-build/libtorrent.xcodeproj
# （D15147962），产品 proxy D151479E2
# （BUILT_PRODUCTS_DIR/libtorrent-rasterbar.a，
# 经 PBXContainerItemProxy D151479D2 指
# 向子工程 torrent-rasterbar 目标）链入
# Frameworks；Frameworks 组里另有同名
# 文件引用 D15147872（未被构建阶段引用）。
# 摘子工程/proxy/其 Products 组，构建
# 文件改指 D15147872 并把其路径改到
# Ninja 产物位置 libtorrent-build/
# libtorrent-rasterbar.a（<group> 相对
# 工程目录，父组 Frameworks/主组均无
# path）；LIBRARY_SEARCH_PATHS 里写死的
# libtorrent-build/Debug 一并改根目录
for section in ("PBXContainerItemProxy",
                "PBXReferenceProxy"):
    text, n = re.subn(
        r"/\* Begin " + section + r" section \*/.*?"
        r"/\* End " + section + r" section \*/\n",
        "", text, flags=re.S)
    assert n == 1, f"pbxproj {section} 段不存在，上游已变更"
text, n = re.subn(
    r"\t\t\tprojectReferences = \(.*?\);\n",
    "", text, flags=re.S)
assert n == 1, "pbxproj projectReferences 不存在，上游已变更"
text, n = re.subn(
    r"\t\tD15147972AE7BE56000407AE /\* Products \*/ = \{.*?\n\t\t\};\n",
    "", text, flags=re.S)
assert n == 1, "pbxproj 子工程 Products 组不存在，上游已变更"
# 删子工程文件引用定义与其在主组的条目
lines = [ln for ln in text.splitlines(keepends=True)
         if "D15147962AE7BE56000407AE" not in ln]
text = "".join(lines)
assert "libtorrent.xcodeproj" not in text, \
    "pbxproj 子工程引用未摘净"
assert "D151479E2AE7BE56000407AE" in text
text = text.replace(
    "fileRef = D151479E2AE7BE56000407AE",
    "fileRef = D15147872AE6C297000407AE")
assert "D151479E2AE7BE56000407AE" not in text, \
    "pbxproj proxy 引用未摘净"
old_ref = ('D15147872AE6C297000407AE /* libtorrent-rasterbar.a */'
           ' = {isa = PBXFileReference; explicitFileType = archive.ar;'
           ' path = "libtorrent-rasterbar.a";'
           ' sourceTree = BUILT_PRODUCTS_DIR; };')
new_ref = ('D15147872AE6C297000407AE /* libtorrent-rasterbar.a */'
           ' = {isa = PBXFileReference; explicitFileType = archive.ar;'
           ' path = "libtorrent-build/libtorrent-rasterbar.a";'
           ' sourceTree = "<group>"; };')
assert old_ref in text, "pbxproj rasterbar 文件引用锚点不存在，上游已变更"
text = text.replace(old_ref, new_ref, 1)
text = text.replace("$(PROJECT_DIR)/libtorrent-build/Debug",
                    "$(PROJECT_DIR)/libtorrent-build")
pbxproj.write_text(text)
# Package.resolved 钉的是已摘掉的 OpenSSL 包，
# 留着会让 Xcode 继续按它解析，一并删
resolved = (src / "LibTorrent.xcodeproj/project.xcworkspace"
            / "xcshareddata/swiftpm/Package.resolved")
resolved.unlink(missing_ok=True)
# 补丁 4：找节点口径（1.0.4，日记 #827
# 节点恒 0）。桥 settingsPack 只写了它暴露
# 的字段，其余 libtorrent 默认里有三处对
# 磁力找节点是致命的：
# - announce_to_all_trackers/tiers 默认
#   false：magnet 里 20+ tracker 各占一
#   tier 时只 announce 第一 tier 一个，
#   它被拦/超时（UDP tracker 超时以分钟
#   计）其余 tracker 根本不试，等于没补
# - dht_bootstrap_nodes 默认只有一个
#   dht.libtorrent.org:25401，该域名/
#   UDP 被拦 DHT 永不 bootstrap
# - tracker 超时默认偏长，死 tracker
#   拖住 tier 轮换
# 在 settingsPack return 前注入：全
# tracker 全 tier 并行 announce、DHT
# bootstrap 扩到多个公共节点、tracker
# 完成/接收超时收紧、连接上限抬高
settings_mm = src / "LibTorrent/Core/SessionSettings/SessionSettings.mm"
text = settings_mm.read_text()
anchor = "    return settings;\n}"
assert anchor in text, "SessionSettings.mm return 锚点不存在，上游已变更"
injection = """    // Lvguo 1.0.4 peer discovery (diary #827: peers stuck at 0)
    settings.set_bool(lt::settings_pack::announce_to_all_trackers, true);
    settings.set_bool(lt::settings_pack::announce_to_all_tiers, true);
    settings.set_bool(lt::settings_pack::prefer_udp_trackers, false);
    settings.set_str(lt::settings_pack::dht_bootstrap_nodes,
        "dht.libtorrent.org:25401,router.bittorrent.com:6881,"
        "router.utorrent.com:6881,dht.transmissionbt.com:6881,"
        "router.bitcomet.com:6881,dht.aelitis.com:6881");
    settings.set_int(lt::settings_pack::tracker_completion_timeout, 15);
    settings.set_int(lt::settings_pack::tracker_receive_timeout, 10);
    // Lvguo 1.0.5 connection audit: 400 was
    // aggressive for a phone (NAT table, heat,
    // handshake churn) and past ~150 peers a
    // single streaming torrent gains nothing.
    // 200 keeps full speed headroom. Upload is
    // capped at 2 MB/s: unlimited upload
    // saturates the uplink (bufferbloat hurts
    // download ACKs) and burns cellular data,
    // while 2 MB/s is plenty for tit-for-tat.
    settings.set_int(lt::settings_pack::connections_limit, 200);
    settings.set_int(lt::settings_pack::max_peerlist_size, 1000);
    settings.set_int(lt::settings_pack::connection_speed, 50);
    settings.set_int(lt::settings_pack::upload_rate_limit, 2 * 1024 * 1024);
    settings.set_int(lt::settings_pack::peer_connect_timeout, 10);

"""
text = text.replace(anchor, injection + anchor, 1)
settings_mm.write_text(text)
print("patches applied")
PYEOF

# libtorrent 本体 Ninja 并行预编到
# libtorrent-build/（补丁 3 已把桥 pbxproj
# 的 rasterbar 引用改指此目录根的
# libtorrent-rasterbar.a，Ninja 单配置
# 产物正落构建根）。交叉口径：iOS 系统
# + iphoneos sysroot + arm64 + 部署目标
# 15.0 与桥框架一致。MinSizeRel=-Os；
# CXX_FLAGS 不写优化级——旧 Release+-O0
# 写法实际被配置级 -O3 覆盖（后写胜），
# 是超时一头；-g0 去调试信息减体积/耗时
stage "cmake-configure ninja"
# Ninja 交叉 iOS：sysroot 给 xcrun 实路径
# （裸 iphoneos 名只有 Xcode 生成器认）；
# try_compile 只编静态库不链可执行文件
# （iOS arm64 链接探针无签名必挂）；
# Boost_DIR 直指自写 config 目录
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "sdk: $SDK_PATH"
cmake -S "$WORK/src/Thirdparty/libtorrent" \
  -B "$WORK/src/libtorrent-build" \
  -G Ninja \
  -DCMAKE_BUILD_TYPE=MinSizeRel \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="$SDK_PATH" \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
  -DBoost_DIR="$BOOST_ROOT/lib/cmake/Boost-$BOOST_VERSION" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_CXX_STANDARD=17 \
  -DBUILD_SHARED_LIBS=OFF \
  -Ddeprecated-functions=OFF \
  -Dwebtorrent=OFF \
  -Dencryption=OFF \
  -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_LibGcrypt=ON \
  -DCMAKE_PREFIX_PATH="$BOOST_ROOT" \
  -DBoost_ROOT="$BOOST_ROOT" \
  -DCMAKE_CXX_FLAGS="-DTORRENT_HAVE_MMAP=0 -DNDEBUG -g0" \
  2>&1 | tee "$WORK/cmake-configure.log"
CMAKE_RC=${PIPESTATUS[0]}
if [ "$CMAKE_RC" != "0" ]; then
  grep -E "CMake Error|error:|FAILED" -A 4 \
    "$WORK/cmake-configure.log" | head -n 40 | \
    while IFS= read -r line; do
      echo "::error::cmake-configure: $line"
    done || true
  tail -n 40 "$WORK/cmake-configure.log"
  exit 1
fi

stage "ninja-build libtorrent jobs=$JOBS"
cmake --build "$WORK/src/libtorrent-build" \
  --target torrent-rasterbar -j "$JOBS" \
  2>&1 | tee "$WORK/ninja-build.log"
NINJA_RC=${PIPESTATUS[0]}
if [ "$NINJA_RC" != "0" ]; then
  grep -E "error:|FAILED" "$WORK/ninja-build.log" | \
    head -n 20 | while IFS= read -r line; do
      echo "::error::ninja-build: $line"
    done || true
  tail -n 40 "$WORK/ninja-build.log"
  exit 1
fi
RASTERBAR_PREBUILT="$WORK/src/libtorrent-build/libtorrent-rasterbar.a"
if [ ! -f "$RASTERBAR_PREBUILT" ]; then
  echo "::error::Ninja 产物不在预期位置 $RASTERBAR_PREBUILT"
  find "$WORK/src/libtorrent-build" -name "*.a" | head -n 20
  exit 1
fi
ls -lh "$RASTERBAR_PREBUILT"
lipo -info "$RASTERBAR_PREBUILT" || true
stage "ninja-build-done"

# 编桥框架（静态形态：链进主程序，不需嵌入
# Frameworks，侧载重签少一处动态库签名面；
# 同一 CI 工具链编框架与 App，swiftmodule
# 非 resilient 也能 import）。模块验证器关：
# 上游开着它编的是动态框架，静态形态下
# 验证器多一处无谓失败面，头文件问题消费
# 侧编译照样会报
stage "bridge-xcodebuild jobs=$JOBS"
xcodebuild build -parallelizeTargets -jobs "$JOBS" \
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
  GCC_OPTIMIZATION_LEVEL=0 SWIFT_OPTIMIZATION_LEVEL=-Onone \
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
stage "merge-rasterbar"
nm -gU "$FRAMEWORK/LibTorrent" > "$WORK/nm.txt" 2>/dev/null || true
if ! grep -q "libtorrent7session" "$WORK/nm.txt"; then
  RASTERBAR="$RASTERBAR_PREBUILT"
  [ -f "$RASTERBAR" ] || RASTERBAR=""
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

stage "create-xcframework"
mkdir -p "$VENDOR"
rm -rf "$XCFRAMEWORK"
if ! xcodebuild -create-xcframework \
  -framework "$FRAMEWORK" \
  -output "$XCFRAMEWORK" 2>&1 | tee "$WORK/xcf.log"; then
  echo "::error::create-xcframework failed, manual assembly fallback"
  grep -iE "error|failed" "$WORK/xcf.log" | head -n 10 | \
    while IFS= read -r line; do echo "::error::xcf: $line"; done || true
  tail -n 20 "$WORK/xcf.log" || true
  rm -rf "$XCFRAMEWORK"
  mkdir -p "$XCFRAMEWORK/ios-arm64"
  cp -R "$FRAMEWORK" "$XCFRAMEWORK/ios-arm64/LibTorrent.framework"
  cat > "$XCFRAMEWORK/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>LibraryIdentifier</key>
			<string>ios-arm64</string>
			<key>LibraryPath</key>
			<string>LibTorrent.framework</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>ios</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
PLIST
fi
ls -lh "$XCFRAMEWORK"
find "$XCFRAMEWORK" -maxdepth 3 | head -n 20
stage "libtorrent-done"
echo "LibTorrent.xcframework 构建完成"
