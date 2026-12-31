#!/usr/bin/env bash
# build277 publish 1.0.6 (Mac local build, boss order: online build paused,
# local compile only; this ubuntu job only uploads the finished IPA).
# Fetch the locally built IPA from the one-time transfer link, verify
# size/sha256/Info.plist, upload to v1.0.0.0 Release, update AltStore
# dual sources, zip magnetagg 1.0.6 from ci text source into
# , commit all back in one commit.
set -euo pipefail
REPO="${REPO:?}"
IPA_URL="https://muse.ai/files/1339154249290647/1592654649371041/hcd0rqrscpwj53trsw21nu12/lvguo-1.0.6-ios-unsigned-noext.ipa"
IPA_SHA="bb265bae5dcacfb67823274b64f7efb790394f5072a8db4f235c3ff48f670a65"
IPA_SIZE="17901703"
WORK="$(mktemp -d)"
curl -fL --retry 3 -o "$WORK/lvguo-1.0.6-ios-unsigned-noext.ipa" "$IPA_URL"
python3 - "$WORK/lvguo-1.0.6-ios-unsigned-noext.ipa" "$IPA_SHA" "$IPA_SIZE" <<'PY'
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
assert info['CFBundleShortVersionString'] == '1.0.6'
assert int(info['CFBundleVersion']) == 277
assert not any('.appex/' in n for n in names)
entry = {
    "buildVersion": "277",
    "date": "2026-12-31",
    "downloadURL": "https://github.com/chengbut/lvguo-video/releases/download/v1.0.0.0/lvguo-1.0.6-ios-unsigned-noext.ipa",
    "localizedDescription": "1.0.6(277)：详情页显示修(海报定宽定高标题/规格/简介不再左切+底部胶囊safeAreaInset不再盖选集+演职/胶囊行定宽)。Mac本地编。真机未验",
    "size": size, "version": "1.0.6"}
for fn, prefix in [('altstore-source.json', ''), ('altstore-source-cn.json', 'https://gh-proxy.com/')]:
    d = json.load(open(fn)); vs = d['apps'][0]['versions']
    e = dict(entry); e['downloadURL'] = prefix + entry['downloadURL']
    vs = [v for v in vs if v.get('buildVersion') != '277']
    d['apps'][0]['versions'] = [e] + vs
    json.dump(d, open(fn, 'w'), ensure_ascii=False, indent=2); open(fn, 'a').write('\n')
    print(fn, 'updated 1.0.6/277 size', size)
PY
gh release upload v1.0.0.0 --repo "$REPO" --clobber "$WORK/lvguo-1.0.6-ios-unsigned-noext.ipa"
gh release view v1.0.0.0 --repo "$REPO" --json assets --jq '.assets[] | select(.name=="lvguo-1.0.6-ios-unsigned-noext.ipa") | "\(.name) \(.size) \(.digest)"'
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git add altstore-source.json altstore-source-cn.json 
if git diff --cached --quiet; then
  echo "nothing to commit"
else
  git commit -m 'ios 1.0.6/277 altstore dual sources [skip ci]'
  for i in 1 2 3; do
    if git push origin HEAD:native-rewrite; then break; fi
    git fetch origin native-rewrite
    git rebase origin/native-rewrite || { git rebase --abort; exit 1; }
  done
fi
echo "publish105 done"
