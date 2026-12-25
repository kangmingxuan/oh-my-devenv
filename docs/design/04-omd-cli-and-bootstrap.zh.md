# omd CLI 与引导程序

状态：已接受。

仓库所有者批准了 Wave 4 的 D1–D6。PR 4.1 和 4.2 建立了 overlay 和 CLI 契约。
PR 4.3 增加首次备份恢复。PR 4.4 负责预设清单和首次安装入口。

## 架构

```mermaid
flowchart LR
    Launch[已部署的 omd 启动器] --> Source[chezmoi source-path]
    Source --> CLI[保留源码中的命令分派器]
    Direct[卸载后的直接命令] --> CLI
    CLI --> Commands[where · update · check · overlay · uninstall]
    CLI --> Restore[预览或执行 restore]
    Hook[首次备份 hook] --> Snapshot[带时间戳的快照]
    Snapshot --> Restore
    Manifest[本地 overlay 清单] --> Restore
```

启动器定位源码并转发参数。源码中的命令分派器实现 CLI。chezmoi 管理配置和
hook 执行。卸载保留源码和首次备份。启动器移除后，直接恢复命令调用同一个分派器。

## 所有者决定

| ID | 批准的契约 | 其他方案及取舍 |
| --- | --- | --- |
| D1 | Windows 在用户 bin 目录同时部署 `omd.ps1` 和 `omd.cmd`。PowerShell 直接运行脚本。批处理启动器支持命令提示符和进程调用，并在卸载移除启动器时转发退出状态。Unix 部署一个可执行启动器。 | 只有 PowerShell 脚本会限制其他进程调用。原生可执行文件增加发布和安装负担，留待后续评估。 |
| D2 | 普通启动器用 `chezmoi [--config=…] source-path` 动态定位源码，并确认 overlay 清单和平台分派器是普通文件。 | 模板启动器把 apply 时的源码位置和配置写入脚本。动态定位支持移动源码，也便于静态检查启动器。 |
| D3 | [overlay 清单](../../bootstrap/manifests/local-overlays.tsv)的第五列取值为 `unix`、`windows` 或 `both`，第六列取值为 `standard` 或 `secret`。初始化和检查选择当前平台。卸载和恢复保护所有平台的 overlay。初始化 `ssh_config` 和 `git_hooks` 时必须传入 `--name`。 | 拒绝所有通配模式会要求用户手动配置。猜测文件名会隐式决定落盘位置。 |
| D4 | 恢复只填补缺失文件。相同字节记为 `unchanged`。内容不同或路径被其他对象占用时记为 `conflict`。多个快照时，执行恢复必须明确选择。Windows 卸载保留已验证的 profile 回滚备份。Unix 可用 `--no-backup` 跳过卸载前归档。 | 覆盖现有文件并写第三份备份会增加恢复依赖。修改时间无法判断用户意图。跳过 Windows 备份会移除已验证的 profile 回滚路径。 |
| D5 | Windows 在输入和输出均未重定向的交互会话中先加载 secrets overlay，再加载本地 profile。提示符探测时跳过加载。有效占位符只输出文件路径和行号。overlay 类型或 secrets 权限不安全时，环境检查失败。 | 手动加载无法在交互会话中自动生效。把每个占位符当成错误，可能因用户自有文本误判而中断 apply。 |
| D6 | PR 4.4 负责 `bootstrap/manifests/presets.tsv` 和 `bootstrap/install.{sh,ps1}`。Workstation 启用桌面基线、Go、Node 和 Python 工具。Server 关闭桌面基线和 `agents`，并启用 Go、Node 和 Python 工具。Minimal 关闭所有选项。2026-12-24，维护者撤销了 D6 中在 `workstation` 和 `server` 默认开启 `agents` 的决定。`workstation`、`server` 和 `minimal` 三个预设现在都将 `agents` 的初始值设为 `false`。这使得在 v1.0.0 冻结前，仍需显式选择才会运行 AI 工具的厂商安装器。预设要求新配置，只给 init 提示提供初始值。安装器预览时不写盘，执行时只安装缺少的引导工具，再调用 `chezmoi init --apply`。补全清单登记已验证的 `gh` 和 `codex` 原生适配器。 | 原 D6 优先让 Server 预设包含无界面的 agents 栈。2026-12-24 的决定则优先要求用户显式选择运行厂商安装器。仅提供工具安装说明无法完成一键安装。手动维护 `claude`、`agy` 和 `herdr-core` 的静态补全词表容易偏离 CLI。 |

