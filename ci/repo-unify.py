#!/usr/bin/env python3
"""绿果主仓库一期二期统一重组 + 三端版本号 1.0.0.0（内部号 +1）。
幂等护栏：目标已存在/源缺失即报错退出，不硬干。
不动 module-config/、source-optimizer/、altstore 两文件内容。
"""
import json, os, re, subprocess, sys

def run(*a): subprocess.run(a, check=True)
def sh(*a): return subprocess.check_output(a, text=True)

for src in ["ios-native", "android-native", "beta-channel", "lib", "native"]:
    if not os.path.isdir(src): sys.exit(f"ABORT 源目录缺失: {src}")
for dst in ["apps", "archive", "docs", "tools", "release-manifest.json"]:
    if os.path.exists(dst): sys.exit(f"ABORT 目标已存在(已重组?): {dst}")

# ---- 读现版本号（护栏：与审计值不符就停）----
gradle = open("android-native/app/build.gradle.kts").read()
pbx = open("ios-native/LvguoNative.xcodeproj/project.pbxproj").read()
assert 'versionCode = 478' in gradle and 'versionName = "2.9.81"' in gradle
assert 'versionCode = 10096' in gradle and 'versionName = "1.0.95"' in gradle
assert pbx.count("CURRENT_PROJECT_VERSION = 243;") >= 1
assert pbx.count("MARKETING_VERSION = 2.7.0;") >= 1

# ---- 目录移动 ----
os.makedirs("apps"); os.makedirs("archive/flutter-legacy"); os.makedirs("docs"); os.makedirs("tools")
run("git", "mv", "ios-native", "apps/ios")
run("git", "mv", "android-native", "apps/android")
for d in ["lib", "ios", "android", "macos", "windows", "packages", "assets", "test"]:
    run("git", "mv", d, f"archive/flutter-legacy/{d}")
for f in ["pubspec.yaml", "pubspec.lock", "analysis_options.yaml", "devtools_options.yaml", ".metadata"]:
    run("git", "mv", f, f"archive/flutter-legacy/{f}")
os.makedirs("archive/flutter-legacy/scripts")
for f in sorted(os.listdir("scripts")):
    if f in ("resize_window.ps1", "tv_remote.ps1", "brand_icon.png.b64"):
        run("git", "mv", f"scripts/{f}", f"tools/{f}")
    else:
        run("git", "mv", f"scripts/{f}", f"archive/flutter-legacy/scripts/{f}")
os.rmdir("scripts")
run("git", "mv", "native", "archive/go-core")
run("git", "mv", "beta-channel", "ci/beta")
for f in ["README-LVGUO.md", "DEVELOPMENT.md", "RELEASE.md", "module-profile-spec.md"]:
    run("git", "mv", f, f"docs/{f}")
# workflow 文件 token 无权改删：留兼容软链接，现有 CI 路径继续可用
for link, target in [("ios-native", "apps/ios"), ("android-native", "apps/android"), ("beta-channel", "ci/beta")]:
    os.symlink(target, link)

# ---- 文本引用更新（保留区；archive/module-config/source-optimizer/CHANGELOG/altstore 除外）----
REPL = [
    ("ios-native", "apps/ios"), ("android-native", "apps/android"),
    ("beta-channel", "ci/beta"),
    ("](DEVELOPMENT.md)", "](docs/DEVELOPMENT.md)"),
    ("`DEVELOPMENT.md`", "`docs/DEVELOPMENT.md`"),
    ("ios/Runner/Assets.xcassets", "archive/flutter-legacy/ios/Runner/Assets.xcassets"),
]
skip_dirs = {".git", "archive", "module-config", "source-optimizer", ".github", "apps"} if False else {".git", "archive", "module-config", "source-optimizer"}
for root, dirs, files in os.walk("."):
    dirs[:] = [d for d in dirs if d not in skip_dirs]
    for fn in files:
        p = os.path.join(root, fn)
        if fn in ("CHANGELOG.md", "altstore-source.json", "altstore-source-cn.json", "repo-unify.py"): continue
        if "/.github/workflows/" in p.replace(os.sep, "/") or p.startswith("./.github/workflows/"): continue
        if fn.endswith((".png", ".jpg", ".zip", ".b64", ".keystore", ".ico")): continue
        try: s = open(p, encoding="utf-8").read()
        except (UnicodeDecodeError, IsADirectoryError): continue
        o = s
        for a, b in REPL: s = s.replace(a, b)
        if s != o: open(p, "w", encoding="utf-8").write(s)

