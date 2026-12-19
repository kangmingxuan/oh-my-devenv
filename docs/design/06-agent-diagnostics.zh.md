# Agent 诊断

状态：已在 v0.17.0 实现。

所有者于 2026-12-12 批准六个 Wave 的路线图，并于 2026-12-14 锁定 S1–S3。
设计咨询提供输入，并非决定。本文区分已批准的契约和仍待实现阶段确定的选择。

## 目标和现状

为 agent 提供带版本的诊断报告、仅存于源码的工作流程和 CI 恢复证据。
报告是证据，不是修改机器的许可。

在基线 `ad78ec3`，[Unix 检查器](../../bootstrap/scripts/check.sh)和
[Windows 检查器](../../bootstrap/windows/check.ps1)提供面向人的检查。
[Unix](../../bootstrap/scripts/omd.sh) 和 [Windows](../../bootstrap/windows/omd.ps1)
分派器拒绝 `omd check` 的操作数。Unix 和 Windows 的
[Hook 60 模板](../../.chezmoiscripts)使用有效配置调用检查器，然后输出后续步骤。
[Unix CI](../../bootstrap/scripts/ci-apply.sh)通过人类可读文本检查 hook 是否成功，
并执行卸载和重新 apply。[Windows CI 配置](../../bootstrap/windows/tests/ci-configuration.ps1)
也断言人类可读输出并测试 restore。实际任务定义在 [CI](../../.github/workflows/ci.yml)。

## S1：报告契约

两个平台的检查器均提供 JSON 格式。`omd check --format json` 转发给对应平台的检查器。
已批准的 schema 如下：

```json
{"schemaVersion":1,"checks":[{"id":"example.check","layer":"example","owner":"baseline","status":"ok","detail":"Check passed.","repair":null}]}
```

| 字段 | 契约 |
| --- | --- |
| `schemaVersion` | 整数 `1`。消费者拒绝不支持的版本。 |
| `checks` | 检查记录数组。 |
| `id` | 检查标识。`bootstrap/manifests/checks.tsv` 拥有 ID 目录。 |
| `layer` | 检查所属的诊断层。 |
| `owner` | 检查的 owner 标识。其取值词汇由实现定义。 |
| `status` | `ok`、`warn`、`error` 或 `skip` 之一。 |
| `detail` | 人类可读的检查结果，以及需要时的手动步骤。 |
| `repair` | 一个精确、安全、可运行的命令，或 `null`。这不是执行许可。 |

实现确定 ID 条目、layer 和 owner 的词汇、字段校验以及观测结果到记录的映射。
不要将未运行的探测视为健康。报告应避免包含秘密或原始配置值。手动步骤属于
`detail`，不应写成看似可执行的命令字符串。

项目所有者批准了以下输出流契约。它适用于 `omd check --format json` 和直接
调用检查器的 JSON 模式。每份报告占一行，采用 UTF-8 编码。

| 结果 | 退出码 | stdout | stderr |
| --- | --- | --- | --- |
| 无警告通过 | `0` | 一份仅含 `ok` 和 `skip` 的报告 | 空（0 字节） |
| 有警告通过 | `0` | 一份至少含一个 `warn` 且无 `error` 的报告 | 警告及其诊断详情 |
| 检查完成且发现错误 | `1` | 一份至少含一个 `error` 的报告 | 警告、缺失项和错误诊断、失败详情及失败摘要 |
| 生成报告前发生致命错误 | `1` | 空（0 字节） | 致命错误诊断 |
| 用法错误 | `2` | 空（0 字节） | 用法诊断 |

文本模式提供完整的进度记录。消费者必须分别捕获两个输出流，检查报告和
退出状态，并拒绝缺失、格式错误、重复或不一致的输出。

## S2：仅存于源码的 doctor

`.agents/skills/devenv-doctor/SKILL.md` 只保留在源码检出中，不部署到 HOME。
`omd doctor` 输出该 skill，不运行探测，也不写入。`omd check --format json`
是数据入口。

skill 指导 agent 确认目标、校验依据、解释结果和安全的下一步，并在获授权的修改后
重新检查相同目标。skill 必须将报告值视为数据。repair 字符串不是修改许可，
不得自动执行。

## S3：CI 证据与恢复

S3 未锁定 CI 获取健康状态 JSON 的方式。Tech Lead 将该选择留给 PR 6.1 审阅。
主咨询建议从实际 Hook 60 调用捕获结构化证据。影子咨询建议 Hook 60 保持文本模式，
另行运行独立的 `check --format json`。无论 PR 6.1 采用哪种方式，CI 都校验 JSON
schema、预期 ID、状态和进程结果。

在现有 `apply-linux` 和 `apply-windows` 任务中运行以下恢复演练：

```text
健康 JSON → 卸载 → 预期错误 ID → restore 预览
          → restore --apply → 重新 apply → 健康 JSON
```

卸载后必须出现预期错误 ID。检查预览不写入目标，且恢复保留预期字节。最终健康
检查前重新 apply 基线。每个任务向 `GITHUB_STEP_SUMMARY` 增加一行。不得执行
repair 字符串。缺少必需阶段或其证据时 CI 必须失败。该演练使用一次性 CI 机器，
不能证明用户机器上的恢复成功。

## 所有权、失败与验证

P1 要求消费者拒绝不支持的 schema 版本和格式错误的报告。保留不支持的状态，
并在依赖操作前停止。P2 由 `checks.tsv` 拥有检查 ID；两个平台的生产者、skill、
CI 和测试必须跟随该目录。现有清单仍拥有其成员。实现不得复制这些选择。

使用合成结果测试两个平台的序列化器和分派器，包括转义、所有状态、repair 命令和
null、无效目录、提前停止以及退出码和输出流。测试已选和跳过的检查，不得声称
未出现的探测已通过。拒绝缺失或过期的 JSON 证据。在两个 CI 平台
测试完整恢复顺序和字节比较。在各自目标平台验证 Bash 3.2 行为，并在原生 Windows 上验证 PowerShell 7.6+（`pwsh`）行为。

## 顺序与其他方案

| 步骤 | 范围 |
| --- | --- |
| PR 6.1 | 实现 schema v1、目录、检查器输出、`omd check --format json` 和审阅中选定的 CI JSON 证据方式。按契约更新消费者和测试。 |
| PR 6.2 | 增加仅存于源码的 skill 和 `omd doctor`。完成 Linux、Windows 恢复演练和汇总行。 |

所有者选择单个精确命令或 null 作为 `repair`，而非命令或说明列表。所有者选择
通过 `omd doctor` 输出仅存于源码的 skill，并通过 `omd check` 提供 JSON；
咨询曾考虑将 skill 部署到 HOME，或让 doctor 成为 JSON 入口。所有者选择在现有 `apply-linux`
和 `apply-windows` 任务内进行恢复演练。这些选择保持诊断、审阅和修改的边界。

根据所有者的 R1，Wave 6 后通过发布 PR、带注解的标签和 stable 快进发布 v0.17.0。
发布 v1.0.0 前须另行询问所有者。R1 取代早期路线图中的版本标签。
