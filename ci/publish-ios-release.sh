#!/usr/bin/env bash
# build279 publish 1.0.8 (Mac local build, online compile paused;
# this ubuntu job only uploads the finished IPA + zips magnetagg 1.0.9).
set -euo pipefail
REPO="${REPO:?}"
IPA_URL="https://muse.ai/files/1339154249290647/1190996860374141/ctpgucc2ngb8uxky4g51bmqa/lvguo-1.0.8-ios-unsigned-noext.ipa"
IPA_SHA="0a0c0648ea55b01cae94a7de4736b226c63131250dd47b413f56cb2eb210d2d7"
IPA_SIZE="17918894"
WORK="$(mktemp -d)"
curl -fL --retry 3 -o "$WORK/lvguo-1.0.8-ios-unsigned-noext.ipa" "$IPA_URL"
python3 - "$WORK/lvguo-1.0.8-ios-unsigned-noext.ipa" "$IPA_SHA" "$IPA_SIZE" <<'PY'
import hashlib, json, plistlib, sys, zipfile
p, sha, size = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = open(p, 'rb').read()
print('size', len(data), 'sha', hashlib.sha256(data).hexdigest())
assert len(data) == size and hashlib.sha256(data).hexdigest() == sha
z = zipfile.ZipFile(p); names = z.namelist()
plist = [n for n in names if n.startswith('Payload/') and n.endswith('.app/Info.plist')][0]
info = plistlib.loads(z.read(plist))
print('version', info['CFBundleShortVersionString'], 'build', info['CFBundleVersion'])
assert info['CFBundleShortVersionString'] == '1.0.8'
assert int(info['CFBundleVersion']) == 279
assert not any('.appex/' in n for n in names)
entry = {
    "buildVersion": "279",
    "date": "2027-01-01",
    "downloadURL": "https://github.com/chengbut/lvguo-video/releases/download/v1.0.0.0/lvguo-1.0.8-ios-unsigned-noext.ipa",
    "localizedDescription": "1.0.8(279)：修一点播放闪退+磁力中文名海报+重复资源合并多线路+合并提速+播放设置压缩+推荐实时热度去假评分+演职补头像+日记脱敏+大文件提示。Mac本地编。真机未验",
    "size": size, "version": "1.0.8"}
for fn, prefix in [('altstore-source.json', ''), ('altstore-source-cn.json', 'https://gh-proxy.com/')]:
    d = json.load(open(fn)); vs = d['apps'][0]['versions']
    e = dict(entry); e['downloadURL'] = prefix + entry['downloadURL']
    vs = [v for v in vs if v.get('buildVersion') != '279']
    d['apps'][0]['versions'] = [e] + vs
    json.dump(d, open(fn, 'w'), ensure_ascii=False, indent=2); open(fn, 'a').write('\n')
    print(fn, 'updated 1.0.8/279 size', size)
PY
gh release upload v1.0.0.0 --repo "$REPO" --clobber "$WORK/lvguo-1.0.8-ios-unsigned-noext.ipa"
gh release view v1.0.0.0 --repo "$REPO" --json assets --jq '.assets[] | select(.name=="lvguo-1.0.8-ios-unsigned-noext.ipa") | "\(.name) \(.size) \(.digest)"'
# magnetagg 1.0.9 zip from ci text source, structure magnetagg/main.js+manifest.json
rm -rf "$WORK/mag" && mkdir -p "$WORK/mag/magnetagg"
cp ci/magnetagg-1.0.9/main.js ci/magnetagg-1.0.9/manifest.json "$WORK/mag/magnetagg/"
python3 - "$WORK/mag" <<'PY'
import json,sys
m=json.load(open(sys.argv[1]+"/magnetagg/manifest.json"))
print("magnetagg manifest", m["version"]); assert m["version"]=="1.0.9"
PY
(cd "$WORK/mag" && zip -qry magnetagg.zip magnetagg)
cp "$WORK/mag/magnetagg.zip" module-config/magnetagg.zip
ls -l module-config/magnetagg.zip; sha256sum module-config/magnetagg.zip
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git add altstore-source.json altstore-source-cn.json module-config/magnetagg.zip
if git diff --cached --quiet; then
  echo "nothing to commit"
else
  git commit -m 'ios 1.0.8/279 altstore dual sources + magnetagg 1.0.9 zip [skip ci]'
  for i in 1 2 3; do
    if git push origin HEAD:native-rewrite; then break; fi
    git fetch origin native-rewrite
    git rebase origin/native-rewrite || { git rebase --abort; exit 1; }
  done
fi
echo "publish108 done"
