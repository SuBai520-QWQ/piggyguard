# PiggyGuard 提交前审计报告

日期：2026-12-03。基准提交：`3969bd059bc591e06a2a4241fdedc22d94ef9aa5`，结论针对该提交加交接时的工作区改动，不代表已部署合约的状态。

本次按 `AUDIT-REPORT-BRIEF.md` 收尾：承接已经完成的审计，补完 guard migration scope 分析，整理证据及改动裁定，并亲跑全量测试。本次没有改动合约、脚本、测试、依赖、部署地址或 broadcast 记录，也没有打开图片、部署或操作真实钱包。前任留存的实质代码改动全部保留，具体理由逐项见第 6 节。

最终实跑结果：**7 个测试套件，142 通过，0 失败，0 跳过**，与收尾简报给定的 142/142 一致。固定布线下的主要逻辑缺陷已有修复和回归证据；跨 guard / callback 的在线迁移、真实网络计费及部署兼容性仍有明确边界，不能由本地全绿推导为已验证。

## 1. 范围、方法与证据口径

审计对象包括 `src/` 原有四个合约、新增 `src/math/FullMath.sol`、`script/Deploy.s.sol` 中四个入口、`script/Demo.s.sol`、全部测试及 mock、`foundry.toml`、`remappings.txt`、两个 vendored 依赖，以及改动中的 README 和环境变量示例。

本报告用现有代码和 `git diff` 核对前任日志中的分析、修复与测试，不把日志中的“准备检查”标题当作已经完成的验证。行号均指本次交接的代码现状；发现编号是本报告的编号。源码可证明的本地行为、已有回归测试证明的行为、尚需网络证据的行为分别写明。

| 证据 | 内容与用途 |
|---|---|
| `AUDIT-BRIEF.md`、`AUDIT-BRIEF-2.md` | 全量清单、129/130 交接基线、逐项裁定及资金回归要求。 |
| `audit-run7.log:4077`、`:4229` | 实际复现 `testDeploymentAndDemoScriptWiring` 的 `6 != 7` 失败及 129/130 基线说明。 |
| `audit-run7c.log:257`、`:828` | 缺少 `ActionIgnored` 回执订阅的原因，以及补齐七条订阅后的验证记录。 |
| `audit-run7c.log:2846`、`:6298` | 重跑接线替换 callback、遗留预付费的资金问题，以及限制 broadcast 作用域的修正原因。 |
| `audit-run8.log:326`、`:548`、`:582` | payable mock 失真修正、139 个测试通过记录、恢复旧 executor 和 Cron 退订重试的后续修复。 |
| `audit-run8.log:4733`、`:8444`、`:9374` | 后续 141 个测试通过说明、Cron 使用来源块去重的依据边界、排序相关四个定向测试实跑。 |
| `audit-run8.log:9390` 至结尾 | 未完成的 guard rotation / event namespace / migration scope 分析入口；本报告第 2 节完成该项。 |
| 当前 `git diff`、新增数学库及四个新增测试文件 | 最终实现和改动裁定的直接依据；不沿用已被后续改写的日志中间版本。 |
| 本次 `/home/hatch/.foundry/bin/forge test` | 最终 142/142 的直接证据，完整汇总见第 7 节。 |

严重级按策略执行、账本安全、原生测试币费用和可恢复性评估。Vault 是 mock 账本，没有真实 ERC20 入金、兑换或赎回；因此“重复出售”等描述指策略和账本行为，不能冒充真实代币被盗的证明。处置中的“接受风险”指保留在当前测试网演示范围内并披露限制，不代表用户已批准生产使用或在线迁移。

## 2. 最后一项分析：guard migration scope

### 2.1 可以确定的身份与重放保护范围

- `AbstractCallback.sol:18` 的 `_CALLBACK_SENDER`、`AbstractPayer.sol:26` 的 `_SERVICE_PROVIDER` 和 `PiggyGuardCallback.sol:36` 的 `vault` 都是 immutable。原 callback 不能改成认证另一个 guard，也不能改指向另一个 vault；更换这些身份需要新 callback。
- `PiggyGuardReactive.sol:194` 的 `actionCounter` 属于单个 guard，三个动作共用该计数器；`:537`、`:564` 的退出重试沿用原 pending id。单个 guard 内，不同动作不会合法分配相同 id。
- `PiggyVault.sol:95` 的成交水位按动作类型区分；`:106`、`:181` 的保存/恢复按 **executor 地址** 区分。新 executor 从零开始，切回旧 executor 恢复其四个水位；重复设置同一个 executor 不清空历史。`testReturningExecutorRestoresSpentIds` 已覆盖恢复旧身份。
- `PiggyVault.sol:66`、`:67`、`:72` 的结果事件没有 executor、guard 或配置 epoch。`PiggyGuardReactive.sol:373` 只筛来源链、vault 地址和结果 topic，`:416` 再筛动作和精确 id；`ActionIgnored` 只在其两字段均等于 pending id 时确认。它没有迁移身份这一层筛选。
- `setCallback`（`PiggyGuardReactive.sol:244`）只更新目的地址；`setVault`（`:256`）替换订阅并在替换旧 vault 时清 latch，但都不是跨链迁移事务。`WireUpBase`（`script/Deploy.s.sol:151`）遇到既有 executor 的 guard/proxy/vault 不匹配会拒绝，提供的是匹配布线的幂等重跑，并非迁移工具。

**结论：固定 `(guard, callback, vault)` 布线中，现有修复具备同一逻辑动作的幂等性；保存 executor 水位解决了切回同一个地址的历史丢失。它们没有实现跨 callback / guard 身份的全局恰好一次执行，也没有实现迁移 epoch 隔离。**

### 2.2 代码可推导的迁移风险

**同一个 guard 更换 callback。** 假设 C1 已替 G 执行 take-profit id=1，但成功回执尚未到 G；初始 risk=2、safe=100、价格=130，成交后为 risk=1、safe=230。管理员换到同样认证 G 和 V 的新 C2，并调用 `V.setExecutor(C2)`。C2 没有保存水位，所以 `lastTakeProfitId=0`。G 仍持有 pending id=1；调用 `forceCheck(130e8)` 或等待超时会重试同一个 id。C2 满足双重认证且是当前 executor，V 便再次出售一半，成为 risk=0.5、safe=295。出处为 `PiggyVault.sol:194`、`:199`、`:319`、`:348`，以及 `PiggyGuardReactive.sol:314`、`:462`、`:564`。这是管理员主动迁移后，原幂等作用域改变的静态反例；不是陌生地址绕过认证。

**新 guard 复用原 vault。** G2 的计数器从头开始。若迁移存在订阅重叠或旧结果延迟交付，使 G2 在 pending take-profit id=1 时收到 G1 的同 vault、同类型、同 id 成功事件，`:438` 会将 G2 的 pending 清零并维持成功 latch，即使 G2 的实际 callback 未执行。后续超时只检查非零 pending，因而不能纠正这次误确认。两个 guard 的动作 id 相等不等于同一个逻辑动作。该场景取决于迁移顺序与网络投递，但结果事件缺少身份、处理函数缺少 epoch 是已确定的代码事实。

**单独换 vault 或改策略配置也不取消已发出的 callback。** 订阅清理不是对网络在途消息的撤销；callback 仍指向其 immutable vault。阈值由请求携带，Vault 校验请求中的阈值，不读取 Lasna 后来更新的配置。`resetLatches()` 则明确表示创建新 crossing，不能当成不确定投递的幂等重试工具。操作含义分别见 `PiggyGuardReactive.sol:256`、`:282`、`:296` 和 `PiggyVault.sol:241`、`:314`、`:387`。

### 2.3 裁定与未决证据

此项分析完成，登记为 **M-08：迁移身份边界**。保留前任按 executor 保存水位的修复，它正确解决其声称的“恢复同一 executor”问题；不将它扩大解释为迁移协议。本次遵守收尾范围，仅报告，不新增协议、合约或测试改动。

