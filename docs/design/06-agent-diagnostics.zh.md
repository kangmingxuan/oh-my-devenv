# Agent 诊断

状态：已在 v0.17.0 实现。

维护者于 2026-12-12 批准分六批实施的路线图，并于 2026-12-14 确定 S1–S3。
本文记录已发布的契约，以及设计和实施评审中考虑过的备选方案。

## 目标和现状

为 agent 提供带版本的诊断报告、仅存于源码的工作流程和 CI 恢复证据。
报告是证据，不是修改机器的许可。

[Unix 检查器](../../bootstrap/scripts/check.sh)和
[Windows 检查器](../../bootstrap/windows/check.ps1)都提供文本和 JSON 输出。
[Unix](../../bootstrap/scripts/omd.sh) 和 [Windows](../../bootstrap/windows/omd.ps1)
分派器都提供 `omd check --format json` 和 `omd doctor`。
[Hook 60](../../.chezmoiscripts)仍使用有效配置以文本模式调用检查器，
然后输出后续步骤。CI 检查和恢复顺序见 S3。

在设计基线 `ad78ec3`，`omd check` 拒绝操作数，CI 依靠文本输出判断 hook 是否成功。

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
| `owner` | 检查的 owner 标识。目录声明支持的取值。 |
| `status` | `ok`、`warn`、`error` 或 `skip` 之一。 |
| `detail` | 人类可读的检查结果，以及需要时的手动步骤。 |
| `repair` | 一个精确、安全、可运行的命令，或 `null`。这不是执行许可。 |

[目录](../../bootstrap/manifests/checks.tsv)声明 ID、layer 和 owner。
各平台检查器将观测结果映射到记录并校验字段。
不要将未运行的探测视为健康。报告应避免包含秘密或原始配置值。手动步骤属于
`detail`，不应写成看似可执行的命令字符串。

维护者批准了以下输出流契约。它适用于 `omd check --format json` 和直接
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

受托的设计负责方将证据收集方式留给 PR 6.1 评审决定。一份设计评审建议从
Hook 60 本身捕获 JSON。PR 6.1 实现了另一份评审的建议：Hook 60 保持文本模式，
另行运行 `omd check --format json`。[Unix CI](../../bootstrap/scripts/ci-apply.sh)
和 [Windows CI](../../bootstrap/windows/tests/ci-configuration.ps1)
校验报告 schema、预期 ID、状态和检查器退出码。

`apply-linux` 和 `apply-windows` [任务](../../.github/workflows/ci.yml)运行以下恢复演练。

```text
健康 JSON → 卸载 → 预期错误 ID → restore 预览
          → restore --apply → 重新 apply → 健康 JSON
```

CI 要求卸载后出现预期错误 ID，并验证预览未修改目标、恢复后的字节符合预期。
它在最终健康检查前重新 apply 基线，并为每个任务向 `GITHUB_STEP_SUMMARY`
写入一行。CI 将 repair 字符串作为数据处理，缺少必需的证据时会失败。演练使用一次性 CI
机器，不能证明用户机器上的恢复成功。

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

维护者选择单个精确命令或 null 作为 `repair`。其他方案包括命令列表和自由格式的
说明。设计评审考虑过将 skill 部署到 HOME，或让 `omd doctor` 成为 JSON 入口。
维护者选择通过 `omd doctor` 输出仅存于源码的 skill、通过 `omd check` 提供 JSON，
并在现有 apply 任务内进行恢复演练。这些选择保持诊断、审阅和修改的边界。

维护者在 R1 中安排诊断工作完成后发布 v0.17.0。发布流程要求发布 PR、带注解的
标签和 stable 快进。R1 取代早期路线图中的版本标签。发布 v1.0.0 前，须另行询问维护者。
