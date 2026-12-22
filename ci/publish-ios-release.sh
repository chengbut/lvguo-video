#!/usr/bin/env bash
# iOS 242: fetch successful build-ios run artifacts (ubuntu, no mac queue),
# verify build from Info.plist, upload dual IPA to v2.7.0 Release,
# update AltStore sources size/build and commit back.
set -euo pipefail
REPO="${REPO:?}"; RUN_ID="${IOS_RUN_ID:?}"; EXPECT_BUILD="${EXPECT_BUILD:-242}"
WORK="$(mktemp -d)"; mkdir -p "$WORK/out"
IDS=$(gh api "repos/$REPO/actions/runs/$RUN_ID/artifacts" --jq '.artifacts[] | select(.name=="lvguo-native-ios-unsigned" and .expired==false) | .id')
echo "artifact ids: $IDS"
test -n "$IDS"
ID=$(echo "$IDS" | head -1)
gh api "repos/$REPO/actions/artifacts/$ID/zip" > "$WORK/ios.zip"
unzip -o -q "$WORK/ios.zip" -d "$WORK/ios"
find "$WORK/ios" -type f | sort
cp "$WORK/ios/lvguo-native-unsigned.ipa" "$WORK/out/lvguo-2.7.0-ios-unsigned.ipa"
cp "$WORK/ios/lvguo-native-unsigned-noext.ipa" "$WORK/out/lvguo-2.7.0-ios-unsigned-noext.ipa"
python3 - "$WORK/out" "$EXPECT_BUILD" <<'PY'
import hashlib, json, os, plistlib, sys, zipfile, datetime
out, expect = sys.argv[1], int(sys.argv[2])
def info_of(p):
    with zipfile.ZipFile(p) as z:
        names=z.namelist()
        plist=[n for n in names if n.startswith('Payload/') and n.endswith('.app/Info.plist')][0]
        return plistlib.loads(z.read(plist)), names
full=os.path.join(out,'lvguo-2.7.0-ios-unsigned.ipa')
noext=os.path.join(out,'lvguo-2.7.0-ios-unsigned-noext.ipa')
info,names=info_of(full); info2,names2=info_of(noext)
print('full',info['CFBundleShortVersionString'],info['CFBundleVersion'],'appex',any('.appex/' in n for n in names))
print('noext',info2['CFBundleShortVersionString'],info2['CFBundleVersion'],'appex',any('.appex/' in n for n in names2))
assert int(info['CFBundleVersion'])==expect and int(info2['CFBundleVersion'])==expect
assert any('.appex/' in n for n in names) and not any('.appex/' in n for n in names2)
for p in (full,noext):
    print(os.path.basename(p), os.path.getsize(p), hashlib.sha256(open(p,'rb').read()).hexdigest())
size=os.path.getsize(noext)
entry={
 "buildVersion":str(expect),
 "date":datetime.date.today().isoformat(),
 "downloadURL":"https://github.com/chengbut/lvguo-video/releases/download/v2.7.0/lvguo-2.7.0-ios-unsigned-noext.ipa",
 "localizedDescription":f"2.7.0({expect})：首页横版大海报两列横卡、账号页压缩、腾讯试看直达、动效补齐、导航播放缩小、我的页对齐安卓470、竖屏播放匀间距。CI双包挂Release实下载读回。真机未验",
 "size":size,"version":"2.7.0"}
for fn,prefix in [('altstore-source.json',''),('altstore-source-cn.json','https://gh-proxy.com/')]:
    d=json.load(open(fn)); vs=d['apps'][0]['versions']
    e=dict(entry); e['downloadURL']=prefix+entry['downloadURL']
    vs=[v for v in vs if v.get('buildVersion')!=str(expect)]
    d['apps'][0]['versions']=[e]+vs
    json.dump(d,open(fn,'w'),ensure_ascii=False,indent=2); open(fn,'a').write('\n')
    print(fn,'updated size',size)
PY
gh release upload v2.7.0 --repo "$REPO" --clobber "$WORK/out/lvguo-2.7.0-ios-unsigned.ipa" "$WORK/out/lvguo-2.7.0-ios-unsigned-noext.ipa"
gh release view v2.7.0 --repo "$REPO" --json assets --jq '.assets[] | "\(.name) \(.size) \(.digest)"'
