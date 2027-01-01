#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

LOG_FILE="${LOG_FILE:-/var/log/wallet_scanner.log}"
MNEMONICS_FILE="${MNEMONICS_FILE:-${REPO_DIR}/mnemonics.txt}"
OUTPUT_DIR="${OUTPUT_DIR:-${SCRIPT_DIR}/results}"

RUN_ID="${RUN_ID:-${1:-}}"
EXIT_CODE="${EXIT_CODE:-}"

iso_now_utc() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }
to_epoch() { date -u -d "$1" +%s 2>/dev/null || date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null || echo ""; }
is_iso_utc() { echo "${1:-}" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'; }
fmt_dur() {
  local s="${1:-}" e="${2:-}"
  if [ -z "$s" ] || [ -z "$e" ]; then echo "-"; return; fi
  local ds de diff
  ds="$(to_epoch "$s")"; de="$(to_epoch "$e")"
  if [ -z "$ds" ] || [ -z "$de" ]; then echo "-"; return; fi
  diff=$((de - ds))
  if [ "$diff" -lt 0 ]; then diff=0; fi
  printf "%02d:%02d:%02d" $((diff/3600)) $(((diff%3600)/60)) $((diff%60))
}

# 数值哨兵：空值/非数字统一回落默认值，保证后续 $(( )) 算术不会因 "-" 崩溃
int_or() {
  local v="${1:-}" d="${2:-0}"
  case "${v}" in
    ''|*[!0-9]*) echo "${d}" ;;
    *) echo "${v}" ;;
  esac
}

env_get() {
  local k="$1"
  if [ -f "${SCRIPT_DIR}/.env" ]; then
    grep -E "^${k}=" "${SCRIPT_DIR}/.env" | tail -n 1 | cut -d= -f2- | tr -d '\r' || true
  fi
}

detect_chains() {
  local enabled=""
  for c in ethereum bsc polygon arbitrum base solana; do
    local k="CHAIN_$(echo "$c" | tr '[:lower:]' '[:upper:]')"
    local v
    v="$(env_get "$k")"
    v="$(echo "${v:-}" | tr '[:upper:]' '[:lower:]')"
    if [ "$v" = "1" ] || [ "$v" = "true" ] || [ "$v" = "yes" ] || [ "$v" = "on" ]; then
      enabled="${enabled}${enabled:+,}${c}"
    fi
  done
  if [ -n "$enabled" ]; then echo "$enabled"; else echo "ethereum,solana"; fi
}

detect_eth_tokens() {
  local v
  v="$(env_get "ETH_TOKENS")"
  if [ -n "$v" ]; then
    echo "$v" | awk -F'[,=]' '{for(i=1;i<=NF;i+=2) printf "%s%s", (i>1?" ":""), $i}'
  else
    echo "USDT USDC"
  fi
}

detect_sol_tokens() {
  local v
  v="$(env_get "SOL_TOKENS")"
  if [ -n "$v" ]; then
    echo "$v" | awk -F'[,=]' '{for(i=1;i<=NF;i+=2) printf "%s%s", (i>1?" ":""), $i}'
  else
    echo "USDT USDC"
  fi
}

tmp_run_block="$(mktemp)"
trap 'rm -f "${tmp_run_block}"' EXIT

if [ -f "${LOG_FILE}" ]; then
  if [ -n "${RUN_ID}" ]; then
    awk -v run_id="${RUN_ID}" '
      $0 ~ "^WALLET_SCANNER_RUN_START[[:space:]]+"run_id {inblock=1; buf=$0"\n"; next}
      inblock {buf=buf $0"\n"}
      $0 ~ "^WALLET_SCANNER_RUN_END[[:space:]]+"run_id {last=buf; inblock=0}
      END{
        if (last != "") {printf "%s", last; exit}
        if (buf != "") {printf "%s", buf; exit}
      }
    ' "${LOG_FILE}" > "${tmp_run_block}" || true
  else
    awk '
      /^WALLET_SCANNER_RUN_START/ {inblock=1; buf=$0"\n"; next}
      inblock {buf=buf $0"\n"}
      /^WALLET_SCANNER_RUN_END/ {last=buf; inblock=0}
      END{
        if (last != "") {printf "%s", last; exit}
        if (buf != "") {printf "%s", buf; exit}
      }
    ' "${LOG_FILE}" > "${tmp_run_block}" || true
  fi
fi

start_line="$(grep -E "^WALLET_SCANNER_RUN_START" "${tmp_run_block}" | head -n 1 || true)"
end_line="$(grep -E "^WALLET_SCANNER_RUN_END" "${tmp_run_block}" | tail -n 1 || true)"