## Overlay 符号链接

在 Unix 和 Windows 上，`omd check` 和 `omd overlay list` 允许用户自有的
`standard` overlay 使用指向可读普通文件的符号链接。`bootstrap.env` 是例外。
这两个命令拒绝 `secret` overlay、`bootstrap.env` 和 overlay 父目录上的符号链接。
初始化和导入拒绝符号链接目标。恢复和卸载保护所有 overlay 路径，包括符号链接。

## 恢复约束

1. 检查参数以及显式配置的 chezmoi 目标。Unix 还检查固定的
   `XDG_CONFIG_HOME`。
2. 通过平台 hook 的辅助函数定位备份根目录。拒绝链接形式的根目录或快照。
   按当前写入方的命名格式选取快照。
3. 检查整个快照。Unix 从快照内的路径解码原始绝对路径。Windows 从
   `drives/<drive>/...` 解码。拒绝链接、格式错误的条目、空快照以及不安全的目标上级目录。
4. 要求每个目标位于 HOME 内。Windows 也允许精确匹配 Hook 15 选定的
   本地 PowerShell profile。profile 解析默认使用当前用户的全宿主 profile，
   并读取 `OH_MY_DEVENV_WINDOWS_PROFILE_PATH` 覆盖值。
   拒绝备份根目录内的目标。目标或上级路径匹配 overlay 时拒绝恢复。
   同一路径在计划中既作文件又作目录时拒绝恢复。
5. 确定每个文件的动作。预览输出计划。执行时逐级创建缺失目录并复查，
   再独占发布完整文件。Unix 先在临时文件中准备字节和普通权限位，再建立硬链接。
   Windows 用 `CreateNew` 建立临时文件，校验 SHA-256 和长度后发布文件。

第一轮检查完成后才能写入。文件系统错误可能中断执行。重新预览可以查看上次已完成的文件。
冲突文件保留在原位，其余有效且缺失的目标仍可恢复。执行后如果存在冲突，退出码为 `1`。

## 设计原则

- P1 要求每种备份写入方只有一种快照格式。无效快照保留供检查。
  恢复使用当前格式，并在两轮处理中实施路径约束。
- P2 由平台 hook 辅助函数确定备份根目录，由六列清单确定 overlay 成员。
  每个平台的两个只读命令都用同一个 overlay 辅助函数判断哪些条目允许符号链接。
  备份写入方决定快照格式，分派器在恢复入口检查格式。集成检查使用实际写入方和保留的源码。

## 验证矩阵

| 范围 | 验证 |
| --- | --- |
| Unix 分派器和保留源码 | Bash 3.2 冒烟检查覆盖参数、预览零写入、文件权限、冲突、快照选择、overlay、不安全路径以及卸载后的直接恢复。 |
| Windows 分派器 | Pester 覆盖合成快照、重定向 profile 的路径约束、全平台 overlay、junction 拒绝和时间戳校验。PSScriptAnalyzer 检查 Windows 脚本约定。 |
| Windows 托管 CI | 原生 Windows 配置任务备份已有内容，通过启动器卸载，从保留源码预览并执行恢复，再对比恢复文件和备份的字节。 |
| 用户操作 | [命令参考](../02-reference.md#day-to-day-commands)和[卸载后恢复](../03-maintenance.md#restore-first-run-backups)。 |
