# Ponte Trade — M4 Report

日期：2026-12-07
范围：`DisputeModule` 部署到 Arbitrum Sepolia + 链上核对；live 全链路演示视频；提交材料补齐
结论：三件事完成。四个合约在 Arbitrum Sepolia 上可查，`DisputeModule` 已绑定 `TradeEscrow` 并完成 Sourcify `exact_match`；live 链路从「无 NCM」跑到 `verify-bundle: valid: true`；演示网站按收敛范围不做，attestation 服务保持本地。既有 **Agent 44/44、合约 83/83** 无回退。

## 1. DisputeModule 部署与链上核对

### 1.1 部署信息

- 网络：Arbitrum Sepolia，chainId `421614`
- RPC：`https://sepolia-rollup.arbitrum.io/rpc`
- deployer / owner / attestor / feeRecipient / arbitrator / appealArbitrator：`0x02CfA847e11BCd77615F5a948E61926999b1780d`
- 部署脚本：`script/DeployDisputeModule.s.sol`（`DeployDisputeModule`）
- 部署方式：默认参数，`arbitrator` / `appealArbitrator` 均为 deployer，`challengePeriod = 86400`
- 只使用测试网 gas；主网未触碰。

| 项目 | 值 |
| --- | --- |
| `DisputeModule` 地址 | `0xc7149eB5294708423d345c1e4f2870C0F8C1120c` |
| 部署 tx | `0xd79d6591e19f475b4a29f8b1889711d31972adeae12dc3e957d46598e1692d57` |
| 部署 block | `335595471` |
| 部署 gasUsed | `1,664,568` |
| 部署 status | `1`（成功） |
| `setDisputeModule` tx | `0x3b77866912cb8a6e4f38239c21109d1d70c70ae1d3a7a8df4152228e4e699606` |
| `setDisputeModule` block | `335595483` |
| `setDisputeModule` gasUsed | `30,170` |
| `setDisputeModule` status | `1`（成功，to = TradeEscrow） |
| 部署前余额 | `0.034857582247418043 ETH` |
| 部署后余额 | `0.034823628437343305 ETH` |

构造函数参数：

```text
escrow             = 0xe87257A688EB7B66908230710945681b5D1ff65d
arbitrator         = 0x02CfA847e11BCd77615F5a948E61926999b1780d
appealArbitrator   = 0x02CfA847e11BCd77615F5a948E61926999b1780d
challengePeriod    = 86400
```

### 1.2 链上核对结果

使用 `cast call` 重新读取（不是只看部署日志）：

| 检查项 | 链上返回 | 期望 | 结果 |
| --- | --- | --- | --- |
| `module.owner()` | `0x02CfA847e11BCd77615F5a948E61926999b1780d` | deployer | ✅ |
| `module.escrow()` | `0xe87257A688EB7B66908230710945681b5D1ff65d` | TradeEscrow | ✅ |
| `module.arbitrator()` | `0x02CfA847e11BCd77615F5a948E61926999b1780d` | deployer | ✅ |
| `module.appealArbitrator()` | `0x02CfA847e11BCd77615F5a948E61926999b1780d` | deployer | ✅ |
| `module.challengePeriod()` | `86400` | 86400 | ✅ |
| `escrow.disputeModule()` | `0xc7149eB5294708423d345c1e4f2870C0F8C1120c` | module | ✅ |
| `escrow.owner()` | `0x02CfA847e11BCd77615F5a948E61926999b1780d` | deployer | ✅ |
| `module` runtime code | `7,089 B` | 非空 | ✅ |

部署交易回执：`status = 0x1`，`contractAddress = 0xc7149e...1120c`；绑定交易回执：`status = 0x1`，`to = 0xe87257...f65d`。

### 1.3 Sourcify

- matchId：`61051874`
- creation / runtime：`exact_match`
- verifiedAt：`2026-12-06T22:11:33Z`
- URL：`https://repo.sourcify.dev/contracts/full_match/421614/0xc7149eB5294708423d345c1e4f2870C0F8C1120c/`

部署记录已回填到 `deployments/arbitrum-sepolia.json`，包含 `contracts.DisputeModule`、`disputeModuleBinding`、`balanceAfterM4` 和 Sourcify 条目。

### 1.4 复现命令