def edit(path, pairs):
    s = open(path, encoding="utf-8").read()
    for a, b in pairs:
        if a not in s: sys.exit(f"ABORT {path} 未找到预期文本: {a[:80]}")
        s = s.replace(a, b)
    open(path, "w", encoding="utf-8").write(s)

# ---- 版本号：对外 1.0.0.0（iOS 包内三段 1.0.0），内部号 +1 可覆盖 ----
edit("apps/android/app/build.gradle.kts", [
    ("versionCode = 478", "versionCode = 479"),
    ('versionName = "2.9.81"', 'versionName = "1.0.0.0"'),
    ("versionCode = 10096", "versionCode = 10097"),
    ('versionName = "1.0.95"', 'versionName = "1.0.0.0"'),
])
edit("apps/ios/LvguoNative.xcodeproj/project.pbxproj", [
    ("CURRENT_PROJECT_VERSION = 243;", "CURRENT_PROJECT_VERSION = 244;"),
    # Apple CFBundleShortVersionString 规范为三段整数，对外统一版 1.0.0.0 在 iOS 包内写 1.0.0
    ("MARKETING_VERSION = 2.7.0;", "MARKETING_VERSION = 1.0.0;"),
])

# ---- Android 更新检查：四段版解析 + 新纪元判新（1.0.0.x 高于旧三段 2.9.81/1.0.95）----
uc = "apps/android/app/src/main/java/com/lvguo/video/data/UpdateChecker.kt"
s = open(uc, encoding="utf-8").read()
old_parse = '''    fun parseVersion(raw: String): List<Int>? {
        val match = Regex("""^(\\d+)\\.(\\d+)\\.(\\d+)(?:\\+(\\d+))?$""")
            .matchEntire(raw.trim()) ?: return null
        // toIntOrNull：镜像返回超大数字段时判无效，不抛异常崩检查
        return listOf(
            match.groupValues[1].toIntOrNull() ?: return null,
            match.groupValues[2].toIntOrNull() ?: return null,
            match.groupValues[3].toIntOrNull() ?: return null,
            match.groupValues[4].toIntOrNull() ?: 0,
        )
    }

    fun compareVersions(a: String, b: String): Int {
        val left = parseVersion(a) ?: return -1
        val right = parseVersion(b) ?: return 1
        for (i in left.indices) {
            if (left[i] != right[i]) return left[i].compareTo(right[i])
        }
        return 0
    }'''
new_parse = '''    // 2026-12-24 版本纪元切换：对外版统一 1.0.0.0（四段），
    // 内部 versionCode 只增不重置（手机 479 / TV 10097）保证
    // 系统可覆盖安装。四段版整体高于旧三段版（手机 2.9.81、
    // TV 1.0.95），判新认纪元+段位，不因 1.0.0.0 数值小误判降级。
    fun parseVersion(raw: String): List<Int>? {
        val match = Regex(
            """^(\\d+)\\.(\\d+)\\.(\\d+)(?:\\.(\\d+))?(?:\\+(\\d+))?$""",
        ).matchEntire(raw.trim()) ?: return null
        // toIntOrNull：镜像返回超大数字段时判无效，不抛异常崩检查
        return listOf(
            match.groupValues[1].toIntOrNull() ?: return null,
            match.groupValues[2].toIntOrNull() ?: return null,
            match.groupValues[3].toIntOrNull() ?: return null,
            match.groupValues[4].toIntOrNull() ?: 0,
            match.groupValues[5].toIntOrNull() ?: 0,
        )
    }

    /** 四段版=新纪元；旧三段版恒低于任何四段版。 */
    private fun isNewEpoch(raw: String): Boolean =
        Regex("""^\\d+\\.\\d+\\.\\d+\\.\\d+(?:\\+\\d+)?$""")
            .matches(raw.trim())

    fun compareVersions(a: String, b: String): Int {
        val left = parseVersion(a) ?: return -1
        val right = parseVersion(b) ?: return 1
        val ea = isNewEpoch(a); val eb = isNewEpoch(b)
        if (ea != eb) return if (ea) 1 else -1
        for (i in left.indices) {
            if (left[i] != right[i]) return left[i].compareTo(right[i])
        }
        return 0
    }'''
if old_parse not in s: sys.exit("ABORT UpdateChecker parseVersion 原文不符")
open(uc, "w", encoding="utf-8").write(s.replace(old_parse, new_parse))