固定布线演示接受该限制；任意热迁移没有安全保证，特定迁移流程能否避免上述风险仍为**未决**。缺少的证据包括：实际迁移顺序及对在途请求的处理方案、订阅生效与历史/延迟日志投递规则、旧 callback 是否全部结算的可核验记录，以及包含两个 guard / callback 的迁移集成复演。现有 142 个测试不能补足这些证据。若要宣称支持热迁移，需要单独明确持久动作身份或迁移隔离方案并验证；本报告不臆造网络保证，也不认定已经发生上述链上事故。

## 3. 发现清单

### Critical

在现有证据支持的审计范围内，无 Critical 发现。没有把 mock 账本策略错误定性为真实资产盗取。

### High

| 编号、位置 | 问题与触发场景 | 影响 | 处置、回归及依据 |
|---|---|---|---|
| **H-01** `src/PiggyGuardReactive.sol:416` `_onVaultResult`、`:455` `_rearmStaleLatches`、`:564` `_requestTakeProfit` | 旧逻辑把成功回执也当成清 latch，持续同侧价格可再卖；超时/skip 又分配新 id，慢投递和原请求都成功时可重复成交。非精确 id 匹配也可能错误关闭其他请求。 | 同一次 crossing 本应只卖 50%，实际可多次减仓；丢回执可导致反复付费。 | **已修，保留。** 成功及精确 replay 回执仅清 pending，维持 crossing latch；skip、超时及 `forceCheck` 重用原 id，结果不得发送新请求；延迟 skip 不能推翻成功，原样设置阈值不重置。`test/AuditRegression.t.sol:88`、`:104` 联合真实 payload、认证、成交和回执回归；Reactive 的 exact-id、late-skip、manual-recovery 测试补齐状态边界。日志 `audit-run7c.log:257` 及当前 diff 可追溯。迁移例外见 M-08。 |
| **H-02** `src/PiggyGuardReactive.sol:625`、`src/PiggyGuardCallback.sol:82`、`src/PiggyVault.sol:387` | 原 DCA payload 只有 id，Vault 只读当前价格，未重查策略带；先请求的 Cron 买入可晚于 stop-loss / take-profit 到达。 | 即便 Lasna 已进入退出模式，已在途的买入仍可重新建立风险仓位，违背策略优先级。 | **已修，保留。** 三层统一携带上下阈值，Vault 在当前价格不严格处于带内时 skip。`test/PiggyVault.t.sol:493`、`:575` 与 `test/PiggyGuardCallback.t.sol:53` 覆盖延迟买入、边界及转发，资金和 id 均不消耗；对应三份合约 diff。 |

### Medium

| 编号、位置 | 问题与触发场景 | 影响 | 处置、回归及依据 |
|---|---|---|---|
| **M-01** `src/PiggyVault.sol:288`、`:348`、`:358`、`:419`、`:483`；`src/math/FullMath.sol:9` | 旧实现直接乘后除、计算 50% 时先乘 5000、偏差比较先乘 10000；中间值可溢出而最终结果可表示。最终余额也可能溢出。 | 合法大数成交被算术 panic 阻断，callback 失败；异常输入缺少可观察的 skip。 | **已修，保留。** 512 位乘除保留向下取整，无法表示的结果或目标余额加法溢出则先 skip；50% 用除 2；20% 比较改为 `diff > reference/5`。`test/PiggyVault.t.sol:532` 至相关大数回归、`:593`、`:610`、`:632` 验证余额/id 不损失且可提款或重试；`test/FullMath.t.sol` 有独立算术恒等式 fuzz 和除零/商溢出用例。源码及 diff 支持结论。 |
| **M-02** `src/PiggyVault.sol:105`、`:419`、`:439`、`:471` | skipped DCA id 未成交可重放，旧实现把同一 tick 的重复投递累计成多次新观察；被 pause、带外或不可买价格打断的确认序列也可能保留，甚至在不能成交时改 reference。 | “三个连续 tick”熔断保护可被一次观察或中断序列绕过。 | **已修，保留。** 成交水位与观察水位分离；只累计更新的 distinct id，更新的阻断 tick 清候选并推进观察水位；旧 id 不补确认，旧的阻断投递不清掉更新确认进度；可买性检查前置，reference 只随成交更新。`test/PiggyVault.t.sol:507`、`:520`、`:659`、`:757`、`:800` 覆盖重放、中断、乱序和恢复。相关 patch 与定向实跑见 `audit-run8.log` 后半段及末尾。 |
| **M-03** `src/PiggyGuardReactive.sol:190`、`:363`、`:390` | 原处理未对价格顺序及重复 Cron 去重；过时带内价格可误重开 crossing，重复 tick 可再分配 DCA id。 | 多余成交请求、费用消耗及 crossing 状态倒退。 | **已修，保留本地规则。** 价格按来源 `(blockNumber, logIndex)` 严格递增；Cron 按来源 blockNumber 严格递增，旧 tick 不补买，不依赖未定的 data 布局。`test/PiggyGuardReactive.t.sol:1343`、`:1371` 验证同块排序、跨块 index 归零、重复及乱序。`audit-run8.log:8444`、末尾四个定向测试为证据。跨重组、真实 `logIndex` 语义仍受第 8 节限制。 |
| **M-04** `src/PiggyVault.sol:106`、`:181` `setExecutor` | 旧逻辑换 executor 时直接清全部水位；A→B→A 后，A 已成交 id 再次可用。 | 恢复原 callback 后可重放原 take-profit 等动作。 | **已修，保留。** 保存并恢复每个 executor 的三类成交水位及 DCA 观察水位；新地址仍可从 id=1 开始，切换时重置 breaker。`test/PiggyVault.t.sol:250`、`:272`、`:782`；问题及修复意图见 `audit-run8.log:582`。不延伸到新 callback 的迁移幂等性。 |
| **M-05** `src/PiggyGuardReactive.sol:115`、`:256`、`:421`；`script/Deploy.s.sol:195` | 七条订阅中原来缺 replay receipt；原交易成交、成功事件未确认后，重试只发 `ActionIgnored`，guard 无法获知已结算。接线步骤还必须实际配置 vault。 | 无谓超时重试和费用消耗；结果确认层缺失。交接测试因此实际为 6 条而非 7 条。 | **已修，保留。** 价格+Cron+四类 sale 结果+`ActionIgnored` 共七条；replay 两字段必须精确相等并等于 pending id；脚本配置 vault，再配置 callback。`test/DeployScripts.t.sol:40` 逐一断言五个结果 topic，重跑仍为七条；`test/PiggyGuardReactive.t.sol:1419` 和红队集成覆盖 exact replay。证据 `audit-run7.log:4077`、`audit-run7c.log:257`、`:828`。未将断言放宽到 6。 |
| **M-06** `script/Deploy.s.sol:141` 至 `WireUpBase` 末尾 | 旧重跑总是新建 callback、更换 executor 并再次预付费；旧 callback 的 proxy credit 留在原地址。 | 原生测试币预付费与实际接收者分离，并可重置动作身份。 | **已修，保留。** 重用完整匹配的既有 callback，布线不符则拒绝；预付额作为目标，只补差额，0 不提款、不重复存款；非零目标先拒绝未清 debt，并检查 credit。`test/DeployScripts.t.sol:98`、`:132` 覆盖 0.05→重跑→0.06→0、身份不符、欠费及未记账。`audit-run7c.log:2846`、`:6298` 记录原因。真实 proxy 的退款能力不在本仓库内。 |
| **M-07** `src/PiggyGuardReactive.sol:256` `setVault` | 仅过滤旧 vault 日志不删除旧订阅，订阅仍可计费；替换后旧 pending / latch 也不应沿用。 | 无效反应消耗 reserve，或新 vault 被旧状态压制。 | **已修，保留。** 对五类旧结果退订并订阅新 vault；任一步失败回滚本次链上配置，不吞失败；替换旧 vault 后清两侧 crossing，原地址重复配置为 no-op。`test/PiggyGuardReactive.t.sol:1286`、`:1299` 断言退订数量、状态及失败原子性；当前 diff 和 `audit-run8.log` 的 replacement patch 为证据。订阅原子性不等于在途 callback 可撤销。 |
| **M-08** `src/PiggyVault.sol:181`、`src/PiggyGuardReactive.sol:244`、`:416`，结果事件声明 | 重放域按 executor、计数域按 guard，结果事件无身份/epoch；在线更换身份不能自动继承动作结算事实。 | 可重复执行原逻辑动作，或把旧 guard 结果误认作新动作成功，影响成交及恢复。 | **保留现状并接受固定布线演示的限制；迁移安全性未决。** 第 2 节给出代码反例、身份关系和缺失证据。此次只完成前任 `audit-run8.log:9390` 后的分析，不更改协议，也不声称已有跨身份回归。 |

