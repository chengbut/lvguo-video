#!/usr/bin/env bash
# 一次性仓库统一重组 runner（2026-12-24）：执行 ci/repo-unify.py 后
# 本文件被重组脚本恢复为通用化 iOS 发布脚本。先自拷贝到 /tmp 再 exec，
# 防执行中文件被覆盖导致 bash 读坏。
set -euo pipefail
if [ "$0" != "/tmp/lvguo-unify-runner.sh" ]; then cp "$0" /tmp/lvguo-unify-runner.sh; exec bash /tmp/lvguo-unify-runner.sh; fi
python3 ci/repo-unify.py
git rm -qf ci/repo-unify.py
git add -A
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git commit -m 'repo unify: apps/ios+apps/android, archive flutter/go legacy, version 1.0.0.0 (ios 244/android 479/tv 10097)'
git push origin HEAD:native-rewrite
echo "重组提交: $(git rev-parse HEAD)"
