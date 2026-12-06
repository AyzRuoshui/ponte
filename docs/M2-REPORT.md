# Ponte Trade — M2 交账（Agent 核心流水线）

日期：2026-12-07（早于排期 2027-01-07）
仓库：https://github.com/AyzRuoshui/ponte
更新：M3-A live 联调已完成，见 `docs/M3-REPORT.md`；本报告保留 M2 时点的 Agent 核心状态。

## 完成项

| 项 | 状态 | 证据 |
| --- | --- | --- |
| 自然语言 → 结构化 RFQ | 完成（mock） | `agent/src/providers/mock.mjs` + `fixtures/rfq.json`；live 模式走 `agent/src/providers/http.mjs` 的 OpenAI-compatible 接口。 |
| 3 家供应商报价 | 完成（mock） | `fixtures/quotes.json`：深圳/宁波/佛山三家，价格、MOQ、交期、运费、保险、起运港费用、付款条件各不相同。 |
| landed cost 比价 | 完成 | `agent/src/landedCost.mjs`：CIF、II、IPI、ICMS  gross-up、AFRMM、Siscomex/THD/handling、银行点差、USD/BRL 换算；按 landed unit cost 排序。 |
| 一轮议价 | 完成（mock） | `fixtures/negotiation.json`：宁波供应商从 US$ 11.45 降到 US$ 11.10，定金从 30% 降到 20%，交期 35→32 天；只在严格降价时接受。 |
| PO 生成 | 完成 | `agent/src/po.mjs`：30/60/10 里程碑、10% 供应商保证金、最后一段吸收分币误差、canonical JSON + SHA-256 `termsHash` + `ipfs://` 占位 URI。 |
| Mock / Live 双模式 | 完成 | `agent/src/providers/index.mjs`：`mock` 读 fixtures；`live` 需 `LLM_BASE_URL` / `LLM_API_KEY`，模型默认 `hy4-flash`；live 失败直接抛错，**没有规则引擎降级**。 |
| 测试 | 完成 | `node --test agent/test/*.test.mjs`：**22 tests passed**，含 landed cost 精确值、排序、schema 校验、PO 里程碑、hash 稳定性、live 缺 key/HTTP 500/非法 JSON/网络失败。 |
| CI | 完成 | GitHub Actions 增加 Node 20，跑 agent tests + demo。 |

## 关键数字（fixture）

- 采购：500 × LED panel 60x60 40W，NCM `9405.11.00`，目标 FOB US$ 12.50。
- 三家报价（FOB 单价）：深圳 11.80 / 宁波 11.45 / 佛山 12.10。
- 落地成本（USD/件）：深圳 25.64 / 宁波 24.47 / 佛山 26.46；宁波最低。
- 议价后：US$ 11.10/件，PO 总额 US$ 5,550；落地成本约 US$ 23.94/件。
- PO 里程碑：US$ 1,665 / 3,330 / 555；供应商保证金 US$ 555。
- `termsHash` 对相同输入稳定；示例输出在 `agent/examples/sample-output.json`。

## 链接

- Agent 说明：`agent/README.md`
- 流水线：`agent/src/pipeline.mjs`
- 落地成本：`agent/src/landedCost.mjs`
- PO：`agent/src/po.mjs`
- 示例输出：`agent/examples/sample-output.json`
- GitHub：https://github.com/AyzRuoshui/ponte

## Sepolia 部署（2026-12-07）

部署钱包：`0x02CfA847e11BCd77615F5a948E61926999b1780d`（余额 0.035 → 0.034857 ETH）。
链：Arbitrum Sepolia（421614）。部署与 operator 注册交易全部 `status=1`。

| 合约 | 地址 | 部署交易 |
| --- | --- | --- |
| `MockUSDG` | `0xB612Cd7928cE346A3803AC6D04C50361271E85Ca` | https://sepolia.arbiscan.io/tx/0xdb7e9a7032a2af008241ada5666b54fbf942e53b7748be881790896115df7598 |
| `SupplierRegistry` | `0xe678103b7D8a3d6947FdcafC86fb855FC5e92563` | https://sepolia.arbiscan.io/tx/0x8d21beeb118690a48506a88d78f480e02c7d3e2c3c641322fbbf6fa4b240fb43 |
| `TradeEscrow` | `0xe87257A688EB7B66908230710945681b5D1ff65d` | https://sepolia.arbiscan.io/tx/0xc8126854226523a845483bbb91779a50950f69feca9d36c07da9e0645344e5cc |

Operator 注册：https://sepolia.arbiscan.io/tx/0x8667104a8cc56adbd6154debd1811ee236afcd4499acec2633bc502493a28ae6
源码验证：Sourcify `exact_match`（creation + runtime）——[MockUSDG](https://repo.sourcify.dev/contracts/full_match/421614/0xB612Cd7928cE346A3803AC6D04C50361271E85Ca/) · [SupplierRegistry](https://repo.sourcify.dev/contracts/full_match/421614/0xe678103b7D8a3d6947FdcafC86fb855FC5e92563/) · [TradeEscrow](https://repo.sourcify.dev/contracts/full_match/421614/0xe87257A688EB7B66908230710945681b5D1ff65d/)
部署记录：`deployments/arbitrum-sepolia.json`

## 卡点

1. **Live LLM 未接**：按约定 M3 给站内 key；当前 mock 测试不依赖 key。Live adapter 已写好，但未对真实网关做联调。
2. **税模型是 fixture**：NCM `9405.11.00` 的 II/IPI/ICMS/AFRMM 等是演示参数，不是税务建议；真实采购前需报关行确认。
3. **无真实供应商/货代 API**：M2 是 mock 流水线，报价与单据均为 fixture。

## 下一步（M3）

- 接站内 `hy4-flash`，用真实 key 跑 RFQ/报价/议价联调；不做规则引擎降级。
- `DisputeModule.sol` + AI attestation 签名服务；把 PO 的 `termsHash` 与链上 `TradeEscrow` 对齐。
- 单据 bundle 规范化与证据存储（PI / 发票 / 装箱单 / 提单副本）。