### Low

| 编号、位置 | 问题与触发场景 | 影响 | 处置、回归及依据 |
|---|---|---|---|
| **L-01** `src/PiggyGuardReactive.sol:160`、`:320` `setDcaEnabled` | 退订失败被捕获后，DCA flag 已为 false；旧实现相同 flag 直接返回，无法重试退订；重新启用又可能重复 subscribe。 | 已关闭策略仍持续被 Cron 计费，恢复行为不清楚。 | **已修，保留。** 独立记录订阅状态，失败保留并发 `DcaUnsubscribeFailed`，再次 false 可重试；重新启用仅在确实未订阅时订阅。`test/PiggyGuardReactive.t.sol:629`、`:641`；`audit-run8.log:582`。 |
| **L-02** `script/Deploy.s.sol:52`、`:85`、`:122`、`:183`；`script/Demo.s.sol:25`、`:49` | 缺少明确链检查，demo 也可能对同 owner 但不同 execution feed、错误 callback→vault、零种子或 paused vault 操作。 | 误部署、演示预先看似成功而后链路失败；多笔脚本交易留下部分状态。 | **已修，保留。** 四个部署/接线入口及 demo 限定链，增加非零 DCA 和 demo 资金、真实 feed / callback 关系及 pause 前置检查。`test/DeployScripts.t.sol` 和抽象 `test/DemoScript.t.sol:14` 覆盖连接后的种子以及关键拒绝路径。当前 script diff 为依据；跨链地址正确性仍需运营核验。 |
| **L-03** `test/PiggyVault.t.sol:5`；`test/DeployScripts.t.sol:132`、`:155`；`test/DemoScript.t.sol:11` | 前任测试曾漏 `stdError` import；payable 调用用 `vm.mockCall` 截断，实际在预期 proxy 分支之前失败；多个 script 用例的进程级 env 还会相互污染。 | 编译失败或测试验证了错误的拒绝原因，降低回归可信度。 | **已修，保留。** 明确导入 `StdError.sol`，使用能接收 value 但不记 credit 的实体 proxy mock，保留精确 revert 和余额断言；环境相关步骤合到一个顺序集成用例。日志 `audit-run8.log:326` 解释 mock 问题。当前全量 142/142 包含该拒绝分支，未删除测试、放宽断言或 skip。 |
| **L-04** `README.md:48`、`:67`、`:76`、`:176` | README 仍把每次 callback 的 id 说成递增、把成功结果说成释放 latch，列旧的 78 tests，并用简单 gas×gasPrice 估算称作费用上限。 | 操作者可能把 retry 当新动作、误判结算/恢复，或高估 reserve 可覆盖次数。 | **接受文档残差，保留现有 README 两处接线修正。** 正确行为及 142 个测试、费用边界以本报告为准；README 没被替换成审计报告。当前收尾任务仅写报告，未再编辑产品文档。此项由当前 README 与合约对照即可定位。 |

### Info

| 编号、位置 | 事实、影响及处置 |
|---|---|
| **I-01** `src/PiggyVault.sol:12`、`:150`、`:166`；`src/MockPriceFeed.sol:25`、`:38` | **接受设计边界。** owner 可凭空增减 mock 账本并控制价格，未校验价格时效；无真实 token 抵押/兑换/转账，也无公开存款用户。所有“可取回”账本结论仅指 owner 可调 withdraw。该事实与 `README.md:63` 一致，不能据此宣传托管、DEX、去信任预言机或生产资产安全。 |
| **I-02** `lib/reactive-lib-omni-src/base/AbstractPayer.sol:34`、`:51`、`:64`；`src/PiggyGuardReactive.sol:604`；`script/Deploy.s.sol:158` | **接受服务方信任与原生费资金边界，真实计费细节未决。** 原生币可经继承 receive 留在 guard/callback，只有指定服务方能 `pay` 取费；仓库没有 owner 提走这些余额或 proxy credit 的接口。debt 读失败时 DCA 按无 debt 尝试请求，是已有设计；反应本身即使不买也可能计费。测试 mock 不模拟真实扣费、债务优先抵扣、节流、premium 或退款。具体资金流与不足额数字见第 4 节；不能把模拟 proxy 的行为当真实 proxy 的证明。 |
| **I-03** `foundry.toml:5`、`remappings.txt:1`；`lib/forge-std/package.json:3`；vendored Omni 目录 | **版本和使用配置已核对；依赖来源/已知漏洞清白证明、目标链兼容性未决。** solc 固定 0.8.29、optimizer=200、viaIR=false，forge-std 声明 1.7.6；Omni 目录无可用版本说明，其 README 为 0 字节，仓库无 `.gitmodules`。前任有查官方资料的搜索轨迹，没有可归档的完整漏洞清单/来源 commit 结论，不能补写“无已知漏洞”。当前默认 EVM/产物为 Osaka，而配置未显式固定；这不是两条目标链都支持该字节码的验证。第 8 节列出所缺证据；本次不改编译器或依赖。 |

## 4. 逐条资金与仓位路径

账本量用 8 位小数；原生币余额、proxy credit 和 Vault 的 risk/safe 三者必须分开。下表对账谁触发、从哪到哪、失败留在哪，以及恢复方式。

| 路径 | 发起者与入口、资金/仓位去向 | 失败、余额与可恢复性 |
|---|---|---|
| risk 入账 | owner → `PiggyVault.fundRisk`（`:150`），只加 `riskBalance`，不收 ERC20 或 ETH。 | 零额拒绝；加法溢出整笔回滚，既有账本不变。没有已支付 token 卡住。owner 可 `withdrawRisk`。 |
| safe 入账 | owner → `fundSafe`（`:158`），只加 `safeBalance`。 | 同上；与 risk 账本独立。`testRejectedLedgerEntriesLeaveBothBalancesWithdrawable` 验证拒绝后两边均能取出。 |
| risk/safe 出账 | owner → `withdrawRisk`（`:166`）/ `withdrawSafe`（`:173`），扣对应账本。pause 不阻止出账。 | 零额、超额拒绝且不扣账；不调用外部收款人。是记账移除，不是赎回真实代币。paused 账本往返有 fuzz 覆盖。 |
| 止损出售 | SYSTEM 通知 G → G 请求 proxy → 合法 proxy＋G 身份的 C → 当前 executor C 调 `executeStopLoss`（`:241`）。将全部 risk 按当前 feed 价折算进 safe。 | 重放忽略；pause、无仓位、零阈值/零价、价格已恢复、零收入或无法表示输出均不扣仓位、不推进成交水位。C/V 内若真 revert，单笔 callback 的事件及状态一起回滚；网络已经产生的反应/投递费用不保证退还。pending 可按原 id 重试，owner 也可提走账本。 |
| 止盈出售 | 相同认证链 → `executeTakeProfit`（`:314`）；卖 `floor(risk/2)`，仅剩 1 个原始单位时卖该余数；当前价收入加 safe。 | 与止损相同的拒绝/回滚边界。正常成交更新本类型水位；同一固定布线下重试不能第二次减半。原始单位出售收入若取整为 0 则 skip，不烧掉余数。 |
| DCA 买入 | 新的 Cron → G，未在退出/欠费状态时请求 → C → `executeDCA`（`:387`）；safe 扣完整固定切片，risk 加 `floor(slice*1e8/currentPrice)`。 | safe 不够、pause、带外、坏 band、零价、买入为 0、输出溢出均不扣 safe、不推进成交水位；需三次确认的异常位移先不买。跳过的较新 tick 可更新观察水位/清候选，不能误称“所有状态都不变”。成交前数学检查不产生外部转账，owner 可提现或清除阻断后重新送同 id。 |
| Lasna 原生费 | `DeployReactive`（`script/Deploy.s.sol:105`）把默认 0.1 native 作为构造 value 留在 G；继承 `receive` 可补 G，服务方 SYSTEM 经 `pay` 请求支出；外部 `depositTo` 为服务侧信用路径。 | 构造 value **不是已调用 SYSTEM.depositTo**，`test/DeployScripts.t.sol:94`、`:95` 明确断言。`pay` 不足额或服务方收款失败会回滚原生转账；本仓库没有 owner sweep。react 被拒/被节流、reserve 实际扣款和第三方 credit 的恢复规则不能由 MockSystem 证明。 |
| Base callback 预付费 | `WireUpBase` → proxy 的 `depositTo(callback)`（`script/Deploy.s.sol:164`），credit 属于 callback 地址，不属于 V；默认目标 0.05 ETH。C 本身也继承 receive/pay 可供服务方取费。 | 已有 credit 只补差额；欠费先拒绝；proxy 的 deposit 调用 revert 则该转账回滚。模拟中的未记账被 require 检出；真实已成功上链的独立 deposit 交易不能被之后的脚本检查跨交易撤回。仓库无 proxy credit 取回接口，退款能力未决；故不应轻易换 callback 留下 credit。 |

