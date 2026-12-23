#!/usr/bin/env python3
"""绿果源模块静态审计：查已知事故模式。用法: python3 audit.py <zip或目录>"""
import sys, zipfile, json, re, pathlib
def load(p):
    p=pathlib.Path(p)
    if p.is_dir():
        main=(p/"main.js").read_text(errors="ignore")
        man=json.loads((p/"manifest.json").read_text())
        return main,man
    z=zipfile.ZipFile(p); names=z.namelist()
    main_name=[n for n in names if n.endswith("main.js")][0]
    man_name=[n for n in names if n.endswith("manifest.json")][0]
    return z.read(main_name).decode(errors="ignore"), json.loads(z.read(man_name))
def main():
    if len(sys.argv)<2: print(__doc__); return 2
    src,man=load(sys.argv[1]); issues=[]; notes=[]
    print("模块",man.get("id"),man.get("version"),"能力",",".join(man.get("capabilities",[]))[:120])
    if not man.get("hosts"): issues.append("manifest 无 hosts 域名声明")
    KNOWN={"search","suggestions","recommendations","rankings","seasons","cover","metadata",
      "catalogState","account","login","history","localHistory","danmaku","devices",
      "officialQuality","continuousFeed","favorites","follow","comments"}
    unknown=[c for c in man.get("capabilities",[]) if c not in KNOWN]
    if unknown: notes.append("未知能力 "+",".join(unknown)+"：可能需要 App 先适配，确认宿主支持再发布")
    if re.search(r"delisted[^\n]{0,80}10\s*\*\s*minute",src): issues.append("下架负缓存 10 分钟：预取失败会秒拒重试（红果4.0.26教训），应≤60秒")
    if re.search(r"/未返回\|空\|404\|下架",src): issues.append("下架判定含裸「空/未返回」：空响应会被误判下架")
    if "backupUrls" not in src: notes.append("未见 backupUrls：备线可能没挂给宿主")
    if not re.search(r"deadline|budget|timeoutMs|BUDGET",src,re.I): issues.append("未见预算/deadline 控制：慢线会拖死首帧")
    if not re.search(r"cache",src,re.I): notes.append("未见缓存：重复请求打官方")
    if re.search(r"method:\s*[\"']GET[\"'][^}]{0,200}body:\s*JSON",src): issues.append("GET 带 JSON body：安卓/iOS 宿主请求层会拒（网飞猫1.0.3教训）")
    if "429" not in src: notes.append("未见 429 熔断处理")
    for i in issues: print("[问题]",i)
    for n in notes: print("[提示]",n)
    print("审计完成：问题",len(issues),"提示",len(notes))
    return 1 if issues else 0
if __name__=="__main__": sys.exit(main())
