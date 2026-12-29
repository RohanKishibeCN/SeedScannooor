# Wallet Scanner

扫描 BIP-39 助记词在多链上的余额：EVM（经 Etherscan V2 API）+ Solana（经 Helius RPC）。

## 实现现状（与旧文档的差异）

- EVM 余额走 **Etherscan V2 单链查询**（`chainid=1`，即 Ethereum 主网），不是 Tatum 聚合接口；`HELIUS_RPC_URL` 只用于 Solana。
- 输出为 JSONL + CSV（`results/` 目录），无 Notion 写入（Notion 功能已移除）。
- 无 JSON 输出格式。
- daemon（`scanner-daemon.ts`）的阈值/间隔/日上限为内置常量，不读配置文件；`config.yaml` 已删除，扫描参数统一由 `.env` 提供。

## 已知限制（未修复，见 CODE_REVIEW_2026-11-28.md C 类）

1. **token 精度查找失效**：USDT/USDC（6 位小数）余额会按 18 位小数解析，结果恒趋近 0，代币价值基本不参与阈值判定。
2. **多链全部打到 Ethereum**：URL 写死 `chainid=1`，配置里的 BSC/Polygon/Arbitrum/Base 实际查的是 ETH 主网同一批地址。
3. **Solana 派生路径非标准**：`m/44'/501'/0'/0'/{i}'` 与 Phantom/Sollet 的 `m/44'/501'/0'/0'` 不一致，派生出的地址与主流钱包不同。

以上三点意味着"命中"几乎只能来自原生币余额。这些属于扫描逻辑缺陷，本仓库当前不修复。

## 安装

```bash
cd wallet_scanner
npm ci
npm run build
cp .env.example .env   # 填入 ETHERSCAN_API_KEY 与 HELIUS_RPC_URL
```

## .env 配置说明（唯一配置来源）

| 变量 | 必填 | 说明 |
|------|------|------|
| `ETHERSCAN_API_KEY` | 是 | Etherscan API Key（免费版 3 calls/sec） |
| `HELIUS_RPC_URL` | 是 | Solana RPC 端点 |
| `CHAIN_ETHEREUM` 等 | 否 | 链开关，1=启用；全不启用时默认 ethereum+solana |
| `SCAN_DEPTH` | 否 | 每条助记词派生地址数，默认 5 |
| `THRESHOLD_USD` | 否 | 记录阈值，默认 5.0 |
| `ETHERSCAN_INTERVAL_MS` | 否 | Etherscan 调用间隔，默认 350 |
| `MAX_CONCURRENT` | 否 | Solana 并发上限，默认 1 |
| `SCAN_INTERVAL_MS` | 否 | Solana 请求间隔，默认 3000 |
| `ETH_TOKENS` / `SOL_TOKENS` | 是（daemon） | 代币合约/mint，格式 `SYMBOL=ADDR,SYMBOL=ADDR` |

## 使用

### CLI 扫描

```bash
node dist/cli.js --mnemonic-file ./mnemonics.txt
node dist/cli.js --mnemonic-file ./mnemonics.txt --chains ethereum,solana --depth 5
node dist/cli.js --mnemonic-file ./mnemonics.txt --threshold 5.0
```

结果写入：

- `results/<时间戳>_scan_results.jsonl`（逐条实时追加）
- `results/<时间戳>_scan_results.csv`（扫描结束后汇总）

### Daemon（持续扫描）

```bash
node dist/scanner-daemon.js
```

内置常量：随机助记词 2,000 条/天 + 暴力补全 ~19,800 条/天，Etherscan 日上限 90,000 次调用，阈值 $5。命中结果写 `found_wallets.txt`（含完整助记词，已被 .gitignore 覆盖，严禁提交）。

### 统计报告

```bash
# 默认只生成本地 stats.md，不会自动 git commit/push（避免调试污染主干）
bash update-stats.sh

# 如需自动提交并推送到 GitHub（cron 已默认带上 PUSH_STATS=1）：
PUSH_STATS=1 bash update-stats.sh
```

## 安全注意事项

1. **助记词文件权限**：`chmod 600 mnemonics.txt`
2. **不要提交扫描产物**：`found_wallets.txt`、`bruteforce_mnemonics.txt` 已在 `.gitignore`，`git status` 里出现它们说明忽略规则失效
3. **日志不含完整助记词**：daemon 的 FOUND 日志只打印前 40 字符

## 故障排除

- **Etherscan 限流**：调高 `ETHERSCAN_INTERVAL_MS`（daemon 固定 370ms）
- **API 返回 status=0**：余额按 0 处理并打 warning，检查 key 与日配额
- **daemon 起不来**：检查 `.env` 是否缺 `ETH_TOKENS`/`SOL_TOKENS`（daemon 强制要求）