### 4.1 价格、切片、取整与费用不足的数字推演

1. **当前价格而非触发价格。** risk=`2e8`、safe=`100e8`，触发价 85、送达时 feed 为 80，止损收入 `floor(2e8*80e8/1e8)=160e8`，最终 risk=0、safe=`260e8`。若送达时恢复到 100、请求阈值为 90，则 skip，risk=2、safe=100。依据 `PiggyVault.sol:262`、`:277`、`:288`；既有执行价测试保留。
2. **DCA 不足一片不部分买。** safe=5、固定 slice=10，`:403` 直接 skip，safe 仍是 5、risk 不变，id 不成交；余额恢复到至少 10 后才可能执行。不为凑足费用从另一侧账本扣款。
3. **固定切片向下取整。** slice=`10e8`、价格=`3e8`，每片买 `333333333` 原始 risk 单位；safe=20 连续两片后为 0，risk 增 `666666666`，第三片跳过。每次风险数量取整误差小于 1 个原始单位，即 `1e-8` risk；n 次累计误差小于 `n*1e-8` risk，没有向上取整超花。`test/PiggyVault.t.sol:690` 精确断言该数值。
4. **20% 边界。** reference=100 时 80/120 恰为 ±20%，偏差比较不触发熔断；若 reference=80，则 `63.99999999` 比下界 64 少一个原始单位，开始候选确认。数学关系为 `diff*5 > reference` 等价 `diff > floor(reference/5)`，不发生乘法溢出。独立的策略带检查仍优先：例如策略上沿 120，价格恰等 120 不能 DCA。
5. **一次止盈及慢投递。** risk=2、safe=100、价=130，第一次卖 1 后 risk=1、safe=230。原请求与超时重试同 id 时，只成交一次，最终仍是 1/230；只有恢复带内再新 crossing 才能变为 0.5/295。第 5 节给出集成红队证据。
6. **原生 `pay` 的余额不足。** 直接原生余额若为 0.001 ETH，指定服务方请求 `pay(0.002 ether)`，`AbstractPayer.sol:65` 抛 `InsufficientFunds`，仍留 0.001 ETH，不会扣 Vault 的 safe/risk，也不会凭此自动获得服务侧信用。余额 0.1 ETH 成功支付 0.003 ETH 后本合约剩 0.097 ETH；下一次要付 0.098 ETH 则回滚、仍剩 0.097 ETH。收款方拒收时 `_pay` 抛 `TransferFailed`，转账同样回滚。这是源码的数值推演，当前测试没有独立覆盖这些继承付款分支。
7. **接线目标 credit。** 已有 credit=0 时目标 0.05 存 0.05；原样重跑存 0；目标提高到 0.06 只存 0.01；目标变 0 后仍留 0.06。以上有 `test/DeployScripts.t.sol:98` 的余额断言。真实 proxy 如果先抵债，存入额不等于新增 credit；脚本因此对非零目标先拒绝 debt>0，而不是假设“存满目标就一定够”。

真实每次反应及 callback 的费用函数、premium、失败收费、停服/补缴恢复和退款均在外部服务中，仓库只有接口。README 用 `1,000,000 gas × 1 gwei = 0.001 ETH` 只能得到该假设下的计算值，不能得出一次 delivery 的实际总费用上限或一定可执行十次。本地 MockSystem 无计费扣款，无法给出真实 reserve 耗尽前的精确次数。

## 5. 两份审计简报逐项对账

### 5.1 文件与函数覆盖

以下是已完成审计的证据归档，不是再次启动审计。无问题的部分明确记录“已查、无发现”；超出本地证据的部分不标作已验证。

