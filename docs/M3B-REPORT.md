# Ponte Trade — M3-B Report

日期：2026-12-07
范围：NCM 推荐 + 人工确认、DisputeModule、EIP-712 attestation 服务、单据 bundle
结论：四项全部完成；Agent 44/44、合约 83/83；live 全链路已跑通「无 NCM → 推荐 → 人工确认 → 出 PO + bundle」。

## 1. 做了什么

### 1.1 NCM 推荐 + 人工确认

- 新增 `agent/src/ncm.mjs`：NCM 规范化（`9405.11.00` / `94051100`）、占位符识别、候选校验、人工确认记录。
- `pipeline` 在 RFQ 没有可用 NCM 时返回 `status: "AWAITING_NCM_CONFIRMATION"`，只返回 `ncmRecommendation`，**不生成 quotes / landed cost / PO**。
- LLM prompt 要求最多 3 个候选，每个带 `code`、`confidence`、`rationale`、`evidence`；明确“不替用户选、不作法律结论”。
- 只有调用方传入的 `confirmedNcm` 且在候选列表内才继续；候选外的代码直接报错，不会由模型自行选定。
- CLI 新增 `--resume <result>` 和 `--confirm-ncm <code>`，复用第一次的 RFQ，不重新解析买家原文。
- 新增 fixtures：`rfq-no-ncm.json`、`ncm-recommendations.json`、`buyer-request-no-ncm.txt`。
- 新增 `agent/test/ncm.test.mjs` 6 个测试。

关键修正：live 模型曾把缺失 NCM 输出为 `00000000`。`normalizeNcm` 现在把全零码视为占位符（NCM chapter 从 01 开始），不会绕过人工确认节点。

### 1.2 DisputeModule

新增 `src/DisputeModule.sol`，与 `TradeEscrow` 的争议 hooks 对接：

- `openDispute(tradeId, milestoneIndex, reasonHash)`：仅买卖双方；检查 milestone 未释放/未争议；调用 `TradeEscrow.freezeForDispute` 冻结该里程碑。
- `proposeResolution(...)`：AI arbitrator 提出 supplier/buyer 拆分、可选 bond slash、evidenceHash；不立即执行。
- `appeal(...)`：买卖双方在挑战期内可上诉给人工 appeal arbitrator。
- `finalize(...)`：挑战期后任何人可执行 AI 方案。
- `resolveAppeal(...)`：人工 arbitrator 替换方案并立即执行。
- `_execute` 先 `slashSupplierBond`，再 `resolveDispute`，顺序符合 `TradeEscrow` 的状态约束。
- 支持全额退买家（supplierAmount=0）的退款路径；bond slash 上限为 trade.supplierBond。
- `setArbitrator` / `setAppealArbitrator` / `setChallengePeriod` 仅 owner，挑战期限制 1 小时–30 天。
- 新增 `script/DeployDisputeModule.s.sol`：chain guard 421614/31337，部署后调用 `setDisputeModule`。
- 新增 `test/DisputeModule.t.sol` 10 个测试：冻结、权限、AI 方案、挑战期、全额退款、bond slash、人工上诉、非法拆分/超额 bond、窗口过期。

### 1.3 attestation 签名服务

- 新增 `agent/src/attestation.mjs`：EIP-712 `DocumentAttestation`，domain `EIP712("Ponte","1")`，字段与 `TradeEscrow` 完全一致：
  `tradeId, milestoneIndex, bundleHash, confidence, expiry, nonce`。