```bash
export PATH="$PATH:$HOME/.config/.foundry/bin"
source .env

forge script script/DeployDisputeModule.s.sol:DeployDisputeModule \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --broadcast --slow

MOD=0xc7149eB5294708423d345c1e4f2870C0F8C1120c
ESC=0xe87257A688EB7B66908230710945681b5D1ff65d
cast call "$MOD" 'owner()(address)' --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL"
cast call "$MOD" 'escrow()(address)' --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL"
cast call "$MOD" 'challengePeriod()(uint256)' --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL"
cast call "$ESC" 'disputeModule()(address)' --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL"
```

## 2. Live 演示视频

### 2.1 视频文件

- 仓库路径：`docs/demo/ponte-m4-demo.mp4`
- GitHub：`https://github.com/AyzRuoshui/ponte/blob/main/docs/demo/ponte-m4-demo.mp4`
- 规格：1280×720，H.264，30 fps，66.8 s，约 0.8 MB，无音轨
- 形式：**live 运行的终端回放**（命令与输出为实际 live 运行的摘要渲染，不是逐字屏幕录像）+ 四合约地址页 + 真实 Sourcify `DisputeModule` 页面截图

章节：

| 时间 | 内容 |
| --- | --- |
| 00:00 | 片头：Ponte Trade / M4 live demo |
| 00:05 | 第一次 live：无 NCM → 候选 → `AWAITING_NCM_CONFIRMATION` |
| 00:16 | 第二次 live：人工确认 `9405.42.00` → 三报价 → landed → 议价 → PO + bundle |
| 00:29 | `verify-bundle`：`valid: true`，两个 hash 重算一致 |
| 00:37 | Sepolia 四合约总览（本地渲染页） |
| 00:44 | 四合约地址大图（MockUSDG / SupplierRegistry / TradeEscrow / DisputeModule） |
| 00:53 | Sourcify `DisputeModule` 真实页面：`Exact Match`、地址、部署 tx、block 335,595,471 |
| 01:01 | 片尾 |

### 2.2 Live 运行数据

运行配置：显式 `--mode live`；`hy4-flash`；SSE 流式；`reasoning_effort=no_think`；`max_tokens=8000`。`.env` 默认仍是 `LLM_MODE=mock`；key 只在 `.env`，未进入仓库。

1. 输入 `agent/fixtures/buyer-request-no-ncm.txt`：500 件 Painel de LED 60x60 40W，目的地 São Paulo，未给 NCM。
2. 第一次 live：`status = AWAITING_NCM_CONFIRMATION`，RFQ `RFQ-LED-60X60-40W-SP-001`；候选：
   - `9405.42.00`，confidence `0.82`
   - `9405.11.00`，confidence `0.35`
   - `8539.52.00`，confidence `0.25`
3. 人工固定输入确认 `9405.42.00`；`selectedFromCandidates: true`，`confirmedBy: "human"`。模型没有自行选择。
4. 第二次 live（`--resume` 复用同一 RFQ）：

| 项目 | 结果 |
| --- | --- |
| 报价 Q1 / Q2 / Q3 | `12.35` / `12.90` / `11.98` USD |
| landed unit Q3 / Q1 / Q2 | **19.29** / 19.91 / 20.85 USD |
| 议价 | Q3 → `Q-LED60-SZ-003-R1`，`11.50` USD，accepted |
| PO | `PONTE-PO-20261206-001`，总额 **5,750 USD**，unit **11.50 USD** |
| landed total | `9,281.69 USD` / `50,306.75 BRL`，landed unit `18.56 USD` |
| 里程碑 | `1,725 / 3,450 / 575` USD（30/60/10） |
| 供应商 bond | `575 USD` |
| termsHash | `0x0fc7d46b1836abc61ecfbe3f4a3b563111e40a26150c0b727bd4a7b468110790` |
| bundleHash | `0xd4b1e7b1c05a61149fea96ab4764e74f6036d74e179965b1abed93dd74436ef5` |
| `verify-bundle` | `valid: true`；重算两个 hash 与上述值一致 |

live 产物：

- `agent/examples/m4-live-await.json`
- `agent/examples/m4-live-output.json`
- `agent/examples/m4-live-bundle.json`
- `agent/examples/m4-live-verify.json`

说明：await 结果里的 `ncm: "00000000"` 是 schema 的占位符，状态仍是 `AWAITING_NCM_CONFIRMATION`，不会继续报价；人工确认后才进入报价/PO。不是模型自行给出 NCM。

### 2.3 视频素材与限制