ud = "apps/android/app/src/main/java/com/lvguo/video/data/UpdateDownloader.kt"
edit(ud, [("if (expected.take(3) != actual.take(3)) return false",
           "if (expected.take(4) != actual.take(4)) return false"),
          ("if (expected[3] > 0 && actual[3] > 0 &&\n            expected[3] != actual[3]",
           "if (expected[4] > 0 && actual[4] > 0 &&\n            expected[4] != actual[4]")])

# ---- 发布脚本：四段版格式 + latest 不被旧版 sort -V 挡住 ----
edit("ci/publish-release.sh", [
    ("grep -qE '^[0-9]+\\.[0-9]+\\.[0-9]+$'",
     "grep -qE '^[0-9]+\\.[0-9]+\\.[0-9]+(\\.[0-9]+)?$'"),
    ("""if [ -n "$CURRENT_VER" ] && [ "$CURRENT_VER" != "$VERSION" ] && \\""",
     """# 版本纪元切换：四段版（1.0.0.0 起）恒新于旧三段版，
# sort -V 会把 2.9.81 排在 1.0.0.0 前面，四段版跳过此守卫
if [ -n "$CURRENT_VER" ] && [ "$CURRENT_VER" != "$VERSION" ] && \\
   ! printf '%s' "$VERSION" | grep -qE '^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$' && \\"""),
])

# ---- iOS 发布脚本通用化：版本/构建/tag 从包与 manifest 读，不再写死 2.7.0/242 ----
p = "ci/publish-ios-release.sh"; s = open(p, encoding="utf-8").read()
if "2.7.0" not in s:
    s = '#!/usr/bin/env bash\n# iOS 244: fetch successful build-ios run artifacts (ubuntu, no mac queue),\n# verify build from Info.plist, upload dual IPA to v1.0.0.0 Release,\n# update AltStore sources size/build and commit back.\nset -euo pipefail\nREPO="${REPO:?}"; RUN_ID="${IOS_RUN_ID:?}"; EXPECT_BUILD="${EXPECT_BUILD:-244}"\nWORK="$(mktemp -d)"; mkdir -p "$WORK/out"\nIDS=$(gh api "repos/$REPO/actions/runs/$RUN_ID/artifacts" --jq \'.artifacts[] | select(.name=="lvguo-native-ios-unsigned" and .expired==false) | .id\')\necho "artifact ids: $IDS"\ntest -n "$IDS"\nID=$(echo "$IDS" | head -1)\ngh api "repos/$REPO/actions/artifacts/$ID/zip" > "$WORK/ios.zip"\nunzip -o -q "$WORK/ios.zip" -d "$WORK/ios"\nfind "$WORK/ios" -type f | sort\ncp "$WORK/ios/lvguo-native-unsigned.ipa" "$WORK/out/lvguo-1.0.0-ios-unsigned.ipa"\ncp "$WORK/ios/lvguo-native-unsigned-noext.ipa" "$WORK/out/lvguo-1.0.0-ios-unsigned-noext.ipa"\npython3 - "$WORK/out" "$EXPECT_BUILD" <<\'PY\'\nimport hashlib, json, os, plistlib, sys, zipfile, datetime\nout, expect = sys.argv[1], int(sys.argv[2])\ndef info_of(p):\n    with zipfile.ZipFile(p) as z:\n        names=z.namelist()\n        plist=[n for n in names if n.startswith(\'Payload/\') and n.endswith(\'.app/Info.plist\')][0]\n        return plistlib.loads(z.read(plist)), names\nfull=os.path.join(out,\'lvguo-1.0.0-ios-unsigned.ipa\')\nnoext=os.path.join(out,\'lvguo-1.0.0-ios-unsigned-noext.ipa\')\ninfo,names=info_of(full); info2,names2=info_of(noext)\nprint(\'full\',info[\'CFBundleShortVersionString\'],info[\'CFBundleVersion\'],\'appex\',any(\'.appex/\' in n for n in names))\nprint(\'noext\',info2[\'CFBundleShortVersionString\'],info2[\'CFBundleVersion\'],\'appex\',any(\'.appex/\' in n for n in names2))\nassert int(info[\'CFBundleVersion\'])==expect and int(info2[\'CFBundleVersion\'])==expect\nassert any(\'.appex/\' in n for n in names) and not any(\'.appex/\' in n for n in names2)\nfor p in (full,noext):\n    print(os.path.basename(p), os.path.getsize(p), hashlib.sha256(open(p,\'rb\').read()).hexdigest())\nsize=os.path.getsize(noext)\nentry={\n "buildVersion":str(expect),\n "date":datetime.date.today().isoformat(),\n "downloadURL":"https://github.com/chengbut/lvguo-video/releases/download/v1.0.0.0/lvguo-1.0.0-ios-unsigned-noext.ipa",\n "localizedDescription":f"1.0.0.0({expect})：三端版本号统一 1.0.0.0（iOS 包内三段 1.0.0），内部构建号递增可覆盖更新；仓库结构统一 apps/ios、apps/android。CI双包挂Release实下载读回。真机未验",\n "size":size,"version":"1.0.0"}\nfor fn,prefix in [(\'altstore-source.json\',\'\'),(\'altstore-source-cn.json\',\'https://gh-proxy.com/\')]:\n    d=json.load(open(fn)); vs=d[\'apps\'][0][\'versions\']\n    e=dict(entry); e[\'downloadURL\']=prefix+entry[\'downloadURL\']\n    vs=[v for v in vs if v.get(\'buildVersion\')!=str(expect)]\n    d[\'apps\'][0][\'versions\']=[e]+vs\n    json.dump(d,open(fn,\'w\'),ensure_ascii=False,indent=2); open(fn,\'a\').write(\'\\n\')\n    print(fn,\'updated size\',size)\nPY\ngh release upload v1.0.0.0 --repo "$REPO" --clobber "$WORK/out/lvguo-1.0.0-ios-unsigned.ipa" "$WORK/out/lvguo-1.0.0-ios-unsigned-noext.ipa"\ngh release view v1.0.0.0 --repo "$REPO" --json assets --jq \'.assets[] | "\\(.name) \\(.size) \\(.digest)"\'\n'
    open(p, "w", encoding="utf-8").write(s)
    s = open(p, encoding="utf-8").read()