| 文件 / 函数组 | 审了什么 | 结论与证据 |
|---|---|---|
| `src/MockPriceFeed.sol`：constructor、`pushPrice`、price/timestamp getter 及事件 | 初始值、更新权限、零价、topic/data 布局、数值单位。 | **已查、无新的代码发现。** owner immutable、只允许 owner 推价，初始及更新均拒零，price 为 topic1。`test/MockPriceFeed.t.sol` 五个用例全过。单 owner / 无时效校验属于 I-01 的既定 mock 边界。 |
| `src/PiggyGuardCallback.sol`：constructor、三种 execute | 三地址非零、proxy＋注入 sender 双重认证、payload 和 Vault ABI、转发是否真正改变正确仓位。 | **已查。** 三个动作都具有两层认证，未发现陌生调用者可绕过；DCA 改动修 H-02，immutable 身份边界见 M-08。Callback 套件 12 个用例全过。 |
| 同上：`proxyReserves`、`proxyDebt`、继承 receive / pay | credit/debt 透传、付款权限、余额不足/收款失败、交易账本与费用是否混用。 | **已查。** 透传有测试，静态付款分支见第 4 节；未发现公开提取服务方原生费的入口。真实计费/退款及继承付款的测试缺口登记 I-02，未冒充全覆盖。 |
| `src/PiggyGuardReactive.sol`：constructor | 参数有效性、两条初始订阅、来源链、地址、topic wildcard、owner/SYSTEM 关系。 | **已查、无新的构造/认证发现。** 无效 band、零 feed/topic 拒绝；每条订阅元组有精确断言。Reactive 本链 SYSTEM 为 `0x8888…8888`，回调首参数预留 `address(0)`，均与 vendored Omni 接口一致。真实网络 emitter 部署证据未决。 |
| 同上：`setCallback`、`setVault` | 后填部署循环、幂等、五类结果订阅、旧订阅、替换失败和旧 pending。 | **已查并修 M-05/M-07。** 未授权及零地址拒绝；旧 vault 替换原子性、本地调用次数有测试。跨身份在线迁移为 M-08，不能把 subscribe 的本地成功当作跨链同步保证。 |
| 同上：`setThresholds`、`resetLatches`、`forceCheck`、`setDcaEnabled` | 参数/owner、相同配置、主动新 crossing 与重试的区别、退订失败恢复。 | **已查并修 H-01/L-01。** 相同 band 为 no-op，forceCheck 留原 pending id，reset 明确开新 crossing，启停状态与订阅状态分别跟踪。owner 配置权限未发现遗漏。 |
| 同上：`react` | onlySystem、三流筛选、价格与 Cron 排序、无关日志、零价、截断数据和来源。 | **已查并修 M-03。** 外部直接调用会拒绝；外链/错合约/错 topic 无动作；可信结果数据只读取必要字，短于必要字时不 revert。没有把解析必要字段说成完整 ABI 校验，也不把“catch 部分外部失败”说成所有情况永不 revert。 |
| 同上：`_isVaultResultTopic`、`_onVaultResult`、`_dataWord` | 四类 sale 结果、replay 两字段、精确 pending 匹配、延迟 success/skip 次序。 | **已查并修 H-01/M-05。** 保持成功 crossing，skip 允许同 id 重试，结果 handler 不发请求，malformed/truncated 必需字段无动作。真实来源身份仍依赖 SYSTEM，迁移事件缺少 epoch 见 M-08。 |
| 同上：`_clearStopLossLatch`、`_clearTakeProfitLatch`、`_onPrice`、`_rearmStaleLatches` | 两侧 crossing、严格带内恢复、反向 crossing、传输失败、超时边界和安静 feed。 | **已查并修 H-01。** SL 使用 `<=`，TP 使用 `>=`，band 禁止相等/反转；新反侧判断先清旧侧，不依赖新请求能否发送。超过 300 本链块才重试；确认成功后 pending=0，不能被超时再卖；skip 后即使 latch=false 仍可由 pending 驱动超时。相关同侧/反侧/静默 feed 测试均保留。 |
| 同上：`_lastPriceInBand`、`_requestDcaUnlessInDebt` | DCA 的价格/退出优先级和 debt gate、读失败处理、恢复通知。 | **已查、既有规则保留。** 已观察到带外价格时不请求 DCA，尚无观察时允许请求但由目的链当前价再检查；debt>0 时只跳过 DCA，不阻止退出请求；debt 清零后恢复。读失败的 fail-open 和停服恢复边界见 I-02。 |
| 同上：`_requestStopLoss`、`_requestTakeProfit`、`_requestDca`、`_sendCallback` | action id、callback 为零、selector/链/recipient/gas/首参数、try/catch、日志是否误报成功。 | **已查并修 H-01/H-02。** 无 callback 不分配有效投递；退出重试复用 id，DCA 新 tick 分配新 id，失败只发失败事件而不设成功 latch。envelope 精确断言包括 `gasLimit=1_000_000`；这是请求参数，不是实际费用保证。 |
| `src/PiggyVault.sol`：constructor、owner/executor modifiers | feed、DCA 非零，owner 与唯一 executor，陌生调用。 | **已查、无新的权限发现。** 非零参数及全部 owner 入口、三种 execute 的权限已有测试；owner 选择一个不正确 executor 的风险属于配置，不是外部可绕过。 |
| 同上：`fundRisk`、`fundSafe`、`withdrawRisk`、`withdrawSafe` | 入账、出账、零额/超额/加法溢出、pause 可取性与账本独立性。 | **已查、无新的账本发现。** 数字与失败回滚见第 4 节；两个账本无未经授权转出、原生费扣账或外部交易步骤。新增 reject/withdraw 及 paused round-trip fuzz 补覆盖。 |
| 同上：`setExecutor`、`setDcaAmount`、`pause`、`unpause` | 配置边界、同地址重复配置、A→B→A、breaker 状态归属、暂停恢复。 | **已查并修 M-04。** 新/旧 executor 的四水位规则及 breaker 重置有回归；非零 DCA、pause 不妨碍 owner withdraw。迁移 scope 只按第 2 节解释。 |
| 同上：`executeStopLoss`、`executeTakeProfit` | 当前价而非 trigger 价、执行条件、per-type replay、零收入、dust、完整仓位和半仓出售。 | **已查并修 M-01。** 之前正确的当前价校验、skip 不烧成交 id、按类型隔离继续保留；大数/输出溢出修复后不损失可取仓位。cross-type 乱序不互相吞动作；same-type 旧 id 则按水位主动忽略。 |
| 同上：`executeDCA`、`_skipDcaTick`、`_deviatesTooFar` | 固定切片、目的链 band、精度、极端价、三次连续 distinct 观察、更新/旧阻断、reference 提交。 | **已查并修 H-02/M-01/M-02。** 分开成交与观察进度，所有成交账本更新均在可买性检查后；数字边界及恢复均有回归。不存在把重复投递当三次新 tick 的修绿。 |
| `src/math/FullMath.sol`：`tryMulDiv` | 512 位乘积、零分母/商超界、余数借位、去 2 因子、模逆、floor 语义。 | **已查并保留 M-01 修复。** 独立恒等式 fuzz 及 Vault 大数场景通过；保留 Uniswap 算法来源说明。不将有限 fuzz 称为形式化证明或全输入穷举。 |
| `script/Deploy.s.sol`：`DeployBase.run`、`DeployReactive.run` | 两链分离、广播 owner、参数单位与部署 value。 | **已查并修 L-02。** 本地集成按四步输出接续，断言 owner、feed、amount、guard 直接余额及 SYSTEM 余额。构造注资与 proxy credit 的区别保留，未更动地址常量或 broadcast 历史。 |
| 同上：`WireUpBase.run`、`WireUpReactive.run`、`ICallbackProxy` | 本链 code 检查、跨链不误查 code、三方匹配、重跑与补费、五类结果接线。 | **已查并修 M-05/M-06。** 七条订阅与每个 topic 逐一校验，匹配布线重跑不新建 callback 或重复计费。接口仅表明调用形状，未验证真实 proxy 的完整资金实现。 |
| `script/Demo.s.sol`：`run` | executor、owner、feed、callback→vault、金额、pause、储备金 warning、三笔种子步骤。 | **已查并修 L-02。** 错线、零种子、暂停在资金操作前拒绝，正确路径入账 2/100 并推价 85。reserve 低或读取失败仍只是 warning；多笔广播不具备一个交易的原子性，演示种子重跑也会再次入账，属于脚本语义。 |
| `test/MockPriceFeed.t.sol`、`test/PiggyVault.t.sol`、`test/PiggyGuardCallback.t.sol` | 原有测试质量、ABI 适配、资金断言、认证与失败分支、新增边界。 | **已查。** 5/53/12 个测试分别全过；不是只数测试，还检查了精确余额、错误、id、候选和可提款性。Vault 既有 bounded TP fuzz 并非全范围验证，大数另由专项用例补充。 |
| `test/PiggyGuardReactive.t.sol` | 66 个测试、fixture 来源块/index、callback envelope、结果次序、Cron/价格重复与失序。 | **已查。** 更新的是具有真实新旧关系的日志 fixture 和正确的一次 crossing 断言；旧错误成功清 latch 的断言由保持 latch 代替，新增集成回归证明其必要性，未删测试掩盖重复成交。 |
| `test/AuditRegression.t.sol`、`test/FullMath.t.sol` | 原始 payload 组装/首参替换、真实 C→V 转发、结果日志回送、超时慢投递、数学 oracle。 | **已查。** 2 个集成及 3 个数学测试全过，红队具体步骤见下文。回调网络本身由 mock/prank 模拟，未宣称真实跨链集成。 |
| `test/DeployScripts.t.sol`、`test/DemoScript.t.sol` | 四步实际脚本入口串联、原生 value 去向、七条订阅、重跑/拒绝分支、demo。 | **已查并修 L-03。** 一个顺序集成测试全过；`DemoScriptAssertions` 是 abstract helper，由该用例调用，因此不是漏跑了一个独立 Demo suite。负面预付 mock 保留精确错误和余额检查。 |
| `test/mocks/MockSystem.sol`、`DeployScriptProxyMock` 及回归中的手动投递 helper | 测试替身是否能证明声称行为。 | **已查，覆盖边界明确。** MockSystem 记录调用、可模拟失败和 debt，但 unsubscribe 只计数、不维护真实订阅集合，request 不实际投递/计费；proxy mock 只模拟信用入账。不能据此证明真实网络订阅唯一性、收费、节流或撤销语义。 |
| `foundry.toml`、`remappings.txt`、`lib/` | solc、优化、fuzz、编译后端、路径和依赖版本、已知问题证据。 | **本地配置已查。** 实际配置/产物见第 7 节；无已证实适用于本仓库的具体依赖漏洞，但也无足够证据签发“无已知漏洞”结论，I-03 保持未决。 |
| `README.md`、`.env.example` | 是否被写成审计文档、接线命令是否匹配最终 API、费用/限制说明。 | **已查。** README 仍为产品/构建部署说明，仅两处接线变更；保留 VAULT 及五订阅修正；新增 CALLBACK_RESERVE 与脚本目标一致。旧语句的残差登记 L-04。 |

### 5.2 原简报六类重点及续跑要求