- 四合约总览：`docs/demo/sepolia-overview.html` / `.png`，包含四个地址、runtime size、Sourcify match id、owner/binding、部署 tx 摘要。
- 地址大图：`docs/demo/sepolia-addresses.png`。
- 真实 Sourcify 截图：`docs/demo/sourcify-dispute-module.png`（`Exact Match`、`DisputeModule`、deployer、tx、block、code size）。
- 当前录制环境访问 Arbiscan 被 Cloudflare 403 拦截，Blockscout 返回 503；因此视频**没有伪造 Arbiscan 页面**，而是使用真实 Sourcify 页面 + 本地四合约 dashboard。这个限制在 README 也写明。

## 3. 提交材料清单

| 材料 | 状态 | 位置 |
| --- | --- | --- |
| `DisputeModule` 部署地址 / tx / block / gas | ✅ | `deployments/arbitrum-sepolia.json`、README |
| `setDisputeModule` 生效与链上核对 | ✅ | 本报告 §1.2、README |
| Sourcify `exact_match` | ✅ | 本报告 §1.3、README |
| 演示视频 | ✅ | `docs/demo/ponte-m4-demo.mp4` |
| 视频 README 入口 | ✅ | README `## M4 live demo` |
| 四合约地址 | ✅ | README 部署表、`docs/demo/sepolia-addresses.png` |
| M3 / M3-B / M4 报告入口 | ✅ | README `## Milestone reports` |
| M4 live 示例 | ✅ | `agent/examples/m4-live-*.json` |
| attestation 服务保持本地 | ✅ | 只监听 `127.0.0.1`，未部署公网 |
| 演示网站 | 按范围不做 | — |
| key 只放 `.env` | ✅ | `.env` 600、git 忽略；示例已检查无 key |

## 4. 测试与回归

| 套件 | 结果 |
| --- | --- |
| Agent（`node --test agent/test/*.test.mjs`） | **44 / 44 通过** |
| 合约（`forge test`） | **83 / 83 通过** |

M4 没有修改合约逻辑或 Agent 业务逻辑；本次只新增部署记录、演示素材、README 与报告。测试在提交前复跑，确认相对 M3-B 的 44/44、83/83 无回退。

复现：

```bash
cd ponte
export PATH="$PATH:$HOME/.config/.foundry/bin"
forge test
npm install --prefix agent
node --test agent/test/*.test.mjs
node agent/src/verify-bundle.mjs agent/examples/m4-live-bundle.json
```

## 5. 卡点 / 风险

1. **Arbiscan 在当前环境不可渲染**：Cloudflare 403 / Blockscout 503。视频用真实 Sourcify 页面和本地 dashboard 替代，没有伪造浏览器截图；如果评审必须看 Arbiscan 实拍，需要在可访问 Arbiscan 的网络重录这一段。
2. **视频是 live 输出的回放，不是逐字屏幕录像**：终端命令和关键数字来自实际 live 运行，但为了可读性做了摘要排版；`verify-bundle` 与 Sourcify 页面是实际输出/页面。README 和本报告都明确标注。
3. **attestation 只在本地**：`127.0.0.1`，未上公网；评审无法直接调用远端签名服务。这是按 M4 约束执行。
4. **DisputeModule 的 arbitrator 仍是 deployer EOA**：不是多签/仲裁委员会，也不是链上自主 AI；生产化需要替换为多签并限制单方改期。
5. **NCM 仍是建议**：人工确认只代表进入 landed cost 的输入已确认，正式报关仍需巴西 customs broker 复核。
6. **bundle 的 `termsHash` 是 SHA-256**：`TradeEscrow` 只作为 opaque bytes32 存储；创建 trade 时必须原样传入，不能重新序列化。
7. **没有演示网站**：按用户 M4 收敛范围不做；README 不提供前端地址。
8. **主网未部署**：只使用 Arbitrum Sepolia；没有主网 gas 支出。

## 6. 交付状态

- M4 commit：`b5d73c7`（`feat(m4): deploy DisputeModule, add live demo and submission package`）
- 仓库：`https://github.com/AyzRuoshui/ponte`
- 本报告：`docs/M4-REPORT.md`
- 视频：`docs/demo/ponte-m4-demo.mp4`
- 部署记录：`deployments/arbitrum-sepolia.json`

M4 到此收敛：不做演示网站；`DisputeModule` 已在 Sepolia 可查并完成绑定核对；live 链路和视频已交付；attestation 保持本地；既有测试基线未回退。
