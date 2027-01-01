#!/bin/bash

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"

# 外层不用 set -e：拉代码/安装/构建任一步失败都要写入 RUN_END 并刷新 stats.md，避免静默退出
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$SCRIPT_DIR"
REPO_DIR="$(dirname "$PROJECT_DIR")"
MNEMONIC_FILE="${REPO_DIR}/mnemonics.txt"
LOG_FILE="${LOG_FILE:-/var/log/wallet_scanner.log}"

if ! touch "$LOG_FILE" 2>/dev/null; then
  echo "cron-runner: cannot write log file: ${LOG_FILE}" >&2
  exit 1
fi

chmod +x "$PROJECT_DIR/cron-runner.sh" "$PROJECT_DIR/update-stats.sh" 2>/dev/null || true

RUN_ID=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "WALLET_SCANNER_RUN_START ${RUN_ID} $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LOG_FILE"

# 子 shell 内显式 || exit：不依赖 set -e（bash 中 (...) || ... 会忽略内部 set -e）
# 任一步失败立即终止后续步骤，外层继续记录 RUN_END 并更新统计
RC=0
(
  cd "$REPO_DIR" || exit $?
  # 本地可能有上次未推出去的 Update stats 提交，用 rebase 重放到最新远端；
  # 若冲突则立即 rebase --abort，干净退出并记录 FAILED，不进入扫描
  if ! git pull --rebase --autostash --quiet; then
    git rebase --abort >/dev/null 2>&1 || true
    echo "cron-runner: git pull --rebase failed, aborted cleanly" >&2
    exit 1
  fi
  cd "$PROJECT_DIR" || exit $?
  npm ci --no-audit --no-fund --loglevel=error || exit $?
  npm run build || exit $?
  node dist/cli.js --mnemonic-file "$MNEMONIC_FILE" || exit $?
) >> "$LOG_FILE" 2>&1
RC=$?

echo "WALLET_SCANNER_RUN_END ${RUN_ID} $(date -u +%Y-%m-%dT%H:%M:%SZ) exit_code=${RC}" >> "$LOG_FILE"

LOG_FILE="$LOG_FILE" MNEMONICS_FILE="$MNEMONIC_FILE" PUSH_STATS=1 \
  "$PROJECT_DIR/update-stats.sh" "$RUN_ID" >> "$LOG_FILE" 2>&1 || true

exit "$RC"
