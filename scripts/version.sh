#!/bin/bash
# 打印两行：完整版本号、是否正式构建（1/0）。两端构建脚本和发布任务都用它，同一次 CI 运行里算出的版本号一致。
#   GitHub Actions 推送 main：内核版本.构建序号（GITHUB_RUN_NUMBER），如 0.1.0.14，正式构建
#   GitHub Actions 推送 v* 标签：标签去掉 v，如 0.2.0，正式构建（打标签前先把 lemon-shot-core/src/internal.h 的内核版本改成同一个）
#   PR 与本机：内核版本.0，开发构建（只提示有新版本，不自动替换，免得本机调试的那份被 Release 覆盖）
#   LEMONSHOT_VERSION_FULL / LEMONSHOT_RELEASE_BUILD 环境变量可直接指定（测试自动更新用）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="$(sed -n 's/#define LEMONSHOT_VERSION "\(.*\)"/\1/p' "$ROOT/lemon-shot-core/src/internal.h")"
if [ -n "${LEMONSHOT_VERSION_FULL:-}" ]; then
  echo "$LEMONSHOT_VERSION_FULL"
  echo "${LEMONSHOT_RELEASE_BUILD:-0}"
elif [ "${GITHUB_ACTIONS:-}" = true ] && [ "${GITHUB_EVENT_NAME:-}" != pull_request ] &&
     { [ "${GITHUB_REF:-}" = refs/heads/main ] || [ "${GITHUB_REF_TYPE:-}" = tag ]; }; then
  if [ "${GITHUB_REF_TYPE:-}" = tag ]; then echo "${GITHUB_REF_NAME#v}"; else echo "$CORE.$GITHUB_RUN_NUMBER"; fi
  echo 1
else
  echo "$CORE.0"
  echo 0
fi