s = s.replace('EXPECT_BUILD="${EXPECT_BUILD:-242}"', 'EXPECT_BUILD="${EXPECT_BUILD:-244}"')
s = s.replace('cp "$WORK/ios/lvguo-native-unsigned.ipa" "$WORK/out/lvguo-2.7.0-ios-unsigned.ipa"',
              'cp "$WORK/ios/lvguo-native-unsigned.ipa" "$WORK/out/lvguo-1.0.0-ios-unsigned.ipa"')
s = s.replace('cp "$WORK/ios/lvguo-native-unsigned-noext.ipa" "$WORK/out/lvguo-2.7.0-ios-unsigned-noext.ipa"',
              'cp "$WORK/ios/lvguo-native-unsigned-noext.ipa" "$WORK/out/lvguo-1.0.0-ios-unsigned-noext.ipa"')
s = s.replace("lvguo-2.7.0-ios-unsigned", "lvguo-1.0.0-ios-unsigned")
s = s.replace("releases/download/v2.7.0/", "releases/download/v1.0.0.0/")
s = s.replace('f"2.7.0({expect})：首页横版大海报两列横卡、账号页压缩、腾讯试看直达、动效补齐、导航播放缩小、我的页对齐安卓470、竖屏播放匀间距。CI双包挂Release实下载读回。真机未验"',
              'f"1.0.0.0({expect})：三端版本号统一 1.0.0.0（iOS 包内三段 1.0.0），内部构建号递增可覆盖更新；仓库结构统一 apps/ios、apps/android。CI双包挂Release实下载读回。真机未验"')
s = s.replace('"size":size,"version":"2.7.0"', '"size":size,"version":"1.0.0"')
s = s.replace("gh release upload v2.7.0", "gh release upload v1.0.0.0")
s = s.replace("gh release view v2.7.0", "gh release view v1.0.0.0")
s = s.replace("# iOS 242: fetch", "# iOS 244: fetch")
s = s.replace("upload dual IPA to v2.7.0 Release", "upload dual IPA to v1.0.0.0 Release")
if "2.7.0" in s: sys.exit("ABORT publish-ios-release.sh 仍残留 2.7.0")
open(p, "w", encoding="utf-8").write(s)