| 简报要求 | 对账结论 |
|---|---|
| 1. 资金路径：存入、花出、退出、赎回、储备金 | 第 4 节逐条列明主体、起终点、失败与可恢复性；账本没有真实 ERC20 赎回。M-06 处理实际原生预付费被遗留的问题；外部服务退款未决。 |
| 2. 失败路径：半途失败、零/异常价、费用不足、反复穿线 | 已查。目的链交易内部 revert 原子回滚；可预见阻断用 skip；零价不成交，极端价/溢出无扣账；断线/慢投递在固定布线内同 id 恢复；储备金耗尽行为限 I-02；反复同侧价不重复已成交 crossing。 |
| 3. 权限：proxy＋sender、owner、价格权限、部署接线 | 已查，未发现外部绕过双重 guard 或 owner-only 的路径。部署 owner 保留是设计要求，未遗留新的第三方管理员。脚本接线修复和跨链确认边界分别见 M-05/L-02/M-08。 |
| 4. 策略：SL > TP > DCA、latch、等号、Cron 与退出竞合 | 已查。band 要求 `0 < SL < TP`，因此合法状态下两种退出条件不可能同时为真；等号属于退出而不属于 DCA。同一个来源块的价格按 index 排序，Cron 和跨链投递不保证全局顺序；目的链重查当前价阻止带外迟到 DCA。价格回带内后的 DCA 属于允许恢复，不是永久禁止买入。 |
| 5. 算术：精度、溢出、固定切片和费用不足数字 | 已查并修 M-01/M-02，第 4.1 节给出可复核数字和 floor 误差界。未把未知外部收费写成固定费率。 |
| 6. 费用与余额：Reactive 及 Vault 一致性 | 已查。native 费不与 risk/safe 混用；constructor balance 不等于服务信用；DCA debt gate 与不可退费边界披露。完整网络耗尽/补费恢复未决。 |
| `AUDIT-BRIEF-2` 1：复核第一轮全部改动及 README | 已完成当前最终 diff 的逐项保留/回退裁定，见第 6 节；不按日志中间补丁覆盖当前真值。 |
| 同简报 2：修好 `6 != 7` | 已补真实缺失的 replay result 订阅，保留 7 及 topic 明细断言，最终集成通过；没有把期望降为 6。 |
| 同简报 3：排序一带补齐，没把握不假报 | 价格同块/跨块、重复/乱序 Cron、结果先后、旧/新 DCA 观察均有回归；真实排序/重组、迁移和依赖证据单列未决。 |
| 同简报 4：资金改动均有对应回归 | 入/出账 reject 和 paused round-trip、SL/TP 数学/可取回、DCA band/观察/溢出、部署原生 value/credit 都有测试或明确标注静态推演。新增 FullMath 有独立 oracle。真实网络收费没有伪称已有测试。 |
| 修复纪律：最严重资金发现红队复演 | H-01 已由真实 payload 集成回归复演，见下文；本次全量实跑包含该用例。 |
| 收尾标准：全量全绿且报告、完成标记 | 第 7 节记录 142/142；报告完成后在根目录触碰 `DONE`。本次没有阻止报告完成的硬阻塞，未决的外部验证不冒称已完成。 |

### 5.3 H-01 红队复演与可取回证明

`test/AuditRegression.t.sol:104` 的 `testAudit_RedTeamDelayedTakeProfitRetryCannotSellTwiceAndFundsWithdraw` 使用真实 Reactive 编出的 calldata，模拟可信 proxy 只替换首地址后，调用真实 callback 和 Vault；回执也从真实 Vault 日志取出交给 guard，不是只对孤立变量断言。

初始 risk=2、safe=100，feed 推 130，先保留原 TP payload；本链前进到超时后送 Cron，产生重试 payload。随后先投递原请求但故意不回送成功日志，再投递重试并回送结果。修复后两份 payload 对应同一动作，Vault 只卖一次，余额为 risk=1、safe=230；`ActionIgnored(1,1)` 关闭未确认 pending，但 crossing 保持 latch。再超时不新增请求；owner 将 risk=1、safe=230 都 withdraw，两个账本最终归零。所有这些断言都在本次 142/142 中执行通过。

另一个集成用例 `testAudit_ExecutedTakeProfitCannotSellAgainWithoutNewCrossing` 覆盖“已经收到成功结果，持续同价仍不能第二次出售”，并验证回到 100 再穿 130 后可以合法再卖一次。两个用例共同防止以修复重试为名改变策略 crossing 语义。这里的“取回”仍遵守 I-01：是 mock 账本可出账，没有宣称赎回了真实 token。

## 6. 前任改动逐项裁定

裁定对象是本次 `git diff` 的全部实质改动及新增源码/测试，不以纯注释或排版变化拆成虚假发现。本次对所有最终改动的裁定为**保留**，**没有执行回退**。表中的历史回退只解释为何日志里曾出现而当前 diff 不再包含某项，不能记成本次操作。

### 6.1 三个合约与数学库

| 位置 / 原样 → 最终改动 | 裁定 | 理由 |
|---|---|---|
| Callback 文档“自身不持资金” → 明确无交易仓位，但可有原生 fee balance / pay | 保留 | 与继承 `AbstractPayer` 一致，消除资金位置误导，I-02。 |
| Callback `executeDCA(sender,id)` → `(sender,SL,TP,id)` 并转发 band | 保留 | 必须与 guard 编码、Vault 接口一起修 H-02；原双重认证完整保留。 |
| Reactive 新增 `ACTION_IGNORED_TOPIC`，结果 topic 识别扩展五类 | 保留 | 修 M-05；Vault 的精确 replay 可以结束缺失成功日志后的重试。 |
| Reactive `setVault` 仅添加四条订阅 → 五条 topic 统一循环及对应旧订阅退订 | 保留 | 同时修 M-05/M-07，确保旧来源不再仅被静默忽略而继续付费。 |
| Reactive 替换非零旧 vault 后清两侧 latch / pending | 保留 | 旧 vault 的结算状态不能控制新 vault；不扩大解释成跨链撤销。 |
| Reactive 新增 `cronSubscribed`，同 flag 早退条件和 subscribe/unsubscribe 成功状态更新 | 保留 | 修 L-01；失败后可 retry false，重新 enable 不重复订阅。 |
| Reactive 新增价格 block/index 与 Cron block 游标，并在 react 内先筛重复/过时 | 保留 | 修 M-03，采用当前最终版本的来源 block 去重，不保留中间 data 解析假设。 |
| Reactive 原样 `setThresholds` 也清 latch → 同 band 为 no-op | 保留 | H-01；无配置变化不应开新 crossing，真正变更 band 和显式 reset 的功能仍在。 |
| Reactive `forceCheck` 仅判断价 → 对未结算同侧 pending 先释放布尔 latch 再判断 | 保留 | H-01；Cron 关闭或 feed 安静时可同 id 恢复，不能让已确认动作再卖。 |
| Reactive `_onVaultResult` 的 `id >= pending` / 结果清 latch → 精确 id、成功保留 latch、skip 保留 pending | 保留 | H-01；防止未来/旧结果误确认、成功后继续卖、晚到 skip 撤销成功。 |
| Reactive replay 回执额外验证第二字段等于第一字段 | 保留 | M-05；`ActionIgnored(oldId,newerWatermark)` 不代表 oldId 曾成交，不能用来误关请求。 |
| Reactive 超时以 latch 判定并清 pending → 以 pending 判定，仅解 latch，保留同 id | 保留 | H-01；未知投递结果必须幂等，skip 已放开的布尔 latch 也不能使恢复永远停住。 |
| Reactive 价格反侧分支的清 latch 从“请求成功后”移到“判断反侧时” | 保留 | 确实经历反侧 crossing 后，即使网络暂不能接收该反侧请求，也应清除原侧 crossing；有 `testOppositeCrossingRearmsEvenWhenTransportIsUnavailable`。 |
| Reactive SL/TP 请求每次 `++actionCounter` → 首次才分配 pending，重试复用并记录本次尝试块 | 保留 | H-01；数学动作身份不因运输重试改变，同时限速超时尝试。 |
| Reactive DCA payload 扩展 SL/TP、相关 NatSpec 和 actionCounter 定义更新 | 保留 | H-02，澄清计数的是逻辑动作而非每个网络请求，修正“慢投递不会超时”的不可靠注释。 |
| Vault 新增 FullMath import 与 `src/math/FullMath.sol` | 保留 | M-01；非 revert 的满精度 floor 乘除由调用者决定 skip，独立 fuzz 支持而非只镜像实现。 |
| Vault 新增 `lastDcaObservationId` | 保留 | M-02；不将“跳过可重试”误用为“同一 tick 可反复确认”。 |
| Vault 新增 `savedWatermarks`，setExecutor 保存/恢复三成交＋一观察水位 | 保留 | M-04；同一 executor 的历史不因暂时更换而失效，新身份仍从零开始。breaker 重置保留，迁移局限单列 M-08。 |
| Vault SL/TP 直接乘除 → FullMath，另检查目标 safe 加法超界 | 保留 | M-01；中间溢出不阻止可表示结果，真正超界先 skip，不扣仓位、不烧 id。 |
| Vault TP `risk*5000/10000` → `risk/2` | 保留 | 5000/10000 是固定 50%，向下取整和 dust 补卖语义不变，去除无必要的乘法溢出。 |
| Vault 零 take-profit threshold 注释纠正 | 保留 | 零阈值会让任意正价满足 `>=`，并非“永远不触发”；实际拒零逻辑未被放宽。 |
| Vault DCA 函数签名扩展，新增 invalid band 及当前价严格带内检查 | 保留 | H-02；迟到买入不能在当前退出区间重开仓位。 |
| Vault DCA 买入数量、输出表示范围及 bought=0 检查移到 breaker 前 | 保留 | M-01/M-02；无法买入的观察不应先确认或重设 reference，也不应扣 safe。 |
| Vault 候选计数仅在 `actionId > lastDcaObservationId` 时更新 | 保留 | M-02；保留成功水位以外的观察进度，三个确认来自 distinct 新观察。 |
| Vault 去掉候选确认分支中的提前 `dcaReferencePrice = dcaCandidatePrice`，只在实际成交点设置当前价 | 保留 | M-02；reference 描述上一次实际成交，不是还未保证可成交的候选。 |
| Vault 新 `_skipDcaTick` 替换 pause / 不足 / 零价等 DCA skip；有 reference 的较新阻断推进观察水位并清候选 | 保留 | M-02；打断后必须重新凑连续观察，旧投递既不能补确认也不能抹掉新进度。 |
| Vault `_deviatesTooFar` 交叉乘法 → `diff > reference/5` | 保留 | M-01；常量恰为 20%，整数不等式严格等价，无阈值放宽。 |

