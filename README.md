# SeedScannooor

加密货币助记词/地址余额查询脚本集合，主代码位于 [`wallet_scanner/`](wallet_scanner/)。

- 使用说明与配置：[`wallet_scanner/README.md`](wallet_scanner/README.md)（配置以 `.env` 为准）
- 已知限制与未修复问题：见 [`wallet_scanner/README.md`](wallet_scanner/README.md) 的「已知限制」一节

## 目录结构

```
wallet_scanner/        # TypeScript 主程序（CLI、查询模块、测试与运维脚本）
mnemonics.txt          # 生成的助记词数据文件
.github/workflows/     # CI：构建与测试、助记词生成
optimization_plan.md   # 历史优化方案记录（部分已过期）
```

## 开发与测试

```bash
cd wallet_scanner
npm ci
npm run build
npm test
```

## 安全提醒

本仓库当前为公开仓库。**不要把任何真实钱包的助记词、私钥或 `.env` 提交进仓库。** 扫描结果文件（如 `found_wallets.txt`）已加入 `.gitignore`，请勿使用 `git add -f` 强制提交。
