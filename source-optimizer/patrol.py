#!/usr/bin/env python3
"""源自迭代巡检（GitHub Actions 定时跑，零 AI）：
核验 catalog 与包一致性；不一致自动按实际包修正清单（版本/大小/哈希）；
审计全部模块已知事故模式。只修清单对齐，不改模块代码。
用法: python3 patrol.py [--fix]  在仓库根目录运行。
"""
import json, hashlib, zipfile, io, pathlib, sys, subprocess
ROOT = pathlib.Path.cwd()
CFG = ROOT/"module-config"
def sha(b): return hashlib.sha256(b).hexdigest()
def main():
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
