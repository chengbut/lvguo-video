#!/usr/bin/env bash
# build276 publish 1.0.5 (Mac local build, boss order: online build paused,
# local compile only; this ubuntu job only uploads the finished IPA).
# Fetch the locally built IPA from the one-time transfer link, verify
# size/sha256/Info.plist, upload to v1.0.0.0 Release, update AltStore
# dual sources, zip magnetagg 1.0.6 from ci text source into
# module-config/magnetagg.zip, commit all back in one commit.
set -euo pipefail
REPO="${REPO:?}"
IPA_URL="https://muse.ai/files/1339154249290647/4657813027790577/1wv80zb503wjzqnkiwo7z7w7/lvguo-1.0.5-ios-unsigned-noext.ipa"
IPA_SHA="ef72887a17a2d8eaf8204168f1359dfa7ed4ca29808b392e940506c0fc514550"
IPA_SIZE="17896755"
WORK="$(mktemp -d)"
curl -fL --retry 3 -o "$WORK/lvguo-1.0.5-ios-unsigned-noext.ipa" "$IPA_URL"
python3 - "$WORK/lvguo-1.0.5-ios-unsigned-noext.ipa" "$IPA_SHA" "$IPA_SIZE" <<'PY'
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
assert info['CFBundleShortVersionString'] == '1.0.5'
assert int(info['CFBundleVersion']) == 276
assert not any('.appex/' in n for n in names)
entry = {
    "buildVersion": "276",
    "date": "2026-12-31",
    "downloadURL": "https://github.com/chengbut/lvguo-video/releases/download/v1.0.0.0/lvguo-1.0.5-ios-unsigned-noext.ipa",
    "localizedDescription": "1.0.5(276)：修#833磁力tracker更新中永不完成(只在45/90秒且无更新中时催announce)+退出播放后台拆除不卡死+276审计修复合并。Mac本地编。真机未验",
    "size": size, "version": "1.0.5"}
for fn, prefix in [('altstore-source.json', ''), ('altstore-source-cn.json', 'https://gh-proxy.com/')]:
    d = json.load(open(fn)); vs = d['apps'][0]['versions']
    e = dict(entry); e['downloadURL'] = prefix + entry['downloadURL']
    vs = [v for v in vs if v.get('buildVersion') != '276']
    d['apps'][0]['versions'] = [e] + vs
    json.dump(d, open(fn, 'w'), ensure_ascii=False, indent=2); open(fn, 'a').write('\n')
    print(fn, 'updated 1.0.5/276 size', size)
PY
gh release upload v1.0.0.0 --repo "$REPO" --clobber "$WORK/lvguo-1.0.5-ios-unsigned-noext.ipa"
gh release view v1.0.0.0 --repo "$REPO" --json assets --jq '.assets[] | select(.name=="lvguo-1.0.5-ios-unsigned-noext.ipa") | "\(.name) \(.size) \(.digest)"'
# magnetagg 1.0.6: binary zip cannot go through contents API, CI zips
# the text source committed under ci/magnetagg-1.0.6/.
python3 - <<'PY'
import zipfile, hashlib
with zipfile.ZipFile("module-config/magnetagg.zip", "w", zipfile.ZIP_DEFLATED) as z:
    for name in ("main.js", "manifest.json"):
        info = zipfile.ZipInfo(f"magnetagg/{name}", date_time=(2026, 12, 31, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        z.writestr(info, open(f"ci/magnetagg-1.0.6/{name}", "rb").read())
data = open("module-config/magnetagg.zip", "rb").read()
print("magnetagg.zip", len(data), hashlib.sha256(data).hexdigest())
assert len(data) == 16884
assert hashlib.sha256(data).hexdigest() == "8fa094e84038bd8f36408860f11d246200b25411f5172e7edc36bfd0c1df86dd"
PY
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git add altstore-source.json altstore-source-cn.json module-config/magnetagg.zip
if git diff --cached --quiet; then
  echo "nothing to commit"
else
  git commit -m 'ios 1.0.5/276 altstore dual sources + magnetagg 1.0.6 zip [skip ci]'
  for i in 1 2 3; do
    if git push origin HEAD:native-rewrite; then break; fi
    git fetch origin native-rewrite
    git rebase origin/native-rewrite || { git rebase --abort; exit 1; }
  done
fi
echo "publish105 done"