run_id_from_log="$(echo "${start_line}" | awk '{print $2}' || true)"
start_candidate="$(echo "${start_line}" | awk '{print $3}' || true)"
end_candidate="$(echo "${end_line}" | awk '{print $3}' || true)"

if [ -z "${RUN_ID}" ] && [ -n "${run_id_from_log}" ]; then
  RUN_ID="${run_id_from_log}"
fi
if [ -z "${RUN_ID}" ]; then
  RUN_ID="$(iso_now_utc)"
fi

if is_iso_utc "${start_candidate}"; then start_utc="${start_candidate}"; else start_utc="${RUN_ID}"; fi
if is_iso_utc "${end_candidate}"; then end_utc="${end_candidate}"; else end_utc="${RUN_ID}"; fi

if [ -z "${EXIT_CODE}" ]; then
  EXIT_CODE="$(echo "${end_line}" | sed -E -n 's/.*exit_code=([0-9]+).*/\1/p' || true)"
fi

status="RUNNING"
if [ -n "${EXIT_CODE}" ]; then
  if [ "${EXIT_CODE}" = "0" ]; then status="SUCCESS"; else status="FAILED"; fi
fi

duration="$(fmt_dur "${start_utc:-}" "${end_utc:-}")"

code_sha="-"
if command -v git >/dev/null 2>&1 && [ -d "${REPO_DIR}/.git" ]; then
  code_sha="$(cd "${REPO_DIR}" && git rev-parse --short HEAD 2>/dev/null || echo "-")"
fi

mn_lines="-"; mn_mtime="-"; mn_hash="-"
if [ -f "${MNEMONICS_FILE}" ]; then
  mn_lines="$(wc -l < "${MNEMONICS_FILE}" | tr -d ' ')"
  mn_mtime="$(date -u -r "${MNEMONICS_FILE}" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo "-")"
  if command -v sha256sum >/dev/null 2>&1; then
    mn_hash="$(sha256sum "${MNEMONICS_FILE}" 2>/dev/null | awk '{print substr($1,1,8)}' || true)"
  elif command -v shasum >/dev/null 2>&1; then
    mn_hash="$(shasum -a 256 "${MNEMONICS_FILE}" 2>/dev/null | awk '{print substr($1,1,8)}' || true)"
  fi
  if [ -z "${mn_hash}" ]; then mn_hash="-"; fi
fi

# 报告展示仍可用 "-"，算术一律走 int_or 归一后的值
# BSD sed 不支持 BRE 的 \+，统一用 sed -E 的 +；否则提取恒为空，统计永远回落 "-"
loaded_mnemonics="$(grep -E "Loaded [0-9]+ mnemonics" "${tmp_run_block}" | tail -n 1 | sed -E -n 's/Loaded ([0-9]+) mnemonics/\1/p' || true)"
if [ -z "${loaded_mnemonics}" ]; then loaded_mnemonics="-"; fi
loaded_mnemonics_n="$(int_or "${loaded_mnemonics}" 0)"

total_scanned="$(grep -E "^Total mnemonics scanned:" "${tmp_run_block}" | tail -n 1 | awk '{print $4}' || true)"
if [ -z "${total_scanned}" ]; then total_scanned="-"; fi
total_scanned_n="$(int_or "${total_scanned}" "${loaded_mnemonics_n}")"

passed_threshold="$(grep -E "^Passed threshold:" "${tmp_run_block}" | tail -n 1 | awk '{print $3}' || true)"
if [ -z "${passed_threshold}" ]; then passed_threshold="-"; fi

pass_rate="-"
if [ "${total_scanned_n}" -gt 0 ] && [ "${passed_threshold}" != "-" ]; then
  pass_rate="$(awk -v p="${passed_threshold}" -v t="${total_scanned_n}" 'BEGIN{printf "%.3f%%", (p/t)*100}')"
fi

jsonl_path="$(grep -E "^JSONL output:" "${tmp_run_block}" | tail -n 1 | sed -n 's/^JSONL output:[[:space:]]*//p' || true)"
csv_path="$(grep -E "^CSV output:" "${tmp_run_block}" | tail -n 1 | sed -n 's/^CSV output:[[:space:]]*//p' || true)"

if [ -z "${jsonl_path}" ] && [ -d "${OUTPUT_DIR}" ]; then
  jsonl_path="$(ls -1t "${OUTPUT_DIR}"/*_scan_results.jsonl 2>/dev/null | head -n 1 || true)"