- 提供 `signAttestation`、`verifyAttestation`、`recoverAttestationSigner`、`signBundleAttestation`；签名/验签均不返回私钥。
- 新增 `agent/src/attestation-server.mjs`：`GET /health`、`POST /sign`、`POST /verify`；支持 `x-ponte-token` 共享密钥；默认只监听 `127.0.0.1`。
- 新增 `agent/test/attestation.test.mjs` 8 个测试：签名/验签、篡改、错误 signer、非法 confidence/bundleHash/chainId、确定性 digest、bundleHash 读取、HTTP 路由与 token。
- 新增 `test/Attestation.t.sol`：按 Solidity 侧 domain/typehash 手算 digest，与 `TradeEscrow.hashAttestation` 对齐。
- `.env.example` 增加 `ATTESTOR_PRIVATE_KEY`、`ATTESTATION_CHAIN_ID`、`ATTESTATION_VERIFYING_CONTRACT`、`ATTESTATION_HOST/PORT/TOKEN`；真实 key 只放 `.env`（600、git 忽略）。

### 1.4 单据 bundle

- 新增 `agent/src/bundle.mjs`：
  - `version: "1.0"`、`createdAt`、`rfq`、`quotes`、`negotiation`、`po`、`milestones`、`termsHash`、`bundleHash`。
  - `termsHash` 必须等于 `po.termsHash`，并重新按 `computeTermsHash(po.terms)` 校验。
  - `bundleHash = 0x + SHA-256(stableStringify(bundle without bundleHash))`。
  - `verifyBundle` 重算两个 hash，检测字段篡改、PO/RFQ 不一致、bundleHash 不匹配。
- `agent/src/po.mjs` 导出 `computeTermsHash`；`stableStringify` 修正为与 `JSON.stringify` 一致地省略 `undefined` 对象字段，保证 bundle 落盘/重载后 hash 不变。
- `pipeline` 在 PO 生成后自动挂 `bundle`；CLI 新增 `--bundle-out <path>`。
- 新增 `agent/src/verify-bundle.mjs` 和 6 个 bundle 测试（含 JSON round-trip）。
- live bundle 已用 `verify-bundle` 验证通过，`termsHash` 与 PO 一致。

## 2. 测试结果

| 套件 | 结果 |
| --- | --- |
| Agent（`node --test agent/test/*.test.mjs`） | **44 / 44 通过** |
| 合约（`forge test`） | **83 / 83 通过** |
| 其中：TradeEscrow / Registry / MockUSDG 既有测试 | 72 / 72，无回退 |
| 其中：DisputeModule | 10 / 10 |
| 其中：Attestation digest | 1 / 1 |

Agent 测试构成：既有 23 + NCM 6 + attestation 8 + bundle 6 + provider 新增 1 = 44。

## 3. live 验收关键数字

配置：`LLM_MODE=mock` 为默认；验收显式 `--mode live`，`hy4-flash`，SSE 流式，`reasoning_effort=no_think`，`max_tokens=8000`。全程无规则引擎降级。

流程：

1. 输入 `agent/fixtures/buyer-request-no-ncm.txt`（500 件 LED panel，未给 NCM）。
2. 第一次 live：`status = AWAITING_NCM_CONFIRMATION`，RFQ `RFQ-BR-LED-60X60-001`，NCM 为 `NOT_INFORMED`。
3. 模型候选（2 个，未超过 3 个上限）：
   - `9405.42.00`，confidence 0.84
   - `8539.52.00`，confidence 0.52
4. 人工确认 `9405.42.00`（固定输入，不是 pipeline 自动选择）；`confirmedBy: "human"`，`selectedFromCandidates: true`。
5. 第二次 live（`--resume` 复用同一 RFQ）：3 家报价 → landed cost → 一轮议价 → PO。

关键数字：

| 项目 | 结果 |
| --- | --- |
| 报价 | Q1 12.35 / Q2 12.90 / Q3 11.85 USD |
| landed unit | Q3 **19.18** / Q1 20.01 / Q2 20.98 USD |
| 议价 | Q3 → Q3-REV1，11.40 USD，accepted |
| PO | `PONTE-PO-20261206-001`，总额 **5,700 USD** |
| 里程碑 | 1,710 / 3,420 / 570 USD（30/60/10） |
| 供应商保证金 | 570 USD（10%） |
| PO termsHash | `0x8faffd34122e4435b9526c9dd0ced2ab8d427e296ff66386867762341ed78a44` |
| bundleHash | `0x1a04bb75251ccf32339ff49201ce5fa89f6aa2fe26c8e14933f92ac2497909ee` |
| bundle.termsHash | 与 PO termsHash 相同 |
| bundle 校验 | `valid: true` |

