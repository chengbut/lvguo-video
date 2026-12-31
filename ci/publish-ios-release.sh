#!/usr/bin/env bash
# build275 publish 1.0.4 retrigger4
# iOS 244: fetch successful build-ios run artifacts (ubuntu, no mac queue),
# verify build from Info.plist, upload dual IPA to v1.0.0.0 Release,
# update AltStore sources size/build and commit back.
set -euo pipefail
REPO="${REPO:?}"; HEAD_SHA="fd3ec5954a1d89b0dae2b12127ac0ece37b8dd09"; EXPECT_BUILD="275"
WORK="$(mktemp -d)"; mkdir -p "$WORK/out"
# build249: auto-discover build run by head sha, poll for artifact
IDS=""
for i in $(seq 1 36); do
  RUN_IDS=$(gh api "repos/$REPO/actions/workflows/build-ios.yml/runs?head_sha=$HEAD_SHA&per_page=5" --jq '.workflow_runs[].id' || true)
  echo "try $i runs: $RUN_IDS"
  for rid in $RUN_IDS; do
    IDS=$(gh api "repos/$REPO/actions/runs/$rid/artifacts" --jq '.artifacts[] | select(.name=="lvguo-native-ios-unsigned" and .expired==false) | .id' || true)
    if [ -n "$IDS" ]; then echo "run $rid artifacts: $IDS"; break 2; fi
  done
  sleep 20
done
test -n "$IDS"
ID=$(echo "$IDS" | head -1)
gh api "repos/$REPO/actions/artifacts/$ID/zip" > "$WORK/ios.zip"
unzip -o -q "$WORK/ios.zip" -d "$WORK/ios"
find "$WORK/ios" -type f | sort
cp "$WORK/ios/lvguo-native-unsigned.ipa" "$WORK/out/lvguo-1.0.4-ios-unsigned.ipa"
cp "$WORK/ios/lvguo-native-unsigned-noext.ipa" "$WORK/out/lvguo-1.0.4-ios-unsigned-noext.ipa"
python3 - "$WORK/out" "$EXPECT_BUILD" <<'PY'
import hashlib, json, os, plistlib, sys, zipfile, datetime
out, expect = sys.argv[1], int(sys.argv[2])
def info_of(p):
    with zipfile.ZipFile(p) as z:
        names=z.namelist()
        plist=[n for n in names if n.startswith('Payload/') and n.endswith('.app/Info.plist')][0]
        return plistlib.loads(z.read(plist)), names
full=os.path.join(out,'lvguo-1.0.4-ios-unsigned.ipa')
noext=os.path.join(out,'lvguo-1.0.4-ios-unsigned-noext.ipa')
info,names=info_of(full); info2,names2=info_of(noext)
print('full',info['CFBundleShortVersionString'],info['CFBundleVersion'],'appex',any('.appex/' in n for n in names))
print('noext',info2['CFBundleShortVersionString'],info2['CFBundleVersion'],'appex',any('.appex/' in n for n in names2))
assert info['CFBundleShortVersionString']=='1.0.4' and info2['CFBundleShortVersionString']=='1.0.4'
assert int(info['CFBundleVersion'])==expect and int(info2['CFBundleVersion'])==expect
assert any('.appex/' in n for n in names) and not any('.appex/' in n for n in names2)
for p in (full,noext):
    print(os.path.basename(p), os.path.getsize(p), hashlib.sha256(open(p,'rb').read()).hexdigest())
size=os.path.getsize(noext)
entry={
 "buildVersion":str(expect),
 "date":datetime.date.today().isoformat(),
 "downloadURL":"https://github.com/chengbut/lvguo-video/releases/download/v1.0.0.0/lvguo-1.0.4-ios-unsigned-noext.ipa",
 "localizedDescription":f"1.0.4({expect})：磁力找节点修（全tracker并行announce+DHT多bootstrap+HTTP tracker+forceReannounce+看门狗对齐120秒+tracker状态日记）。真机未验",
 "size":size,"version":"1.0.4"}
for fn,prefix in [('altstore-source.json',''),('altstore-source-cn.json','https://gh-proxy.com/')]:
    d=json.load(open(fn)); vs=d['apps'][0]['versions']
    e=dict(entry); e['downloadURL']=prefix+entry['downloadURL']
    vs=[v for v in vs if v.get('buildVersion')!=str(expect)]
    d['apps'][0]['versions']=[e]+vs
    json.dump(d,open(fn,'w'),ensure_ascii=False,indent=2); open(fn,'a').write('\n')
    print(fn,'updated size',size)
PY
gh release upload v1.0.0.0 --repo "$REPO" --clobber "$WORK/out/lvguo-1.0.4-ios-unsigned.ipa" "$WORK/out/lvguo-1.0.4-ios-unsigned-noext.ipa"
gh release view v1.0.0.0 --repo "$REPO" --json assets --jq '.assets[] | "\(.name) \(.size) \(.digest)"'

# magnetagg 1.0.3 module zip (1.0.4 round): binary zip cannot go
# through the contents API (base64 text corruption, verified
# 2026-12-16), so CI zips the text source committed under
# ci/magnetagg-1.0.3/ and pushes module-config/magnetagg.zip.
# Non-fatal: iOS publish above must not be blocked by this.
{
  test -s ci/magnetagg-1.0.3/main.js && test -s ci/magnetagg-1.0.3/manifest.json
  python3 - <<'PY'
import zipfile, json, os, sys
man = json.load(open("ci/magnetagg-1.0.3/manifest.json"))
assert man.get("version") == "1.0.5", man.get("version")
with zipfile.ZipFile("module-config/magnetagg.zip", "w", zipfile.ZIP_DEFLATED) as z:
    for name in ("main.js", "manifest.json"):
        info = zipfile.ZipInfo(f"magnetagg/{name}", date_time=(2026, 12, 31, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        z.writestr(info, open(f"ci/magnetagg-1.0.3/{name}", "rb").read())
assert os.path.getsize("module-config/magnetagg.zip") > 1000
print("magnetagg.zip built")
PY
  git config user.name 'github-actions[bot]'
  git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
  git add module-config/magnetagg.zip
  if git diff --cached --quiet; then
    echo "magnetagg.zip unchanged"
  else
    git commit -m 'magnetagg 1.0.5 restore zip from ci source [skip ci]'
    for i in 1 2 3; do
      if git push origin HEAD:native-rewrite; then break; fi
      git fetch origin native-rewrite
      git rebase origin/native-rewrite || { git rebase --abort; break; }
    done
  fi
} || echo "magnetagg zip step failed (non-fatal)"

# build275 publish retrigger after build poll window

# build275 publish retrigger 2

# build275 publish retrigger 5

# build275 publish for retriggered build

# magnetagg zip restore