fi
if [ -z "${csv_path}" ] && [ -d "${OUTPUT_DIR}" ]; then
  csv_path="$(ls -1t "${OUTPUT_DIR}"/*_scan_results.csv 2>/dev/null | head -n 1 || true)"
fi

if [ -n "${jsonl_path}" ]; then jsonl_path="${jsonl_path#${REPO_DIR}/}"; else jsonl_path="-"; fi
if [ -n "${csv_path}" ]; then csv_path="${csv_path#${REPO_DIR}/}"; else csv_path="-"; fi

error_unhandled="$(grep -E "Error:" "${tmp_run_block}" | tail -n 1 | sed -n 's/^.*Error:[[:space:]]*//p' || true)"
if [ -z "${error_unhandled}" ]; then error_unhandled="none"; fi

etherscan_400="$(grep -cE "status=400" "${tmp_run_block}" 2>/dev/null || true)"
timeout_cnt="$(grep -cE "AbortError|timeout" "${tmp_run_block}" 2>/dev/null || true)"
other_err="$(grep -cE "status=4[0-9]{2}|status=5[0-9]{2}" "${tmp_run_block}" 2>/dev/null || true)"

last_success_run="$(grep -E "^WALLET_SCANNER_RUN_END .* exit_code=0" "${LOG_FILE}" | tail -n 1 || true)"
last_success_candidate="$(echo "${last_success_run}" | awk '{print $3}' || true)"
last_success_utc="$(echo "${last_success_run}" | awk '{print $2}' || true)"
if is_iso_utc "${last_success_candidate}"; then last_success_utc="${last_success_candidate}"; fi
if [ -z "${last_success_utc}" ]; then last_success_utc="-"; fi

depth="$(int_or "$(env_get SCAN_DEPTH)" 5)"
threshold="$(env_get THRESHOLD_USD)"; if [ -z "${threshold}" ]; then threshold="5.0"; fi
max_conc="$(int_or "$(env_get MAX_CONCURRENT)" 1)"
interval_ms="$(int_or "$(env_get SCAN_INTERVAL_MS)" 3000)"
etherscan_interval="$(int_or "$(env_get ETHERSCAN_INTERVAL_MS)" 350)"
chains="$(detect_chains)"
eth_tokens="$(detect_eth_tokens)"
sol_tokens="$(detect_sol_tokens)"

# 按实际启用的链与代币数量估算：CLI 对每条助记词的每个 EVM 链调用 ceil(depth/20) 次 balancemulti + depth*token_count 次 tokenbalance
evm_chain_count="$(printf '%s\n' "${chains}" | tr ',' '\n' | awk '$0=="ethereum"||$0=="bsc"||$0=="polygon"||$0=="arbitrum"||$0=="base"{n++} END{print n+0}')"
token_count="$(int_or "$(wc -w <<< "${eth_tokens}" | tr -d ' ')" 0)"

addr_eth=0
addr_sol=0
IFS=',' read -ra _chain_arr <<< "${chains}"
for c in "${_chain_arr[@]}"; do
  case "${c}" in
    ethereum) addr_eth=$((loaded_mnemonics_n * depth)) ;;
    solana) addr_sol=$((loaded_mnemonics_n * depth)) ;;
  esac
done

etherscan_total=$((evm_chain_count * loaded_mnemonics_n * ((depth + 19) / 20 + depth * token_count)))
if [ "${etherscan_total}" -le 0 ] 2>/dev/null; then etherscan_total=0; fi

# Calculate duration in seconds for the front matter
duration_from_log=0
if [ -n "${start_utc}" ] && [ -n "${end_utc}" ] && [ "${start_utc}" != "-" ] && [ "${end_utc}" != "-" ]; then
  ds="$(to_epoch "${start_utc}")"
  de="$(to_epoch "${end_utc}")"
  if [ -n "${ds}" ] && [ -n "${de}" ]; then
    duration_from_log=$((de - ds))
    if [ "${duration_from_log}" -lt 0 ]; then duration_from_log=0; fi
  fi
fi

