#!/usr/bin/env bash
# Fetch beta CI artifacts, rename to beta-isolated asset names, compute
# exact size/sha256, create/update a DRAFT prerelease (tag beta-235),
# and write beta-channel/beta-packages.json.
#
# Draft ONLY (2026-12-23, owner decision reversing public beta):
# beta packages must never be publicly downloadable. The public
# Enzonic manifest must not expose beta direct links, and this
# GitHub release must stay draft (invisible to unauthenticated
# readers). Beta is served only by lvguo-sync to entitled accounts
# (owner) via short-lived signed /update/download links.
# Stable packages/manifest are untouched by this script.
set -euo pipefail

REPO="${REPO:?REPO unset}"

# Close the public source FIRST, before fetching artifacts, so the
# release goes draft even if artifact retention has expired.
TAG='beta-235'
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "release $TAG exists, forcing draft (close public beta)"
  gh release edit "$TAG" --repo "$REPO" --draft=true --prerelease
fi

WORK="$(mktemp -d)"
mkdir -p "$WORK/out"

fetch_artifact() {
  local id="$1" dest="$2"
  gh api "repos/$REPO/actions/artifacts/$id/zip" > "$WORK/$dest.zip"
  mkdir -p "$WORK/$dest"
  unzip -o -q "$WORK/$dest.zip" -d "$WORK/$dest"
  find "$WORK/$dest" -type f | sort
}

echo '== iOS artifact =='
fetch_artifact "$IOS_ARTIFACT_ID" ios
IOS_SRC="$(find "$WORK/ios" -name '*noext*.ipa' | head -1)"
test -n "$IOS_SRC"
cp "$IOS_SRC" "$WORK/out/lvguo-ios-beta.ipa"

echo '== Android phone artifact =='
fetch_artifact "$ANDROID_ARTIFACT_ID" android
AND_SRC="$(find "$WORK/android" -name '*.apk' | head -1)"
test -n "$AND_SRC"
cp "$AND_SRC" "$WORK/out/lvguo-android-beta.apk"

echo '== TV artifact =='
fetch_artifact "$TV_ARTIFACT_ID" tv
TV_SRC="$(find "$WORK/tv" -name '*.apk' | head -1)"
test -n "$TV_SRC"
cp "$TV_SRC" "$WORK/out/lvguo-tv-beta.apk"

python3 - "$WORK/out" <<'PY'
import hashlib, json, os, plistlib, sys, zipfile
out = sys.argv[1]

def meta(fname, version, build):
    p = os.path.join(out, fname)
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return {"version": version, "build": build, "file": fname,
            "size": os.path.getsize(p), "sha256": h.hexdigest()}

# Verify iOS build from the package itself.
with zipfile.ZipFile(os.path.join(out, 'lvguo-ios-beta.ipa')) as z:
    plist_name = [n for n in z.namelist()
                  if n.startswith('Payload/') and n.endswith('.app/Info.plist')][0]
    info = plistlib.loads(z.read(plist_name))
ios_build = int(info['CFBundleVersion'])
ios_version = info['CFBundleShortVersionString']
print(f"iOS package: version={ios_version} build={ios_build}")
assert ios_build == 235, ios_build

data = {
    "beta": {
        "ios": meta('lvguo-ios-beta.ipa', ios_version, ios_build),
        "android": meta('lvguo-android-beta.apk', '2.9.61', 458),
        "tv": meta('lvguo-tv-beta.apk', '1.0.92', 10093),
    },
    "source": {
        "ios_run": 50978254416, "ios_artifact_id": int(os.environ['IOS_ARTIFACT_ID']),
        "android_run": 50980478482,
        "android_artifact_id": int(os.environ['ANDROID_ARTIFACT_ID']),
        "tv_artifact_id": int(os.environ['TV_ARTIFACT_ID']),
        "release_tag": "beta-235", "release_state": "draft-prerelease",
    },
}
os.makedirs('beta-channel', exist_ok=True)
with open('beta-channel/beta-packages.json', 'w') as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write('\n')
print(json.dumps(data, indent=2))
if os.environ.get('GITHUB_STEP_SUMMARY'):
    with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as f:
        f.write('## Beta packages\n```json\n' + json.dumps(data, indent=2) + '\n```\n')
PY

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "release $TAG exists, uploading assets (clobber, stays draft)"
  gh release upload "$TAG" "$WORK/out/"* --repo "$REPO" --clobber
else
  gh release create "$TAG" "$WORK/out/"* --repo "$REPO" \
    --draft --prerelease \
    --target native-rewrite \
    --title '绿果内测 beta-235 (iOS 235 / 安卓 458 / TV 10093)' \
    --notes '内测包：仅内测账号（老板）经 lvguo-sync 签名短期链接下发。本 release 恒为 draft，禁止公开；公开 manifest 禁止暴露 beta 直链。'
fi
# NEVER publish: keep draft so unauthenticated readers and the
# public mirror manifest cannot expose beta direct links.
gh release edit "$TAG" --repo "$REPO" --draft=true --prerelease
gh release view "$TAG" --repo "$REPO" --json tagName,isDraft,isPrerelease,url,assets \
  --jq '{tag:.tagName,draft:.isDraft,prerelease:.isPrerelease,url:.url,assets:[.assets[]|{name,size,digest}]}'