live 产物：

- `agent/examples/m3b-live-await.json`
- `agent/examples/m3b-live-output.json`
- `agent/examples/m3b-live-bundle.json`

说明：第一次 live 模型把缺失 NCM 输出成 `00000000`，已修正为占位符并重跑；模型还省略了 `destinationPort`，provider 只填 `TBD` 占位，不推断港口。验收最终数据以上表为准。

## 4. 卡点 / 风险

1. **DisputeModule 尚未部署到 Sepolia**：合约和部署脚本已完成，测试通过；本里程碑未花测试网 gas。需要时运行 `script/DeployDisputeModule.s.sol`，部署后再把 module 地址写入部署记录。
2. **AI arbitrator 是地址，不是链上自主 AI**：MVP 由持有 arbitrator key 的服务调用 `proposeResolution`；人工 appeal arbitrator 是第二把 key。生产应换成多签/仲裁委员会，并限制单方改期。
3. **NCM 为建议，不是法律结论**：人工确认只表示“进入 landed cost 的输入已确认”，正式报关仍需巴西 customs broker 复核。
4. **bundle 的 `termsHash` 是 SHA-256**：`TradeEscrow` 只把它当 opaque bytes32 存储；M4 创建 trade 时必须原样传入该值，不能重新序列化。
5. **live 模型字段缺失**：已对非关键展示字段做 `TBD` 归一化；NCM、数量、价格、目的地、截止期不由代码补全。若评审要求更严格的字段完整性，需要加强 prompt 或加一次 schema repair（会增加 LLM 调用）。
6. **演示站/视频未开始**：M4 由三秋提供服务器子域名与部署方式；不采用 Vercel/临时隧道。
7. **主网未部署**：仅 Arbitrum Sepolia；没有真实主网 gas 支出。

## 5. 复现命令

```bash
cd ponte
export PATH="$PATH:$HOME/.config/.foundry/bin"

# contracts
forge test

# agent
npm install --prefix agent
node --test agent/test/*.test.mjs

# mock NCM gate
node agent/src/cli.mjs --rfq-fixture agent/fixtures/rfq-no-ncm.json --out /tmp/await.json
node agent/src/cli.mjs --resume /tmp/await.json --confirm-ncm 9405.11.00 \
  --out /tmp/resume.json --bundle-out /tmp/bundle.json
node agent/src/verify-bundle.mjs /tmp/bundle.json

# live acceptance (requires .env key; consumes quota)
node agent/src/cli.mjs --mode live --input agent/fixtures/buyer-request-no-ncm.txt --out /tmp/live-await.json
node agent/src/cli.mjs --resume /tmp/live-await.json --confirm-ncm <candidate> --mode live \
  --out /tmp/live-final.json --bundle-out /tmp/live-bundle.json
node agent/src/verify-bundle.mjs /tmp/live-bundle.json
```

## 6. 交付状态

- 合约：`src/DisputeModule.sol`、`test/DisputeModule.t.sol`、`test/Attestation.t.sol`、`script/DeployDisputeModule.s.sol`。
- Agent：NCM、bundle、attestation 服务、CLI resume、fixtures、tests、live 示例。
- 文档：本报告、根 README / agent README 更新。
- 实现 commit：`0933a65`（`feat(m3b): add NCM confirmation gate, dispute module, attestation service and bundle`）。
- 仓库：`https://github.com/AyzRuoshui/ponte`
- 报告：`docs/M3B-REPORT.md`
