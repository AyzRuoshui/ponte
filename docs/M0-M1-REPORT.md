# Ponte Trade — M0 / M1 交账

日期：2026-12-06（提前于排期）
仓库：https://github.com/AyzRuoshui/ponte
M1 合约提交：`a4f8412`

## M0（原定 12/8）

| 项 | 状态 | 证据 |
| --- | --- | --- |
| 名称撞车检查 | 完成 | GitHub `ponte in:name` 共 3,954 个仓库；无同赛道贸易托管竞品。`eclipse-archived/ponte`（361 stars，归档）、`mcollina/ponte`（IoT 桥）、`pontem-network/pontem`（Move VM parachain）均不冲突。对外建议用 **Ponte Trade** 区隔。 |
| 仓库初始化 | 完成 | `ponte/`，git 已初始化，远程 `AyzRuoshui/ponte`（public）。 |
| 工具链 | 完成 | Foundry v1.10.1；solc 0.8.24；forge-std v1.17.0；OpenZeppelin v5.7.0。 |
| 工程配置 | 完成 | `foundry.toml`（optimizer 200、fuzz 256、invariant 64/32）、`remappings.txt`、`.gitignore`、`.env.example`。 |
| 架构/规格 | 完成 | `README.md`、`docs/SPEC.md`、`docs/THREAT_MODEL.md`。 |
| CI | 完成 | `.github/workflows/contracts.yml`：fmt / build / test。 |

## M1（原定 12/24，合约 v1）

| 项 | 状态 | 证据 |
| --- | --- | --- |
| 共享类型 | 完成 | `src/libraries/TradeTypes.sol`：Trade / Milestone / TradeStatus。 |
| 测试稳定币 | 完成 | `src/MockUSDG.sol`：6 decimals、ERC20、Pausable、1,000 USDG/小时 faucet。仅 Sepolia/本地使用。 |
| 供应商注册表 | 完成 | `src/SupplierRegistry.sol`：注册、保证金充值/提取、escrow operator 锁定/解锁/罚没、成交/争议计数、暂停、rescue、solvency 视图。 |
| 托管合约 | 完成 | `src/TradeEscrow.sol`：创建 PO、全额资金、1–5 里程碑、EIP-712 单据 attestation、挑战期、放款、取消/过期、逾期退款、争议冻结/拆分/罚没、pause、rescue、负债记账。 |
| 测试 | 完成 | 3 个 suite，**72 tests passed**；含完整生命周期、全部权限/边界、EIP-712 错误签名/过期/低置信度/bundle 不匹配、争议、退款、pause、rescue、2 个 fuzz（256 runs）。 |
| 覆盖率 | 完成 | 总行覆盖 **95.8%**；`TradeEscrow` 行覆盖 **97.78%**、函数覆盖 **100%**、分支 **62.63%**。 |
| 部署脚本 | 完成 | `script/Deploy.s.sol`；chain guard 只允许 421614（Arbitrum Sepolia）或 31337（anvil）。本地 anvil 全流程演练成功：MockUSDG / SupplierRegistry / TradeEscrow 部署、operator 注册、参数核对均通过。 |
| 合约体积 | 通过 | `TradeEscrow` runtime 19,129 B，低于 24,576 B 上限，余量 5,447 B。 |
| GitHub | 完成 | https://github.com/AyzRuoshui/ponte |

## 链接

- GitHub：https://github.com/AyzRuoshui/ponte
- 规格：`docs/SPEC.md`
- 威胁模型：`docs/THREAT_MODEL.md`
- 部署脚本：`script/Deploy.s.sol`
- 测试：`test/TradeEscrow.t.sol`、`test/SupplierRegistry.t.sol`、`test/MockUSDG.t.sol`

## 卡点

1. **Sepolia 部署未执行**：需要一个有 Arbitrum Sepolia 测试网 ETH 的部署钱包。当前只做了本地 anvil 演练，**未花任何真金 gas**。请给一个专用测试网私钥（只写入本地 `.env`，不会提交），或授权我生成新测试网钱包、把地址发你领水。拿到后我执行 `forge script` 并回填合约地址。
2. **HackQuest 报名**：按约定由你本人办理；不阻塞 M0/M1。
3. **M3 LLM key / M4 服务器**：按约定分别在 M3、M4 阶段提供，当前不阻塞。

## 下一步（M2，原定 12/25 开始）

- Agent：自然语言 RFQ → 结构化采购需求 → 3 家供应商报价 → landed cost 比价 + 一轮议价 → PO 生成。
- 单据流水线：PI / 发票 / 装箱单 / 提单副本的 bundle 规范化与哈希。
- 先用 fixtures / mock 报价跑通，不引入规则引擎降级；M3 接站内 LLM key 后切真实模型。
- 同步补 `DisputeModule.sol` 的接口设计与测试（M3 实现）。