stats_path="${SCRIPT_DIR}/stats.md"
{
  # YAML front matter for AI parsing
  echo "---"
  echo "scan_status: \"${status}\""
  echo "scan_date_utc: \"${end_utc:-${start_utc:-${RUN_ID}}}\""
  echo "duration_seconds: ${duration_from_log}"
  echo "mnemonics_count: ${loaded_mnemonics}"
  echo "mnemonics_hash: \"${mn_hash}\""
  echo "depth: ${depth}"
  echo "chains: [${chains}]"
  echo "eth_tokens: [${eth_tokens}]"
  echo "sol_tokens: [${sol_tokens}]"
  echo "total_addresses_ethereum: ${addr_eth}"
  echo "total_addresses_solana: ${addr_sol}"
  echo "etherscan_calls: ${etherscan_total}"
  echo "etherscan_calls_limit: 100000"
  if [ "${etherscan_total}" -gt 0 ] 2>/dev/null; then
    echo "etherscan_rate_percent: $(awk -v e="${etherscan_total}" 'BEGIN{printf "%.1f", (e/100000)*100}')"
  else
    echo "etherscan_rate_percent: 0"
  fi
  echo "passed_threshold: ${passed_threshold}"
  echo "errors: []"
  echo "---"
  echo
  echo "# Wallet Scanner Stats"
  echo
  echo "## Run Status"
  echo "- **Status**: ${status}"
  echo "- **Scan Time (UTC)**: ${end_utc:-${start_utc:-${RUN_ID}}}"
  echo "- **Duration**: ${duration}"
  echo "- **Code Version**: \`${code_sha}\`"
  echo
  echo "## Configuration"
  echo "| Parameter | Value |"
  echo "|----------|-------|"
  echo "| Mnemonics | ${loaded_mnemonics} |"
  echo "| Depth | ${depth} |"
  echo "| Chains | ${chains} |"
  echo "| ETH Tokens | ${eth_tokens} |"
  echo "| SOL Tokens | ${sol_tokens} |"
  echo "| Threshold (USD) | \$${threshold} |"
  echo "| Etherscan Interval | ${etherscan_interval}ms |"
  echo "| Solana Interval | ${interval_ms}ms |"
  echo "| Max Concurrent | ${max_conc} |"
  if [ "${etherscan_total}" -gt 0 ] 2>/dev/null; then
    echo "| Etherscan Usage | ${etherscan_total} / 100,000 ($(awk -v e="${etherscan_total}" 'BEGIN{printf "%.1f", (e/100000)*100}')%) |"
  fi
  echo
  echo "## Results"
  echo "| Metric | Value |"
  echo "|-------|-------|"
  echo "| Derived Addresses (ETH) | ${addr_eth} |"
  echo "| Derived Addresses (SOL) | ${addr_sol} |"
  echo "| Passed Threshold | ${passed_threshold} |"
  echo "| Pass Rate | ${pass_rate} |"
  echo
  echo "## Output Files"
  echo "- JSONL: \`${jsonl_path}\`"
  echo "- CSV: \`${csv_path}\`"
  echo
  if [ "${error_unhandled}" != "none" ]; then
    echo "## Errors"
    echo "- Unhandled: ${error_unhandled}"
  fi
  echo "## Etherscan Errors"
  echo "- HTTP 400: ${etherscan_400}"
  echo "- Timeout: ${timeout_cnt}"
  echo "- Other: ${other_err}"
} > "${stats_path}"

# 只有显式设置 PUSH_STATS=1（或 true/yes）时才自动提交并推送 stats.md。
# 防止本地调试、手动重算统计时误往主干提交数据。
case "${PUSH_STATS:-0}" in
  1|true|yes|TRUE|YES) push_stats=1 ;;
  *) push_stats=0 ;;
esac

if [ "${push_stats}" = "1" ] && command -v git >/dev/null 2>&1 \
   && git -C "${REPO_DIR}" rev-parse --git-dir >/dev/null 2>&1; then
  cd "${REPO_DIR}"
  git add wallet_scanner/stats.md 2>/dev/null || true
  if ! git diff --staged --quiet 2>/dev/null; then
    push_branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)"
    if [ "${push_branch}" = "HEAD" ]; then push_branch="main"; fi
    if git commit -m "Update stats - $(date -u +'%Y-%m-%d %H:%M:%S')" >/dev/null 2>&1; then
      pushed=0
      # 远端若有并发提交（如每日 CI 推送），先 fetch + rebase 再 push，最多重试 3 次；
      # rebase 冲突立即 abort，绝不留下 rebase 中间态
      for _attempt in 1 2 3; do
        if git push origin "HEAD:${push_branch}" >/dev/null 2>&1; then
          pushed=1
          break
        fi
        if ! git fetch origin "${push_branch}" >/dev/null 2>&1 || \
           ! git rebase "origin/${push_branch}" >/dev/null 2>&1; then
          git rebase --abort >/dev/null 2>&1 || true
          break
        fi
      done
      if [ "${pushed}" != "1" ]; then
        echo "update-stats: git push failed, stats.md only committed locally" >&2
      fi
    fi
  fi
fi