# ---- release-manifest.json + docs 契约 + README 结构段 ----
manifest = {
  "externalVersion": "1.0.0.0",
  "rule": "三端对外版本号统一 1.0.0.0 为起点；三端同从 1.0.0.0 起步，之后各端独立计数、改谁谁递增（只改 iOS 就只有 iOS 升 1.0.0.1，安卓/TV 不动；改安卓只升安卓，改 TV 只升 TV，不锁步同号）；每端末位 +1：1.0.0.1、1.0.0.2……1.0.0.9，满 10 进位 1.0.1.0，每段 0-9 十进制进位。内部递增号绝不重置、每版各自 +1，保证系统判升级可覆盖安装。iOS 包内 CFBundleShortVersionString 按 Apple 三段规范写前三段（如 1.0.0），判新认 build。",
  "nextVersionPerPlatform": {"ios": "1.0.0.1", "android": "1.0.0.1", "tv": "1.0.0.1"},
  "ios": {"version": "1.0.0.0", "bundleShortVersion": "1.0.0", "build": 244, "previous": "2.7.0 (243)"},
  "android": {"versionName": "1.0.0.0", "versionCode": 479, "previous": "2.9.81 (478)"},
  "tv": {"versionName": "1.0.0.0", "versionCode": 10097, "previous": "1.0.95 (10096)"},
  "updated": "2026-12-24",
}
open("release-manifest.json", "w", encoding="utf-8").write(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")

open("docs/CONTRACT.md", "w", encoding="utf-8").write(
"""# 三端共用契约（统一登记）

- 对外版本号：三端统一 `1.0.0.0` 为起点（2026-12-24 起）；之后各端独立计数、改谁谁递增（只改哪端哪端升，另两端不动，不锁步同号）；每端末位 +1：`1.0.0.1`、`1.0.0.2`……`1.0.0.9`，满 10 进位 `1.0.1.0`，每段 0-9 十进制进位。内部号只增不重置
  （iOS build 244 / 安卓 versionCode 479 / TV 10097），覆盖更新靠内部号。
- iOS 包内 `CFBundleShortVersionString` 按 Apple 三段规范写 `1.0.0`，
  AltStore 源 version 同三段、buildVersion 判新。
- 源模块契约：见 `docs/module-profile-spec.md`；模块清单
  `module-config/modules.json` 路径与直链不变，更新走 catalog_guard。
- 同步/日记/更新检查判新一律认内部构建号，不认对外版本号大小；
  安卓四段版为新纪元，恒高于旧三段版。
- Go 核心已归档 `archive/go-core/`，其模块 manifest/更新协议与
  Swift/Kotlin 两端实现同构，改协议先改本文与 module-profile-spec。
""")

readme = open("README.md", encoding="utf-8").read()
section = """
## 仓库结构（2026-12-24 统一）

- `apps/ios/`：iOS 原生版（Swift）；`apps/android/`：安卓手机 + TV（Kotlin 同工程双 flavor）
- `module-config/`：源模块包与清单（公开直链不变）；`source-optimizer/`：源巡检自愈
- `ci/`：发布脚本（`ci/beta/` 内测）；`docs/`：开发/发布/契约文档；`tools/`：桌面小工具
- `archive/flutter-legacy/`：旧 Flutter 线归档；`archive/go-core/`：旧 Go 核心归档
- 版本登记：`release-manifest.json`（三端对外统一 1.0.0.0，内部号递增可覆盖）
"""
if "仓库结构（2026-12-24 统一）" not in readme:
    readme = readme.replace("## 功能", section.strip() + "\n\n## 功能", 1)
open("README.md", "w", encoding="utf-8").write(readme)

# ---- 校验 ----
run("git", "add", "-A")
changed = sh("git", "diff", "--cached", "--name-only").splitlines()
bad = [c for c in changed if c.startswith(("module-config/", "source-optimizer/"))
       or c in ("altstore-source.json", "altstore-source-cn.json")]
if bad: sys.exit(f"ABORT 白名单外变更: {bad[:10]}")
for pat in ["ios-native", "android-native", "beta-channel"]:
    out = subprocess.run(["git", "grep", "-l", pat, "--", ".", ":(exclude)archive",
                          ":(exclude)module-config", ":(exclude)source-optimizer",
                          ":(exclude)CHANGELOG.md", ":(exclude).github/workflows",
                          ":(exclude)ci/repo-unify.py"], capture_output=True, text=True).stdout.strip()
    if out: sys.exit(f"ABORT 残留引用 {pat}: {out}")
print(f"OK 重组完成，变更文件 {len(changed)}，白名单校验通过，无残留旧路径引用")
