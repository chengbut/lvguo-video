#!/usr/bin/env python3
"""源自迭代巡检（GitHub Actions 定时跑，零 AI）：
核验 catalog 与包一致性；不一致自动按实际包修正清单（版本/大小/哈希）；
审计全部模块已知事故模式。只修清单对齐，不改模块代码。
用法: python3 patrol.py [--fix]  在仓库根目录运行。
"""
import json, hashlib, zipfile, io, pathlib, sys, subprocess, os, datetime
ROOT = pathlib.Path.cwd()
CFG = ROOT/"module-config"
def sha(b): return hashlib.sha256(b).hexdigest()
def pack_src():
    """module-config/src/<id>/{main.js,manifest.json} 文本源头确定性打包为
    <id>.zip/<id>-<版本>.zip/<id>-latest.json/<id>-README.md。
    二进制 zip 无法经文本通道推送,故在 Actions 内打包提交;本地跑只打包不提交。
    确定性:固定时间戳/权限,内容不变则产物不变,不产生空提交。"""
    src_root = CFG/"src"
    if not src_root.is_dir():
        return
    artifacts = []
    for src in sorted(p for p in src_root.iterdir() if p.is_dir()):
        sid = src.name
        manifest = json.loads((src/"manifest.json").read_text(encoding="utf-8"))
        assert manifest["id"] == sid, (sid, manifest["id"])
        ver = manifest["version"]
        for zname in ("%s-%s.zip" % (sid, ver), "%s.zip" % sid):
            with zipfile.ZipFile(CFG/zname, "w", zipfile.ZIP_DEFLATED) as z:
                for fname in ("main.js", "manifest.json"):
                    info = zipfile.ZipInfo("%s/%s" % (sid, fname),
                                           date_time=(1980, 1, 1, 0, 0, 0))
                    info.compress_type = zipfile.ZIP_DEFLATED
                    info.create_system = 3
                    info.external_attr = 0o644 << 16
                    z.writestr(info, (src/fname).read_bytes())
            artifacts.append("module-config/" + zname)
        data = (CFG/("%s.zip" % sid)).read_bytes()
        digest, size = sha(data), len(data)
        latest_path = CFG/("%s-latest.json" % sid)
        old = {}
        if latest_path.exists():
            try: old = json.loads(latest_path.read_text(encoding="utf-8"))
            except Exception: old = {}
        if old.get("sha256") != digest or old.get("version") != ver:
            latest = {"id": sid, "name": manifest["name"], "version": ver,
                      "sha256": digest, "size": size,
                      "url": "https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/%s.zip" % sid,
                      "mirror_url": "https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/%s.zip" % sid,
                      "version_url": "https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/%s-%s.zip" % (sid, ver),
                      "released_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                      "note": manifest["description"]}
            latest_path.write_text(json.dumps(latest, ensure_ascii=False, indent=2)+"\n",
                                   encoding="utf-8")
        artifacts.append("module-config/%s-latest.json" % sid)
        (CFG/("%s-README.md" % sid)).write_text(
            "# %s 源 %s %s\n\n%s\n\n文本源头 module-config/src/%s/,由 source-patrol 确定性打包。\n\nsha256 %s,size %s。\n"
            % (manifest["name"], sid, ver, manifest["description"], sid, digest, size),
            encoding="utf-8")
        artifacts.append("module-config/%s-README.md" % sid)
        print("[打包]", sid, ver, size, digest)
    if os.environ.get("GITHUB_ACTIONS") != "true" or not artifacts:
        return
    def git(*args):
        return subprocess.run(["git"]+list(args), capture_output=True, text=True)
    git("config", "user.name", "module-pack")
    git("config", "user.email", "module-pack@users.noreply.github.com")
    git("add", "--", *artifacts)
    if git("diff", "--cached", "--quiet").returncode == 0:
        print("[打包] 产物无变化,不提交"); return
    r = git("commit", "-m", "module-config: pack modules from src")
    print(r.stdout, r.stderr)
    for attempt in range(3):
        r = git("push", "origin", "HEAD:native-rewrite")
        if r.returncode == 0:
            print("[打包] 已提交推送"); return
        print("[打包] 推送失败,拉取变基重试", r.stderr[-500:])
        git("pull", "--rebase", "origin", "native-rewrite")
    print("[打包] 推送最终失败"); sys.exit(1)
def main():
    pack_src()
    fix = "--fix" in sys.argv
    modules = json.loads((CFG/"modules.json").read_text())
    items = modules if isinstance(modules, list) else modules.get("modules", [])
    changed = 0; problems = 0
    for m in items:
        mid = m.get("id"); pkg = CFG/(mid+".zip")
        if not pkg.exists():
            print("[缺包]", mid); problems += 1; continue
        data = pkg.read_bytes()
        try:
            z = zipfile.ZipFile(io.BytesIO(data))
            man_name = [n for n in z.namelist() if n.endswith("manifest.json")][0]
            man = json.loads(z.read(man_name))
        except Exception as e:
            print("[坏包]", mid, e); problems += 1; continue
        want = {"version": man.get("version"), "size": len(data), "sha256": sha(data)}
        for k, v in want.items():
            if m.get(k) != v:
                print("[不符]", mid, k, m.get(k), "->", v)
                if fix: m[k] = v; changed += 1
                else: problems += 1
        # 审计
        audit = ROOT/"source-optimizer/audit.py"
        if audit.exists():
            r = subprocess.run([sys.executable, str(audit), str(pkg)], capture_output=True, text=True)
            if r.returncode != 0:
                print("[审计问题]", mid); print(r.stdout); problems += 1
    if fix and changed:
        (CFG/"modules.json").write_text(json.dumps(modules, ensure_ascii=False, indent=2)+"\n")
        print("已自动修正清单", changed, "处")
    print("巡检完成：修正", changed, "问题", problems)
    return 1 if problems else 0
if __name__ == "__main__": sys.exit(main())