### 6.2 脚本、说明与配置

| 位置 / 原样 → 最终改动 | 裁定 | 理由 |
|---|---|---|
| 四个 Deploy 入口及 Demo 新增 `block.chainid` 限制 | 保留 | L-02；两链脚本不误跑，沿用既定 Base Sepolia/Lasna 常量，未改部署地址。 |
| DeployBase 新增 `DCA_AMOUNT != 0`，关于裸整数价格的注释纠正 | 保留 | L-02；在首笔部署前拒绝后续必失败参数；低小数价会误定价，不应误说它必然禁用触发。 |
| WireUpBase 新增 vault.owner 检查，既有 executor 三方匹配并复用，代替每次新建 | 保留 | M-06；避免重跑抛弃原 callback 的预付费和身份。 |
| WireUpBase 从整段 `startBroadcast` 改为三类写操作各自 `vm.broadcast` | 保留 | 将读/校验留在写交易外，预检失败不遗留 Foundry broadcast 模式；不改变正常链上调用身份。日志中存在具体测试原因。 |
| WireUpBase 固定存整额 → 拒绝未清 debt、读取已有 credit、只补目标差额、检查 credit | 保留 | M-06；防重复付费和未记账假成功；credit 和 cash 不是同一余额。0 目标保留“不主动预付”的既有选项。 |
| WireUpBase 日志记录实际 deposited；注释明确目标及 debt 需另结 | 保留 | 防日志把目标值误报成此次花费；与 0/差额语义一致。 |
| WireUpReactive 新读 VAULT、非零检查、先 setVault 再按需 setCallback | 保留 | M-05；四步脚本实际包含结果层，原样重跑不增加订阅；没有跨链调用 Base 合约。 |
| Demo 增加 vault.priceFeed == PRICE_FEED、callback.vault == VAULT、非零种子、未 pause | 保留 | L-02；在任何种子写入前检测同 owner 错线和不可运行状态。 |
| Demo 注释删除裸 `85` “永不穿线”的错误解释 | 保留 | 裸 `85` 实为极低正价，仍可穿止损线，修正解释而非改变策略。 |
| `.env.example:19` 新增 CALLBACK_RESERVE=0.05 ether 的 wei 数值 | 保留 | 补齐已有脚本输入，无密钥、无实际资金操作，语义以最终“目标 credit”定义为准。 |
| README Step 4 命令新增 VAULT | 保留 | 新 WireUpReactive 的必需环境变量。 |
| README Step 4 说明补 setVault 与五类结果订阅 | 保留 | 修复接线说明；README 当前是产品文档，未被审计正文覆盖。其余过时语句另登记 L-04，不误称已修完。 |
| foundry.toml / remappings / vendored lib 无最终 diff | 保留当前状态 | 日志曾尝试 `evm_version="paris"`，后已不在最终文件（`audit-run8.log:8891` 后的 patch 轨迹）。这属于前任中间尝试的撤除，不是本次回退；本次不以未经验证的 target 变更替代 I-03 的兼容性证据。 |

### 6.3 既有测试改动及新增文件

| 位置 / 实质改动 | 裁定 | 理由 |
|---|---|---|
| `test/PiggyGuardCallback.t.sol`：所有 DCA 调用适配新 ABI | 保留 | 与 H-02 的接口一致，原成功/错误 sender 的资金与错误断言不降级。 |
| 同上：新增全部动作的非 proxy 拒绝和带外 DCA 转发拒绝 | 保留 | 分别证明两个信任要素不能只靠其中一个，以及目的链 band 防线真实生效。 |
| `test/PiggyGuardReactive.t.sol`：fixture 增加递增 price index / Cron 来源块，补 Cron data / opCode 与 envelope 的 band 解码 | 保留 | 为 M-03 提供不同事件的真实顺序；验证新增 band 参数；opCode 的 fixture 不能冒充处理函数对其做了校验。 |
| 同上：订阅数 6→7，并验证真实 price/Cron signature 和第五 replay topic | 保留 | 原缺陷是少一条必要订阅，测试应坚持正确完整接线；没有把 7 改回 6 修绿。 |
| 同上：成功后 latch=false 改为 true；skip/timeout retry 的新 id 改为原 id；删去要求 skip 清 pending/时间戳的旧断言，替为保留原 pending 的检查 | 保留 | 旧断言与一次 crossing / 慢投递幂等要求冲突。新的 request 次数、精确 id、latch 及 end-to-end 余额断言共同证明修复，不是放宽安全属性。 |
| 同上：成功回执相关用例重命名、在需要新 tick 的恢复步骤构造新的 cronLog | 保留 | 名称与最终语义一致；新旧事件显式区分，原来的同 log 重投递现在应被去重。保留独立 duplicate 用例，不把重复事件伪装成新事件。 |
| 同上：新增 exact-id、晚到 skip、静默 feed、旧 vault 替换/失败、陌生 owner、foreign Cron、同块价格排序、重复 Cron、反侧传输失败、manual recovery、exact replay 及退订重试用例 | 保留 | 逐一覆盖 H-01、M-03/M-05/M-07、L-01 和权限边界，断言具体状态/数量，不仅要求“不 revert”。 |
| `test/PiggyVault.t.sol:5` 的 `stdError` 显式 import | 保留 | L-03；确切修复编译错误，算术错误断言完整保留。 |
| 同上：既有 DCA 数学/熔断测试适配 `(1,max,id)` 等显式宽 band | 保留 | 这些旧单元测试隔离数学/熔断，不代表产品请求可省略 band；真实策略带由新专项和集成用例测试，生产 guard 始终传实际 SL/TP。没有删除原余额断言。 |
| 同上：新增迟到 DCA、重放 tick、不可买价不改 reference、三种大数乘除、输出及目标余额溢出、零 feed、band 边界、±20% 和固定切片 | 保留 | H-02/M-01/M-02 的资金及精度回归，明确断言不会扣账/烧成交 id，并可恢复。 |
| 同上：新增所有 owner 入口拒绝陌生人、DCA/TP executor 拒绝、候选中断/乱序、恢复旧 executor | 保留 | 证明权限和 M-02/M-04 状态修复，包含较新的阻断先到、较旧观察后到的次序。 |
| 同上：新增 paused 账本往返 fuzz、拒绝入出账仍可提款、零 sale limit / 零收入保仓 | 保留 | 覆盖资金创建/移除失败及 dust 可取性；没有将失败断言改成忽略错误。 |
| 新 `test/AuditRegression.t.sol` | 保留 | 两个真实 payload/转发/回执集成测试验证 H-01 和提款，覆盖原孤立单元测试证明不了的组合行为。 |
| 新 `test/FullMath.t.sol` | 保留 | 两个 256 轮恒等式 fuzz 使用独立 oracle，另覆盖商溢出和零分母，不只是把实现复制进测试。 |
| 新 `test/DeployScripts.t.sol` | 保留 | 一个串行用例按实际部署输出测试四步脚本及原生费位置，避免共享 env 竞态；坚持七条订阅和每条 topic；重跑/差额/0/错线/debt/未记账分支均保留。 |
| 新 `test/DemoScript.t.sol` 抽象 helper | 保留 | Demo 的负面及成功断言由上述串行用例实际调用，既覆盖错线又不引入额外 env 并发。 |
| 新脚本测试中的实体 `DeployScriptProxyMock` 替换 payable `vm.mockCall` 方案 | 保留 | L-03；实际接收 value 再故意不记账，才能到达目标 require。保留精确 revert 以及原 proxy 余额不变断言；不把本地整体回滚说成真实多笔广播的退款能力。 |

