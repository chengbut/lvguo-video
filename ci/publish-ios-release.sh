#!/usr/bin/env bash
# build278 publish 1.0.7 (Mac local build, boss order: online build paused,
# local compile only; this ubuntu job only uploads the finished IPA).
# Fetch the locally built IPA from the one-time transfer link, verify
# size/sha256/Info.plist, upload to v1.0.0.0 Release, update AltStore
# dual sources, zip magnetagg 1.0.7 from ci text source into
# , commit all back in one commit.
set -euo pipefail
REPO="${REPO:?}"
IPA_URL="https://muse.ai/files/1339154249290647/1831245321509034/vj7v17gkm722tz4ghw6tqw9l/lvguo-1.0.7-ios-unsigned-noext.ipa"
IPA_SHA="a4551b58dcb615d4e4192f2de26e6b0702b81c65013ee5b8ef2c1ea37202798a"
IPA_SIZE="17908946"
WORK="$(mktemp -d)"
curl -fL --retry 3 -o "$WORK/lvguo-1.0.7-ios-unsigned-noext.ipa" "$IPA_URL"
python3 - "$WORK/lvguo-1.0.7-ios-unsigned-noext.ipa" "$IPA_SHA" "$IPA_SIZE" <<'PY'
import hashlib, json, os, plistlib, sys, zipfile, datetime
p, sha, size = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = open(p, 'rb').read()
print('size', len(data), 'sha', hashlib.sha256(data).hexdigest())
assert len(data) == size and hashlib.sha256(data).hexdigest() == sha
z = zipfile.ZipFile(p); names = z.namelist()
plist = [n for n in names if n.startswith('Payload/') and n.endswith('.app/Info.plist')][0]
info = plistlib.loads(z.read(plist))
print('version', info['CFBundleShortVersionString'], 'build', info['CFBundleVersion'],
      'appex', any('.appex/' in n for n in names))
assert info['CFBundleShortVersionString'] == '1.0.7'
assert int(info['CFBundleVersion']) == 278
assert not any('.appex/' in n for n in names)
entry = {
    "buildVersion": "278",
    "date": "2027-01-01",
    "downloadURL": "https://github.com/chengbut/lvguo-video/releases/download/v1.0.0.0/lvguo-1.0.7-ios-unsigned-noext.ipa",
    "localizedDescription": "1.0.7(278)：磁力节点修(80口tracker最前+系统网络announce要节点表注入connectPeer+退出孤儿竞态)。含1.0.6详情修。Mac本地编。真机未验",
    "size": size, "version": "1.0.7"}
for fn, prefix in [('altstore-source.json', ''), ('altstore-source-cn.json', 'https://gh-proxy.com/')]:
    d = json.load(open(fn)); vs = d['apps'][0]['versions']
    e = dict(entry); e['downloadURL'] = prefix + entry['downloadURL']
    vs = [v for v in vs if v.get('buildVersion') != '278']
    d['apps'][0]['versions'] = [e] + vs
    json.dump(d, open(fn, 'w'), ensure_ascii=False, indent=2); open(fn, 'a').write('\n')
    print(fn, 'updated 1.0.7/278 size', size)
PY
gh release upload v1.0.0.0 --repo "$REPO" --clobber "$WORK/lvguo-1.0.7-ios-unsigned-noext.ipa"
gh release view v1.0.0.0 --repo "$REPO" --json assets --jq '.assets[] | select(.name=="lvguo-1.0.7-ios-unsigned-noext.ipa") | "\(.name) \(.size) \(.digest)"'
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
mkdir -p module-config
python3 -c "import zipfile,os; z=zipfile.ZipFile('module-config/magnetagg.zip','w',zipfile.ZIP_DEFLATED); [z.write(os.path.join('ci/magnetagg-1.0.7',f),'magnetagg/'+f) for f in sorted(os.listdir('ci/magnetagg-1.0.7'))]; z.close()"
ls -l module-config/magnetagg.zip; sha256sum module-config/magnetagg.zip
git add altstore-source.json altstore-source-cn.json module-config/magnetagg.zip
if git diff --cached --quiet; then
  echo "nothing to commit"
else
  git commit -m 'ios 1.0.7/278 altstore dual sources [skip ci]'
  for i in 1 2 3; do
    if git push origin HEAD:native-rewrite; then break; fi
    git fetch origin native-rewrite
    git rebase origin/native-rewrite || { git rebase --abort; exit 1; }
  done
fi
echo "publish107 done"
