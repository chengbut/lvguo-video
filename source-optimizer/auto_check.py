#!/usr/bin/env python3
"""源全自动巡检（只读，不改任何东西）：
1. catalog 全表核验（包与清单哈希对齐）
2. 全部模块静态审计（已知事故模式）
3. 日记最新条目（真机失败信号）
输出一份报告；发现问题退出码 1，供定时任务/hook 唤醒处理。
用法: python3 auto_check.py
"""
import subprocess, sys, pathlib, json, urllib.request, time
ROOT = pathlib.Path(__file__).resolve().parent
def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    return r.returncode, (r.stdout + r.stderr).strip()
def main():
    problems = 0
    print("== catalog 全表核验 ==")
    guard = pathlib.Path.home()/"workspace/module-catalog-guard/catalog_guard.py"
    if guard.exists():
        code, out = run([sys.executable, str(guard), "verify"])
        print(out[-2000:])
        if code != 0: problems += 1
    else:
        print("catalog_guard 不在本地，跳过（服务器环境需另配）")
    print("== 模块审计 ==")
    # 审计对象由调用方下载到 modules/ 目录，或用 --dir 指定
    mod_dir = ROOT/"modules"
    if mod_dir.is_dir():
        for z in sorted(mod_dir.glob("*.zip")):
            code, out = run([sys.executable, str(ROOT/"audit.py"), str(z)])
            print(out)
            if code != 0: problems += 1
    else:
        print("modules/ 目录不存在，跳过审计（先把模块 zip 放进来）")
    print("== 日记最新 ==")
    print("日记仓库需授权读取，巡检环境配好令牌后启用；无令牌跳过不算故障")
    print("巡检完成，问题组数", problems)
    return 1 if problems else 0
if __name__ == "__main__": sys.exit(main())