## 7. 本次最终测试结果

执行命令为 `/home/hatch/.foundry/bin/forge test`，没有 match 过滤、skip 或容错参数，退出码 **0**。结果记录时间为 2026-12-03 15:06 UTC（23:06 CST）。该次输出为 `No files changed, compilation skipped`，使用当前匹配配置的缓存产物；当前产物 metadata 的编译器为 `0.8.29+commit.ab55807c`、`evmVersion="osaka"`。没有把一次使用缓存的运行写成全量强制重编译。

本地工具是 Forge 1.9.0（commit `6056c5845d34205a83cf7108042adb137325c9df`）。`forge config --json` 核实 solc=0.8.29、optimizer=true、optimizer_runs=200、via_ir=false、fuzz.runs=256，默认 evm_version=osaka；`foundry.toml` 没有固定 EVM target。

下列为此次 stdout 中各套件及最终汇总原文，保留实际耗时：

```text
Ran 5 tests for test/MockPriceFeed.t.sol:MockPriceFeedTest
Suite result: ok. 5 passed; 0 failed; 0 skipped; finished in 20.24ms (11.09ms CPU time)

Ran 2 tests for test/AuditRegression.t.sol:AuditRegressionTest
Suite result: ok. 2 passed; 0 failed; 0 skipped; finished in 32.61ms (22.26ms CPU time)

Ran 12 tests for test/PiggyGuardCallback.t.sol:PiggyGuardCallbackTest
Suite result: ok. 12 passed; 0 failed; 0 skipped; finished in 10.38ms (9.85ms CPU time)

Ran 1 test for test/DeployScripts.t.sol:DeployScriptsTest
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 43.36ms (41.49ms CPU time)

Ran 3 tests for test/FullMath.t.sol:FullMathTest
Suite result: ok. 3 passed; 0 failed; 0 skipped; finished in 95.99ms (69.37ms CPU time)

Ran 53 tests for test/PiggyVault.t.sol:PiggyVaultTest
Suite result: ok. 53 passed; 0 failed; 0 skipped; finished in 190.59ms (334.63ms CPU time)

Ran 66 tests for test/PiggyGuardReactive.t.sol:PiggyGuardReactiveTest
Suite result: ok. 66 passed; 0 failed; 0 skipped; finished in 220.72ms (157.97ms CPU time)

Ran 7 test suites in 228.95ms (613.89ms CPU time): 142 tests passed, 0 failed, 0 skipped (142 total tests)
```

四个 fuzz 用例本次各执行 256 轮，均通过；142 是测试函数总数，不是 fuzz 输入数。`DemoScriptAssertions` 为 abstract helper，不另计一个套件。

修复前后的口径：`AUDIT-BRIEF-2.md` 给出且 `audit-run7.log` 复现的交接基线为 130 个测试、129 通过、1 失败（七订阅接线）；中间日志有 139、141 通过记录，不冒充本次亲跑；本次最终 142/142 与收尾简报的主席亲跑一致。`stdError` 缺失是已经修复的编译回归，不再作为当前失败报出。报告收尾没有改任何被测文件，未通过放宽断言、删除测试或 skip 改绿。

## 8. 未决项与残余风险

| 项目 | 已有结论、缺失证据与影响 |
|---|---|
| 在线 guard / callback / vault 迁移 | 第 2 节已完成静态结论，M-08 的跨身份幂等/回执隔离没有实现。缺迁移协议、在途结算证明及多身份集成；不属于当前固定布线测试所证明的安全性。 |
| 真实收费、欠费停服与补费恢复 | I-02。缺 deployed SYSTEM / proxy 的完整实现或可核验交易证据，当前 mock 无真实扣费、premium、refund、债务优先抵扣和实际送达。不能给出保证的 callback 次数或声称资金可从 proxy 提回。 |
| 继承付款分支的测试覆盖 | `AbstractPayer.pay/_pay` 已按代码追踪，金额例子为静态推演；当前 142 个测试没有专门运行足额/不足额/收款拒绝的独立用例。报告不新增审计范围外测试，不把前任“准备添加付款测试”的日志标题当测试已落地。 |
| 日志排序、重组与事件 emitter | M-03 的本地规则和测试成立，缺真实网络 `logIndex` 跨交易定义、重组/最终性及历史重投规则的归档证据。当前价格游标不按 blockHash 回滚，Cron 旧块主动忽略且不追买；它们是本地行为，不能保证网络给出全局顺序。真实 Cron 合约/topic 及 proxy 地址仍需按部署环境确认。 |
| 跨链配置与在途请求 | band 是请求快照，owner 改阈值不撤销旧 callback；`resetLatches` 会主动开新 crossing，和 `forceCheck` 的原 id 重试不同。配置变更及 feed 信任是管理员控制的演示假设，不能推成实时全局优先级/撤单保证。 |
| 目标链 EVM 与依赖供应链 | I-03。缺 Lasna/Base Sepolia 对当前产物 target 的支持证据；缺 vendored Omni 确切上游 commit / 完整性对照及已归档的 compiler/dependency advisory 排查。已有搜索轨迹不足以宣称无已知漏洞。本次保持 compiler 与最终配置，不再试换 target。 |
| 测试广度 | 已有关键 unit、四个 fuzz 和固定布线 red-team integration，全量 142/142；没有状态机 invariant、全排列跨链交付证明、覆盖率证明或真实网络故障注入。MockSystem 的 unsubscribe 计数不能证明服务端删除，prank 不能证明网络注入实现。DCA 的 distinct 确认是不同 tick id 在送达时读取当前 feed，不证明三次独立的预言机更新或固定时间间隔。 |
| 文档与 mock 产品边界 | L-04 的旧测试数、latch/id 及 fee 上限语句仍在；以本报告的准确行为为准。I-01 的账本可凭空创建且价格受 owner 控制，不是资产托管/DEX 实盘实现；不需要为演示改成真实金融协议。 |

本次报告交付无硬阻塞。上述未决项明确缺证据或超出固定布线测试的保证范围，未编造已验证结论，也没有对外部基础设施作未经证实的漏洞指控。报告写完并核对后，按收尾简报在仓库根目录执行 `touch DONE`。

