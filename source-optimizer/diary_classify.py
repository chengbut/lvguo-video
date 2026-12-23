#!/usr/bin/env python3
"""日记归类（零AI）：读绿果日记最新条目，按失败类型计数，
同类>=3 提示登记新错误。需 DIARY_TOKEN 环境变量（日记仓库读权限），无则跳过。"""
import os, json, urllib.request, collections, re, sys
token = os.environ.get("DIARY_TOKEN")
if not token:
    print("日记归类跳过：未配 DIARY_TOKEN"); sys.exit(0)
req = urllib.request.Request(
    "https://api.github.com/repos/chengbut/lvguo-diary/issues?state=all&per_page=30",
    headers={"User-Agent":"source-patrol","Accept":"application/vnd.github+json",
             "Authorization":"Bearer "+token})
issues = json.loads(urllib.request.urlopen(req, timeout=60).read())
kinds = collections.Counter()
for i in issues:
    text = (i.get("title") or "") + " " + (i.get("body") or "")
    for kind, pat in [("取流失败",r"取流|取播放地址"),("超时",r"超时|timeout"),
                      ("下架判定",r"下架"),("空响应",r"返回为空|空正文"),
                      ("模块关闭",r"模块已关闭"),("登录",r"登录失败|账号状态")]:
        if re.search(pat, text, re.I): kinds[kind] += 1
print("日记归类（近30条）:", dict(kinds))
for k, v in kinds.items():
    if v >= 3: print("[登记提示]", k, v, "次，建议追加 ERRORS.md 并加审计规则")
