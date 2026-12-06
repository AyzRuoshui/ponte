# Ponte Trade — M3 交账（Live LLM 联调）

日期：2026-12-07
仓库：https://github.com/AyzRuoshui/ponte
范围：M3-A，真实 `hy4-flash` 接入与全链路联调；M3-B（DisputeModule / attestation 签名服务）尚未开始。

## 完成项

| 项 | 状态 | 证据 |
| --- | --- | --- |
| OpenCode 安装与配置 | 完成 | VM 上 OpenCode `v2.4.3`，provider `winetoken` → `https://www.winetoken.asia/v1`，model `hy4-flash`；最小 `opencode run` 返回 OK。 |
| 站内 API 连通 | 完成 | `GET /v1/models` 200，39 个模型，`hy4-flash` 在列表内；最小 chat 请求 200，约 2.9s。 |
| 非流式超时定位 | 完成 | 完整 RFQ prompt 在非流式请求下约 61s 被网关断开：`503 upstream connect error or disconnect/reset`。用 OpenCode 包一层执行同一 CLI 仍是同一错误，确认是传输/网关时限，不是 OpenCode 或本机资源。 |
| 流式 + 降思考 | 完成 | `LLM_STREAM=true`，`LLM_THINKING=disabled`，`LLM_REASONING_EFFORT=no_think`，`LLM_MAX_TOKENS=8000`，`LLM_TIMEOUT_MS=180000`；同一 RFQ 约 4s 返回。 |
| Live 全链路 | 完成 | OpenCode 内执行 `node agent/src/cli.mjs --mode live --input /tmp/buyer-request-ncm.txt`，RFQ → 3 报价 → landed cost → 议价 → PO 全部成功。 |
| Agent 测试 | 完成 | `node --test agent/test/*.test.mjs`：**23 tests passed**，新增 SSE 流式解析测试与 `reasoning_effort` 断言。 |
| 无规则引擎降级 | 保持 | live 缺 key、HTTP 错误、流结束无内容、非法 JSON 均直接抛 `ProviderError`；没有 mock/规则引擎兜底。 |

## Live 结果（OpenCode 执行，2026-12-07）

输入：500 × LED panel 60x60 40W，NCM `9405.11.00`，目标 FOB US$ 12.50，São Paulo，30/60/10。

- 三家 FOB 单价：深圳 `12.40` / 广州 `13.15` / 佛山 `11.95`
- landed unit：佛山 `19.33` 最低，胜出 `RFQ-2026-001-Q3`
- 议价：接受，`RFQ-2026-001-Q3-REV`，US$ `11.60`/件
- PO：`PONTE-PO-20261206-001`，总额 US$ `5,800`
- 里程碑：`1,740 / 3,480 / 580`
- 供应商保证金：US$ `580`
- 示例输出：`agent/examples/live-sample-output.json`

Live 输出不是确定性的；同一 fixture 的两次运行报价和金额会不同，这是 LLM 生成的正常差异，不能当作 fixture 断言。

## OpenCode 说明

- OpenCode 只作为执行器和开发环境，不替代 Ponte 自己的 Agent 运行时。
- 项目 CLI 仍走 `agent/src/providers/http.mjs`，key 只从项目根 `.env` 读取（600，git 忽略），没有写进仓库或 OpenCode 项目配置。
- OpenCode 的 `winetoken/hy4-flash` provider 使用它自己的全局配置；这次 live 结果由项目 CLI 产生。

## 卡点 / 风险

1. **NCM 缺失**：买家原文没有 NCM 时，模型会按提示返回 `NOT_INFORMED`；landed cost 需要 8 位 NCM。本轮的 live 输入显式补了 `NCM 9405.11.00`。M3-B 需要加“NCM 推荐 + 人工确认”步骤，不能让模型猜。
2. **网关 60s 非流式时限**：必须保持 `LLM_STREAM=true`；非流式长 prompt 会 503。流式下 `reasoning_effort=no_think` 很关键，否则可能把 `max_tokens` 全耗在 reasoning 上。
3. **额度**：站内 key 限额 ¥10；本轮请求后网关显示 `hy4flash-free` 额度约 54%。继续联调前先做小请求，避免无意义重跑。
4. **M3-B 未做**：`DisputeModule.sol`、AI attestation 签名服务、PI/发票/装箱单/提单 bundle、PO `termsHash` 与链上 `TradeEscrow` 对齐。

## 链接

- Live provider：`agent/src/providers/http.mjs`
- Provider 工厂：`agent/src/providers/index.mjs`
- Live 示例：`agent/examples/live-sample-output.json`
- NCM 输入 fixture：`agent/fixtures/buyer-request-ncm.txt`
- GitHub：https://github.com/AyzRuoshui/ponte
