# 技术设计：可选工具链栈

状态：已接受。阶段 1（Go 栈）已在 v0.6.0 发布。阶段 2（第 10 节）已在 v0.7.0 发布。阶段 3 已推迟，见第 6 节。agents 栈首次发布于 v0.9.0。第 11 节记录 2026-12-05 的 Herdr 核心与图形界面设计。

## 决策与归属

下表记录维护者于 2026-11-29 提出的建议和反馈。

| 决策 | 说明 |
| --- | --- |
| 让用户跳过不需要的语言工具链 | 由维护者提出，以 Go 为例。 |
| 小步交付 | 先做 Go，再做其他栈，最后做安装档位。 |
| Python 和 uv 属于核心 | 维护者表示 Python 和 uv 可以归入核心。设计将两者归入核心。 |
| 阶段 1 计划 | 设计作者提议为 Go 提供一个默认开启的开关，关闭时不卸载。维护者对阶段 1 计划没有异议。 |
| 阶段 2 计划 | 设计作者总结了第 10 节的决策，维护者表示同意。 |
| 推迟阶段 3 | 设计作者建议在出现具体需求之前推迟安装档位，维护者表示同意。 |

经过三份设计评审后，设计作者在上述范围内做出其余决策（D2–D11 和第 5 节）。

2026-12-26，维护者决定在 `1.x` 中保留 [`stacks.txt`](../../bootstrap/manifests/stacks.txt) 中的四个栈（`go`、`node`、`python-tools` 和 `agents`）。Rust 和 .NET 等额外语言工具链留在内置栈之外。新增、重命名或移除必需栈属于[主版本变更](01-release-and-versioning.en.md#1x-compatibility-and-version-bumps)。栈 ID 和提示文字是冻结的公开 API。已保存的配置可能缺少新增或重命名后的栈键。`stack-enabled` 在缺少必需键时会终止，`omd update` 不会重新初始化配置。请使用项目配置、[本机 `config.local.toml` 扩展配置](../local-overlay-examples/README.md#mise-machine-local-configuration)，或原生工具，例如 `rustup`、厂商的 SDK 安装程序或 WinGet。

2026-12-27，维护者决定在交互式 init 和所有引导预设中默认关闭 `go`，由用户显式开启。已有机器保留已保存的选择。

## 1. 问题

引入可选工具栈之前，基线在每个受支持的平台上声明同一套运行时和生态工具。从不写 Go 的用户也会安装 Go、`golangci-lint`、`gopls` 和 `dlv`，以及 `golangci-lint` 和 `dlv` 的补全。托管的 shell 环境还会设置 `GOPATH` 和 `GOBIN`，并把 `GOBIN` 加入 `PATH`。

本地 mise 设置（例如 `disable_tools`）可以把一个工具移出 mise 的有效清单。它管不到独立的 Go 工具安装器、环境设置和补全，所以不是工具链开关（见第 5 节）。

## 2. 目标与非目标

目标：

- 让每台机器把一个语言工具链作为整体关闭。
- 交互式 init 默认启用 `node` 和 `python-tools`。交互式 init 和所有[引导预设](../../bootstrap/manifests/presets.tsv)都默认关闭 `go` 和 `agents`。重新初始化通过[初始化模板](../../.chezmoi.toml.tmpl)中的 `promptBoolOnce` 保留已保存的选项（见 D2）。
- 配置文件和清单仍是唯一的事实来源。
- 用同一个模型覆盖 macOS、Ubuntu/Debian、Arch Linux 和原生 Windows。

非目标：

- 单个工具的开关。
- 用户关闭栈时卸载这个栈。
- `minimal`、`dev` 等安装档位。阶段 3 在栈的基础上设计它们。
- 改变由哪个 Python 管理 uv 工具。Python 留在核心层。

## 3. 术语

- **核心**：始终安装。核心包括 shell 设置、Git、mise、Python、uv 和 `pre-commit`。本仓库自己的工作流需要 `pre-commit`，所以它属于核心。
- **栈**：一组可以在单台机器上整体关闭的工具链或工具。栈拥有适用的基线 mise 条目、生态工具、补全、环境变量、`PATH` 条目和检查。
- **桌面基线**：现有的持久化选项 `desktopBaseline`。它的默认值随平台而定。本设计不改变它。

计划中的栈：

| 栈 | 成员 | 阶段 |
| --- | --- | --- |
| `go` | mise 的 `go` 和 `golangci-lint`；`go-tools.txt`（`gopls`、`dlv`）；`golangci-lint` 和 `dlv` 的补全；`GOPATH`、`GOBIN`、`GOBIN` 目录和 `GOBIN` 的 `PATH` 条目；以及它们的检查 | 1 |
| `node` | mise 的 `node` | 2 |
| `python-tools` | `uv-tools.txt` 中的 `ruff` 和 `basedpyright`，以及 `ruff` 的补全 | 2 |
| `agents` | 在受支持的架构上安装 Codex CLI、Claude Code、Antigravity CLI 和 `herdr-core`。`herdr-app` 还要求桌面基线生效。见[有序清单](../../bootstrap/manifests/ecosystem/agent-clis.txt)。 | 4 |

## 4. 决策

### D1. 单位是栈

一个开关覆盖整个工具链。单个工具的开关会成倍增加提问、测试状态和契约面，目前没有具体需求。想要 Go 但不要 `dlv` 的用户，仍可以通过现有 overlay 增加或固定工具。

### D2. 数据模型：`[data.stacks]`

在 chezmoi 配置的 `[data.stacks]` 下为每个栈存一个布尔值：

```toml
[data.stacks]
    go = true
```

`.chezmoi.toml.tmpl` 用 `promptBoolOnce` 询问一次 `stacks.go`。提问默认值为 `false`。用 chezmoi v2.73.2 测试确认，这个带点的路径会保留已存的 `true` 或 `false`。已存的值优先于 `--promptBool` 给出的答案，除非 `--prompt` 强制重新询问 once 类提问。

chezmoi 也有 `promptMultichoiceOnce`。阶段 1 只有一个栈，所以 yes/no 提问最直接，每个栈一个布尔值也让各个值互相独立。阶段 2 再考虑提问的形式。

用户可以用以下方式之一修改选择：

- 运行 `chezmoi init --prompt` 并重新回答。
- 编辑 chezmoi 配置文件中的 `stacks.go`，然后 apply。

要在无人值守的首次 init 中开启 Go，传入 `--promptBool 'Install Go toolchain stack=true'`，并同时给出其他提问的答案。提问文本是这个接口的一部分，发布后保持不变。

### D3. 缺少 key 是错误，不取默认值

> **阶段 1 的历史流程。** 下文的升级和恢复步骤已由[维护指南](../03-maintenance.md#release--rollout)取代。
> 日常更新请运行 `omd update` 或 `chezmoi update`。如果必需的布尔值缺失或无效，先用 `chezmoi edit-config` 修正，再运行 `chezmoi apply`。

没有 `stacks.go` 的配置会失败，并提示运行 `chezmoi init`。仓库不允许回退加载器的规则支持这样做。运行时默认值还会让已有机器在不回答新问题的情况下继续 apply，直到它的配置下次重新生成。

读取已保存的配置时，`check.sh` 和 `check.ps1` 都会拒绝缺失或非布尔值的 `desktopBaseline`，并提示运行 `chezmoi init`。`.chezmoiignore` 和读取 `desktopBaseline` 的模板统一调用共享的 `desktop-baseline` partial；无论 `stacks.agents` 是否开启，只要配置含有该键但值不是布尔值，就会在写入托管目标或运行 hook 之前报错。省略该键时输出 `false`，因此 `chezmoi managed` 仍能列出目标。调用检查器时显式传入的桌面选项优先于已保存的值。

共享的 `stack-enabled` partial 校验 `stacks` 下的键，`desktop-baseline` 校验 `desktopBaseline`。两者都输出 `true` 或 `false`。在模板条件中使用时必须显式与 `"true"` 或 `"false"` 比较，因为字符串 `"false"` 在模板条件中为真；参数和开关位置则直接渲染该文本。`stack-enabled` 在缺少 key 或值不是布尔值时报错；`desktop-baseline` 在键存在但值不是布尔值时报错，并把缺失已保存选项的拒绝留给平台检查器。

chezmoi 逐个 apply 条目，并在 apply 某个条目时才渲染它。所以后面某个模板的失败，可能发生在前面的写入和 `run_before` hook 之后。`.chezmoiignore` 调用 `enabled-stacks`。它对清单中的每个栈键调用 `stack-enabled`，在执行仓库的 `run_*` 脚本和写入托管目标前拒绝无效的栈选项。chezmoi 在读取源状态时渲染 `.chezmoiignore`。用 chezmoi v2.73.2 测试确认：那里的 `fail` 会让 apply 在 `run_before` 脚本运行之前、在任何托管文件写入之前停止。这个保证不覆盖 chezmoi 自己的命令 hook 和它的持久化状态。

会求值 `.chezmoiignore` 的命令都会经过这道检查，包括 `apply` 和 `managed`。`chezmoi execute-template` 会跳过 `.chezmoiignore`；只有当探测模板调用了 partial 时，探测才会触发检查。`uninstall.sh` 和 `uninstall.ps1` 会调用 `chezmoi managed`，所以在当前配置提供合法的 `stacks.go` 布尔值之前，它们也会失败。运行 `chezmoi init` 是恢复这个值的一种方式。

上段描述的是阶段 1 的检查。阶段 2 要求三个工具栈的值都是布尔值。参见 [P7](#p7-升级)。

**历史升级步骤。** 已有机器的升级只需一条命令：`chezmoi update --init`。它拉取新源码，重新生成配置（提问默认保留 Go），然后 apply。普通的 `chezmoi update` 会先更新源码检出目录，然后在改动任何目标文件之前以 `chezmoi init` 提示失败。阶段 1 在 CHANGELOG 和维护文档中写明这一步。阶段 2 会新增 key，并再重复一次这一步。

### D4. 在各条目所在之处声明归属

| 条目 | 如何声明属于 Go 栈 |
| --- | --- |
| `dot_config/mise/config.toml.tmpl` | `go` 和 `golangci-lint` 放在栈条件块内。 |
| `bootstrap/manifests/ecosystem/go-tools.txt` | 整个文件属于 Go 栈。栈关闭时，hook 50 和检查跳过它。 |
| `bootstrap/manifests/shell/completions.txt` | 新增一个可选的第二列，写明所属的栈，例如 `dlv<TAB>go`。没有这一列的行属于核心。 |
| `dot_zsh/env.zsh.tmpl`、`dot_bash/env.bash.tmpl` | `GOPATH`、`GOBIN` 和 `GOBIN` 的 `PATH` 条目放在栈条件块内。 |
| Unix hook 50 和 55、`check.sh` | 只在栈开启时调用 `setup_go_env` 并把 `GOBIN` 加入 `PATH`。`setup_go_env` 会创建 `GOBIN` 目录，所以关闭状态的机器不能调用它。`check.sh` 先设置核心 `PATH`，读取开关，再按需设置 Go。 |
| Windows PowerShell 辅助脚本 | 见 D10。 |

> 2026-12-04 决定：Unix 停止设置表中记录的环境变量默认值。使用 Go 的引导步骤向 Go 查询安装目录，shell 启动时根据继承的环境或 overlay 确定 PATH 条目。Unix 的 Go 栈关闭 mise 的 `GOBIN` 注入。

> 2026-12-04 决定。Windows 采用同样的 Go 默认值。参见
> [Windows 环境设计](02-native-windows.zh.md#hook-中的环境)。

> 2026-12-04，设计作者在维护者批准的 PR C 范围内修订了 shell PATH 规则。
> shell 启动时只根据继承的值确定 Go 的 PATH 条目。
> 如果在 `env.sh` 中设置 `GOBIN` 或 `GOPATH`，也在该文件中将 Go 二进制目录加入 PATH。
> 此决定取代上文的启动规则。

补全的新列改变了清单格式。在同一个改动中更新这个契约的所有使用方：

- `install-shell-completions.sh` 和 Windows 的 `completions.ps1` 读取器在任何改动之前校验整个清单：列数、重复项和未知的栈名。
- `install` 和 `check` 通过显式参数从调用方获得已开启的栈。它们先选出目标条目，再探测可执行文件。关闭后仍在 `PATH` 上的 Go 命令，不能保留或重新生成它的补全。
- `list` 保持不筛选。它在任何栈状态下都列出所有自有的补全文件，这样 `uninstall.sh` 和 `uninstall.ps1` 仍能删除遗留的 Go 补全。
- 清理仍是对已开启目标集合的一次遍历。这是现有的归属契约。
- 传入已开启栈的调用方：Unix hook 55、经由 `check.sh` 的 Unix hook 60，以及 Windows hook 55 和 60。

拆分清单（一个核心文件加每个栈一个文件）也能用一次遍历完成清理。带归属列的单个文件只需一种解析格式、读一份清单，所以本设计保留单个文件。

### D5. hook 重跑跟随渲染后的状态

> 2026-12-02，设计作者在维护者批准的补全修复范围内更新了 hook 55 的设计。
> 每次 apply 时，hook 55 按当前来源检查所选补全目标。只在目标文件缺失或字节不同时写入。
> 此规则取代本文此前关于 hook 55 的哈希和指纹规则。

栈选择会改变渲染后的 mise 配置。对渲染结果计算 hash，让 hook 按生效配置触发。

规则：

- 对渲染后的 mise 配置计算 hash。Hook 40 使用完整的渲染结果，hook 50 省略其中的 Node 条目。Go 关闭时，提高 Go 版本号不会改变这些 hash。
- 只在栈开启时，对仅属于 Go 的输入（`go-tools.txt`、`go-tools.sh`、`install-go-tools.sh`、`install-go-tools.ps1`）计算 hash。
- 不改变 mise 工具表的栈（例如阶段 2 的 `python-tools`），必须通过每个受影响 hook 实际使用的输入，或通过一个显式渲染的开关值，让这些 hook 发生变化。
- 切换 Go 会改变两种平台的 hook 40 和 50。hook 55 在每次 apply 时接收实际生效的栈选择。agents 开启时，切换 Go 也会改变 hook 51，因为启动器查找使用依赖 Go 选择的路径。两种平台的 hook 60 都接收完整的生效栈选择。
- 两种平台的 hook 55 和 60 都是 `run_after` hook，每次 apply 都会运行。hook 55 按当前来源检查所选补全目标，只写入缺失或字节不同的文件，并清理过时的受管文件。

### D6. 关闭栈是停止管理，不是卸载

用户设置 `stacks.go = false` 并 apply 之后：

- 托管的 shell 和 PowerShell 配置不再设置 `GOPATH`、`GOBIN` 和 `GOBIN` 的 `PATH` 条目。
- 托管的 mise 配置不再列出 `go` 和 `golangci-lint`。已安装的版本保留。用户可以用 `mise uninstall` 删除它们；`mise prune` 只删除没有被任何已跟踪配置使用的版本。
- hook 50 跳过 `go-tools.txt`。`GOBIN` 中的二进制文件保留。
- 补全安装器清理它自己标记的 Go 补全文件。不属于它的文件保留。
- 检查不再要求基线 Go 成员和 Go 生态工具。
- 在 Windows 上，hook 15 不再把 `GOBIN` 加入用户 `Path`。之前 apply 加入的条目保留，它的归属记录也保留，所以 `uninstall.ps1` 仍能删除这个确切的条目。

阶段 1 在 onboarding 指南中加入手动清理命令。自动卸载可能删掉 `GOBIN` 中用户自有的二进制文件，目前也不需要。

### D7. 栈之外由用户选择的 Go 归用户所有

`stacks.go` 关闭时，用户仍可以通过 `config.local.toml` 选择 Go。这时托管配置不设置 `GOPATH` 和 `GOBIN`，也不把 Go 目录加入 `PATH`。需要自定义 Go 值的用户在 `env.sh` 或 `profile.local.ps1` overlay 中设置，并在那里把自定义的 Go bin 目录加入 `PATH`。打开栈才是获得托管 Go 设置的受支持方式。

通用的 mise 检查继续读取合并后的配置，并报告 overlay 所选的 Go 版本是否已安装。这些检查不加按名称的排除。

### D8. 托管配置中不为 Go 开启 mise 原生版本文件

mise 只为 `idiomatic_version_file_enable_tools` 中列出的工具读取原生版本文件，默认值是 `[]`。对 `go`，这些文件包括 `go.mod` 和 `go.work`。如果托管配置开启了它们，一个指定了未安装 Go 版本的合格文件，可能在自动安装开启时让 mise 安装 Go，从而绕过 `stacks.go = false`。托管配置中不把 `go` 放进这个列表。用户 overlay 和项目配置按 D7 归用户所有。Python 属于核心。PR #96 已加入 `python`。

### D9. 检查读取与 apply 相同的开关

`check.sh` 通过 chezmoi 读取已保存的栈选项。如果调用方省略桌面参数，平台探测会读取已保存的桌面布尔值。

`check.ps1` 有两个入口，两个都必须可用：

- hook 60 显式传入开关。
- 直接运行（onboarding 文档中有说明）不传任何参数。这时 `check.ps1` 像 `check.sh` 一样，通过 `chezmoi execute-template` 和 D3 的 partial 读取 `stacks.go`。

`check.ps1` 先设置核心可执行文件搜索路径，以便找到 `chezmoi`。它先解析栈和桌面选项，再检查 profile、`Path`、生态工具和补全。显式绑定的选项优先于已存的值。已保存的桌面选项按 D3 校验。

### D10. Windows 辅助函数以显式参数接收开关

`dot_config/oh-my-devenv/powershell/environment.ps1` 有两类使用方。部署后的 profile 加载部署后的副本。引导代码（`common.ps1`）、profile 探测和 Pester 测试直接 dot-source 源码树中的文件。改名为 `.tmpl` 会破坏这些直接加载。

规则：

- `environment.ps1` 和 `profile.ps1` 保持为普通 PowerShell 文件。
- `Get-ManagedProfilePathEntry`，以及 `Update-HookPath` 中 hook 运行时的 `GOPATH`/`GOBIN` 设置，接收一个显式的 Go 参数。只在它开启时输出或设置 Go 条目。只用核心的调用方只请求 mise shims 和 `~/.local/bin`。Go 工具安装器在它自己的入口处设置 Go 环境。
- 把开关传给每个使用方。阶段 1 的调用点清单：
  - hook 15（用户 `Path`）。
  - hook 30，它自己调用 `Update-HookPath -Managed`；以及 `Install-Mise` 的 WinGet 分支，它会再调用一次。两者都只用核心。
  - 补全包装脚本 `install-shell-completions.ps1` 及其辅助函数。
  - hook 40，它调用 `Update-HookPath -Managed`。
  - hook 50，它调用 `Update-HookPath -Managed`，然后直接调用 dot-source 进来的安装器中的 `Install-GoTool`。dot-source 时安装器的独立运行设置不会执行，而 `Install-GoTool` 读取 `GOBIN`。Go 开启时，hook 50 在调用 `Install-GoTool` 之前设置 Go 环境。
  - Go 和 uv 工具安装器的独立运行入口。
  - `check.ps1`、托管 profile 检查、profile 探测路径和 `profile-probe.ps1`。
  - 部署后 profile 的两次处理，分别在加载本地 overlay 之前和之后。
- 部署后的 profile 从旁边一个渲染出来的小数据文件读取开关，放在 `dot_config/oh-my-devenv/powershell/` 下。文件缺失或格式错误都是错误。实现只有在两个文件都保持普通文件、并让 profile 和探测拿到相同的值时，才可以选择其他做法。

### D11. 测试 fixture 渲染 mise 模板

`bootstrap/windows/tests/ci-configuration.ps1` 用 `include "dot_config/mise/config.toml.tmpl" | fromToml` 读取 mise 工具清单。模板条件块会让每个 Windows CI 作业的这次解析失败，因为这次探测在 smoke 和 apply 分支之前运行。改为 `includeTemplate`。

这次探测通过 `--config` 传入的 fixture 文件此时还没写出，所以它看不到 `stacks` key。在调用处给探测传入 fixture 的栈数据，或在探测之前写出 fixture 配置。在每个传入 chezmoi 数据的 fixture 中填入 `stacks.go`：smoke 套件的 `--override-data` 和 `check_config` fixture，以及 Windows fixture 的当前配置。

## 5. 被否决的方案

- **mise `disable_tools`**：只对 mise 隐藏工具。Go 工具安装器、补全、环境和检查都还在，所以开关只完成了一部分。
- **`bootstrap.env` 变量**：Unix 和 Windows 引导脚本读取这个文件。工具栈开关必须送达 chezmoi 模板，因此应放在 chezmoi 数据中。
- **把缺少的 key 当作 `true`**：升级更顺，但已有机器会在不回答这个问题的情况下继续 apply，直到它的配置下次重新生成。D3 说明了这个选择。
- **先做档位**：档位是一组栈的默认值。没有栈，就没有可以组合的东西。
- **关闭时卸载**：见 D6。

## 6. 阶段

1. **Go 栈**：在所有平台上为 Go 实现 D2–D11，包括测试和文档。这个阶段同时验证栈机制。
2. **`node` 和 `python-tools` 栈**：复用阶段 1 的机制。`uv-tools.txt` 把核心的 `pre-commit` 和可选工具混在一起，所以它需要像 `completions.txt` 那样按条目声明归属，不能整个文件跳过。是否为 `python` 开启 mise 原生版本文件，另行决定。
3. **安装档位**：命名的栈默认值和桌面默认值组合。`promptBoolOnce` 会保留已存的答案，所以档位可以为新配置提供初始值，但不能通过普通提问改变已存的值。阶段 3 决定用户如何在已有机器上切换档位。
   - 状态：已推迟。四个栈选项和 `desktopBaseline` 都有默认值，首次 init 时逐个回答并不麻烦。之后可以用 `chezmoi init --prompt` 或编辑 chezmoi 配置中已存的值来修改。在已有机器上切换档位的成本高于它省下的回答。
   - 当用户需要为多台机器设置相同的关闭项，或选项数量增加到逐个回答成为负担时，再重新考虑。届时按实际的机器类型设计档位。
4. **`agents` 栈**：Herdr 和 agent CLI，由厂商官方安装器安装。见第 11 节。状态：已实现。

## 7. 阶段 1 的验证

验证效果，不验证字面。hash 注释里仍可以出现 Go 输入的名字。

- **渲染**：smoke 套件在每个平台分支上，以 `stacks.go` 开启、关闭、缺失和格式错误四种状态渲染每个受影响的模板。关闭时，渲染出的 mise 工具表没有 `go` 和 `golangci-lint`，shell env 文件没有 `GOPATH`、`GOBIN` 和 `GOBIN` 的 `PATH` 条目。缺失和格式错误时以 `chezmoi init` 提示失败。
- **hook 触发**：每个 D5 中的 `run_onchange` hook 在开启和关闭时渲染结果不同。
- **缺少 key**：没有 `stacks.go` 的配置在 `.chezmoiignore` 中以 `chezmoi init` 提示失败，发生在任何仓库 `run_*` 脚本运行之前、任何托管文件写入之前。
- **切换**：一个带持久化状态的一次性 home 依次经历 开启 → 关闭 → 关闭（不变）→ 开启，安装器用桩替代。断言：
  - Go 安装器只在开启时被调用。
  - uv 工具和核心补全在每种状态下都可用。切换时重跑的 hook，其核心操作仍会执行。在不变的关闭状态下重新 apply 时，`run_onchange` 安装器跳过，有效的补全保留。
  - 关闭时，干净的 home 上不会创建 `GOBIN` 目录，已有的 `GOBIN` 二进制文件保留。
  - 关闭时，自有的 Go 补全被清理，即使 Go 命令仍在 `PATH` 上；开启时重新生成。不属于自己的相邻文件保留。
  - 在 Windows 上，关闭时已记录的用户 `Path` 条目及其归属记录保留。
- **检查**：`check.sh` 和 `check.ps1`，无论直接运行还是由 hook 60 运行，在开启和关闭时都通过，缺少 key 时以 `chezmoi init` 提示失败。栈关闭时由 overlay 选择的 Go，仍由通用 mise 检查覆盖。
- **补全契约**：未知的栈名、多余的列和重复项在任何改动之前失败。`list` 在两种状态下都返回自有的 Go 补全。`uninstall.sh` 和 `uninstall.ps1` 在新列下、在 Go 开启或关闭时都能工作。
- **Windows**：Pester 覆盖 profile 数据文件、`Get-ManagedProfilePathEntry` 在 Go 开启和关闭时的行为，以及 profile 探测。PSScriptAnalyzer 仍然通过。
- `pre-commit run --all-files` 和 CI 通过。现有的 CI apply 作业保持栈开启。

## 8. 需要更新的文档

- `docs/01-onboarding.md`：新提问、如何修改，以及关闭后的手动清理。
- `docs/03-maintenance.md`：当时的 `chezmoi update --init` 升级步骤。
- `docs/04-macos-preflight.md`：preflight 要求回答一组固定的提问，并运行每个 Go 工具。加入 Go 提问，并把启用 Go 栈列为覆盖全部工具链栈的签收前提。
- `docs/02-reference.md` 和 README 中列出已安装工具的地方。
- `CHANGELOG.md`：新选项和升级步骤。

## 9. 待定问题

- 已由 `apply-linux-minimal` 解决。该作业在 Ubuntu 上关闭桌面基线和全部工具栈，执行应用、检查、重新应用、卸载和恢复。它通过公开的 prompt 选项初始化，并跳过 Go 构建缓存步骤。

## 10. 阶段 2 设计

阶段 2 新增 `node` 和 `python-tools` 两个栈，沿用阶段 1 的机制。2026-11-29，维护者要求按商定的顺序继续，并同意设计作者提出的以下决策。初稿经过两份设计评审，修订稿经过两份事实核查。设计作者采纳了评审发现，条目中另有说明的除外。

### P1. 键与提示

- 在 `stacks.go` 旁新增 `stacks.node` 和 `stacks.python-tools`。每个键各用一个 `promptBoolOnce`，提示默认值为 `true`。提示文字为 `Install Node.js toolchain stack` 和 `Install Python tools stack`。它们是稳定的 `--promptBool` 键，不含逗号。
- 保留独立的一次性提示和现有的布尔表。以后重新设计提示（例如改成多选提示）时，必须保留这种存储方式。用 chezmoi v2.73.2 做的测试确认，已保存的 `stacks.go = false` 在新增这两个键的 init 之后仍然保留。
- Go 模板不能写 `.stacks.python-tools`，因为名字里有连字符。所有读取都通过 P2 的 partial，它使用 `index`。

### P2. 一个通用 partial 和一份栈清单

- 已知的栈名保存在 `bootstrap/manifests/stacks.txt`，每行一个。模板、Bash 和 PowerShell 都要校验归属名，一份清单可以避免三份副本。清单只放名字。在这个阶段，提示仍在 `.chezmoi.toml.tmpl` 中。栈成员关系留在各自的清单里。一份设计评审提议在 partial 里内联列表。设计作者采纳了另一份评审的建议并保留清单，因为 Bash 和 PowerShell 的清单解析器也需要这些名字。
- 用 `stack-enabled` 替换 `.chezmoitemplates/stack-go`。调用时传入一个 map：`includeTemplate "stack-enabled" (dict "data" . "name" "node")`。遇到未知的名字、缺失的值或非布尔值时它会失败，否则输出 `true` 或 `false`。
- `.chezmoiignore` 遍历 `stacks.txt`，对每个名字调用该 partial。配置缺少任何一个键时，都会像 D3 那样在 hook 和写入之前失败。
- `check.sh` 和 `check.ps1` 用 `execute-template` 探测，它会跳过 `.chezmoiignore`。它们的探测会校验清单里的每个栈，而不只是自己用到的栈。

### P3. 选择传到每个安装器和检查器

hash 变化只会让 hook 被调度，hook 运行的命令仍然需要拿到选择。

- 在 Bash 中以空格分隔的参数传递启用集合，在 PowerShell 中以 `[string[]]$EnabledStacks` 传递。传入的空字符串或空数组表示没有启用相关的栈。省略参数绝不能表示“全部工具”或“只装核心”。
- 只有单独运行的 uv 安装器和直接运行的环境检查器，会在省略参数时从当前 chezmoi 配置解析集合。它们像 `check.sh` 一样，用脚本所在的源码 checkout 探测（`--source`），并另外遵从所选的配置。
- 补全：把 `install-shell-completions.sh` 中单一的 `go` 值，以及 `install-shell-completions.ps1` 和 `Invoke-PowerShellCompletion` 中的 `-Go` 开关，换成启用集合。`install` 和 `check` 必须显式传入集合，与 D4 目前的要求一致。查找可执行文件之前，先按精确成员关系过滤。`list` 不接收集合，不读取任何栈的值，并为卸载器保持不过滤。
- Hook 50 和 55 从选中清单行的归属列生成各安装器的启用栈参数。Windows hook 55 还传入用于设置 Path 的 Go 选择。
- uv 工具：
  - Unix：hook 50 把渲染出的集合传给 `install-uv-tools.sh`。未传入集合参数的单独运行用 `execute-template` 解析集合，并遵从 `--config`。
  - Windows：hook 50 dot-source `install-uv-tools.ps1` 并调用 `Install-UvTool`，所以 `Install-UvTool` 接收 `-EnabledStacks`。脚本入口从自己的源码 checkout 解析省略的集合，并遵从 `-Config`。`Confirm-EcosystemTool` 也接收 `-EnabledStacks`。
  - uv 工具版本不匹配或工具环境异常时，`check.sh` 的修复提示带上当前配置和检查器实际使用的集合，包括显式的空集合。
- 检查器：
  - Unix hook 60 把渲染出的集合传给 `check.sh`。即使 `--override-data` 与已保存的数据不同，hook 50、55 和 60 也从同一份生效数据得到各自的选择。直接运行 `check.sh` 时从配置解析集合。
  - 启用 Go 时，`check.sh` 使用 mise 全局选中的 Go 运行 `go version -m`，验证选中工具的命令路径和模块版本。
  - uv 检查使用选中的条目。`check.sh` 在 `/` 下运行一次 `mise which uv` 来解析 uv。它用 `uv tool dir --bin` 检查可执行文件归属，用一次 `uv tool list` 检查已安装版本，并检查 `uv tool dir` 下各工具环境的解释器。在核对列表时，未固定版本的条目只需出现在列表中。
  - Windows hook 60 把集合传给 `check.ps1`。直接运行时从配置解析。`check.ps1` 先过滤 uv 和补全检查，再构建 profile 探测的预期。
- Go 专用的消费者保留一个从启用集合推导出的 Go 标志：`Update-HookPath`、`Get-ManagedProfilePathEntry`、`Get-ProfileProbePath`、`Confirm-ManagedProfile` 和 `profile-probe.ps1`。

### P4. Node 栈

- 成员：只有 mise 的 `node` 条目。没有核心工具需要 Node：pre-commit 运行 gitleaks 和 shellcheck，也没有 bootstrap 脚本调用 `npm` 或 `npx`。固定版本的 `basedpyright` 声明并使用 `nodejs-wheel-binaries`，所以关闭 Node、开启 Python 工具是有效组合。
- `npmrc` 覆盖层仍归用户所有，不属于这个栈。通用的 mise 检查仍会覆盖由覆盖层选择的 Node，与 D7 一致。
- 切换 Node 会改变 mise 工具表，并让两种平台的 hook 40 重跑。当前的 Go、uv 和补全输入不依赖 Node。两种平台的 hook 55 和 60 每次 apply 都运行。

### P5. Python 工具栈与 uv 清单

- 成员：`uv-tools.txt` 中的 `ruff` 和 `basedpyright`，以及 `ruff` 的补全。`pre-commit`、uv 和 Python 仍属于核心。
- `uv-tools.txt` 采用与 `completions.txt` 相同的可选归属列：`<requirement><TAB><stack>`。没有该列的行属于核心。
- 设计评审后，设计作者在已批准的阶段 2 范围内收窄了第一列的语法。接受工具名或 `name==version`，精确版本使用规范化的字面值。拒绝 extras、URL、marker、版本范围、通配符版本以及条目内的空白。参见[清单语法](../03-maintenance.md#uv-tool-requirements)。
- 解析规则：
  - 跳过纯空白行并去掉以 `#` 开始的注释。先按字面 TAB 拆分其余行，再去除列的首尾空白。
  - 在过滤或安装之前校验每一行。拒绝无效条目、为空或未知的归属、多余的列，以及跨归属重复的工具名。
  - 只把 requirement 传给 uv 和版本提取。
  - 在 Bash 中先确认清单可读，再解析。在使用选中的条目前检查解析器的退出状态。
- 解析器的位置：
  - Unix：新增一个无副作用、供 source 的辅助脚本，例如 `bootstrap/scripts/uv-tools.sh`，负责读取并选择 uv 行。`install-uv-tools.sh` 和 `check.sh` source 它。hook 50 对它做 hash。不要把读取器放进 `install-uv-tools.sh`，因为它在顶层校验参数并执行安装。
  - Windows：解析器留在 `ecosystem.ps1`，`Read-UvToolManifest` 目前就在那里。
  - 不要为此修改 `common.sh` 或 `common.ps1`。每个平台上从 20 起渲染出的 `run_onchange` hook 都对它们做 hash。关闭桌面基线时，Unix hook 22 渲染为空，Windows 则把 hook 22 排除在受管源状态之外。在 v0.6.0 中，Windows hook 55 还将 `common.ps1` 纳入补全指纹。在每台 v0.6.0 机器上，这类修改之后的下一次受支持的完整 apply 会重新运行系统包 hook 20，以及渲染输入发生变化的下游 hook。
- 关闭这个栈后，安装和检查都会跳过这些条目。已安装的工具保留，与 D6 一致。用户用 `uv tool uninstall` 删除它们。补全安装器会清理自有的 `ruff` 补全。

### P6. mise 工具表之外的栈的 hook 触发

切换 `python-tools` 不会改变 mise 工具表。hook 50 通过模板 partial 只对 `uv-tools.txt` 中启用的行做 hash。hook 55 在每次 apply 时选择补全条目。

- 该 partial 在输出选中的行之前校验整个清单，遇到格式错误的行就失败。两份清单共用归属列规则。各自按自己的约定校验第一列和重复键：`uv-tools.txt` 使用 P5 的工具名或精确版本语法，`completions.txt` 要求命令名，并跨所有归属不区分大小写地校验重复键。这样，即使选中的行没有变化，一行格式错误的已关闭条目也会让 apply 停止。
- 在两种平台的 hook 50 中用该 partial 处理 uv 清单输入，在 hook 55 中用它选择补全条目。按 P3 的规则从选中的行生成安装器参数。
- 切换会改变两种平台的 hook 50。hook 55 和 60 在每次 apply 时接收实际生效的栈选择。hook 40 不变。
- 已关闭工具的版本升级不会改变 hook 50 的触发条件，这保持了 D5 的规则。
- 关闭该栈时，hook 55 清理受管的 `ruff` 补全。
- smoke 套件的清单 hash 约定检查要识别新的 partial。

### P7. 升级

> **阶段 2 的历史流程。** 下文的升级和恢复步骤已由[维护指南](../03-maintenance.md#release--rollout)取代。
> 日常更新请运行 `omd update` 或 `chezmoi update`。如果必需的布尔值缺失或无效，先用 `chezmoi edit-config` 修正，再运行 `chezmoi apply`。

- 已有的 v0.6.0 机器需要再运行一次 `chezmoi update --init`。它保留已保存的 `stacks.go`，并询问两个新的提示，默认都是“是”。
- 普通的 `chezmoi update` 拉取源码后会在 `.chezmoiignore` 处停止。在当前配置包含全部三个布尔值之前，`chezmoi managed` 和卸载器也会停止。恢复方法是先运行 `chezmoi init`，再运行 `chezmoi apply`。
- 在 CHANGELOG、维护指南和两份 README 的命令表中写明这一点。

### P8. 测试

- 在每个传入 chezmoi 数据的 fixture 中设置全部三个布尔值。隔离的模板源复制该 partial 和 `stacks.txt`。每个反向 fixture 只删除或破坏一个键，并断言该键的名字。
- 把直接调用者和 stub 调用者迁移到新约定：`run-smoke-tests.sh` 中的 Unix uv 修复测试和 `run_uv_installer`，传入字面 `go` 的补全测试包装，`Phase4.Tests.ps1`、`Phase5.Tests.ps1`，以及 `ci-configuration.ps1` 中的直接调用。为 stub 测试提供显式选择。为单独运行的修复用例提供一次性配置。从 fixture 数据和清单推导全栈预期。
- 覆盖只切换 Python 工具、保持 Go 和 Node 不变的转换：干净关闭、开启、关闭、关闭不变、再次开启。记录选中的 uv requirement、hook 40 的调用和自有的 `ruff` 补全。在每个状态下检查核心的 `pre-commit`，关闭后保留的二进制文件、干净的直接检查，以及未被改动的相邻文件。单独测试 Node 的切换。
- 覆盖已关闭工具的有效版本升级之后、关闭状态不变的 apply：没有额外的变更触发 hook 运行，字节未变化的补全文件不被改动。
- 分别覆盖一行格式错误的已关闭 uv 条目和一行格式错误的已关闭补全条目。每种情况都会让 apply 失败。
- 覆盖 `--override-data` 选择与已保存选择不同的 apply，并断言安装和检查一致。
- 用与所传空集合不同的已保存数据，覆盖全关选择。
- 用只开 Go、只开 Python 工具、两者都开、两者都关四种情况覆盖补全安装器，且 `ruff` 仍在 `PATH` 上。
- 用“第一行有效、后面一行是无效的已关闭条目”覆盖 uv 解析器，并断言没有任何安装或重建。
- 覆盖文档中的 uv 修复命令：Python 工具分别开启和关闭，已保存选择与实际选择不同，以及从不同于默认 chezmoi 源的 checkout 运行。
- 把新的 uv 辅助脚本加入单独检查器 fixture 的脚本副本。让现有的 uv 清单 smoke 探测改走共享读取器。
- 在升级测试中包含一个 `stacks.go = false` 的 v0.6.0 配置。

### P9. 需要更新的文档

- `docs/01-onboarding.md`：提示、核心与可选 uv 工具，以及用 `uv tool uninstall` 和 `mise uninstall node` 清理。
- `docs/03-maintenance.md`：升级步骤、三个键的恢复（包括 `chezmoi managed` 和卸载器），以及 uv 修复命令。
- `docs/04-macos-preflight.md`：提示的数量、全栈验收时三个栈全部开启，以及清单示例中共享的 uv 行读取器。
- `docs/02-reference.md`：工具清单。
- `README.md`、`README.zh.md`：首次运行的提示说明、工具清单和升级命令。
- `bootstrap/manifests/shell/completions.txt`：约定注释目前写的是 Go 是唯一的归属。改为指向 `stacks.txt`。
- `bootstrap/scripts/ci-apply.sh`、`docs/assets/demo/Dockerfile`：全栈的回答。
- `CHANGELOG.md`：新选项、升级步骤、清单新列和 hook 重跑。
- `docs/design/03-optional-stacks.zh.md`：评审后同步本节。阶段状态变化时，更新两个文件的状态行。

### P10. 范围之外

- mise 对 `python` 的惯用版本文件设置不属于阶段 2。设计作者提议把它作为单独的 PR。维护者于 2026-11-29 表示，其 uv 项目按各自需要使用不同的 Python 版本。设计作者在 PR #96 中实现了它。
- 安装档位留在阶段 3。独立保存的布尔值让阶段 3 可以提供首次 init 的默认值。

## 11. agents 栈设计

`agents` 栈安装编码 agent 和 Herdr 终端运行时。在受支持的桌面上，同时开启桌面基线即可安装 Herdr 图形界面。服务器和工作站使用同一个栈提示。

### 决策与归属

| 2026-12-05 的决策者 | 决策 |
| --- | --- |
| 维护者 | 用 `herdr-core` 和 `herdr-app` 替换 Herdr TUI，使同事完成安装后即可使用多个 agent。核心要求开启 `agents`，图形界面要求同时开启 `agents` 和 `desktopBaseline`。Ghostty 继续归桌面基线管理。Windows ARM64 跳过两项 Herdr 工具，Intel Mac 仅跳过图形界面。两种架构都要说明跳过原因。 |
| 维护者批准范围内的委托实施决定 | 在 `feat/migrate-herdr-gui` 分支的独立工作树中实施。由 hook 51 调用 `releases.herdr.dev` 的官方安装器。由操作员手动清理 TUI，在 CHANGELOG 中记录步骤。将设计与代码评审和文档事实核查分开安排，使其独立于起草和实施。 |

#### v0.9.0 历史决策（2026-11-30）

| 决策 | 说明 |
| --- | --- |
| 纳管 Herdr 和维护者的 agent CLI | 维护者经常使用 Herdr，因此提议纳管它，并询问能否同时安装自己的 agent CLI。设计作者提议把两者放进一个栈。维护者选定了成员。 |
| 成员 | 维护者选定 Herdr（TUI）、Codex CLI（`codex`）、Claude Code（`claude`）和 Antigravity CLI（`agy`）。v0.9.0 的清单排除了第四个 agent CLI 和 Herdr 图形界面。 |
| 原默认值 | 维护者选择默认安装全套，不做按工具的选择。维护者于 2026-12-24 改为显式开启整个栈。 |
| 平台 | 维护者要求支持原生 Windows，并在 Windows、Linux 和 macOS 上使用 Herdr。 |
| 安装路线 | 设计作者最初拟用 mise 安装 `latest` 版本。维护者选择 `latest` 加按需升级，随后表示更倾向官方安装器。第 1 轮评审之后（见 B13），设计作者建议四个工具都用官方安装器，维护者选定了这条路线。按需升级的选择不再适用，见 B6。 |

设计作者在上述范围内做出 v0.9.0 的其余决策，包括 B13 中被否决的路线，以及测试和文档的范围。第 1、2 轮各有两份针对同一范围的评审，第 3 轮有两份事实核查。设计作者采纳了第 2 轮的发现。对于 v0.9.0 的修复提示，设计作者选择通用检查 fixture，省略了保存选项为关且渲染选项为开的单独用例。

### B1. 栈与提示

- [栈清单](../../bootstrap/manifests/stacks.txt) 定义 `Install AI agent CLI stack` 提示。[初始化模板](../../.chezmoi.toml.tmpl) 使用 `promptBoolOnce` 保存 `stacks.agents`。交互式 init 和所有[引导预设](../../bootstrap/manifests/presets.tsv)都将此栈默认设为 `false`。重新初始化时保留已保存的选项，除非操作者使用 `--prompt`。Ghostty、字体和各平台桌面软件包由 hook 22 安装，独立于 `agents` 选项。
- 第 3 节包含可以在单台机器上整体关闭的工具链和工具集。
- 这个栈拥有一份清单、每个平台一个安装 helper、独立的 hook 51，以及一项检查。它不拥有 mise 条目、uv 工具、补全、环境变量或 `PATH` 条目。

### B2. 清单

- [agent 清单](../../bootstrap/manifests/ecosystem/agent-clis.txt) 定义成员、安装顺序、两个安装器 URL 和适用范围。每行恰好四列，用 TAB 分隔。依次填写可移植命令名、Unix HTTPS 安装器 URL、Windows HTTPS 安装器 URL，以及 `always` 或 `desktop`。两种平台的读取器都在查找或安装前校验全部行，包括未选中的行。读取器拒绝重复的命令名，比较时忽略大小写。读取器忽略空行和注释。
- 开启 agents 后，`always` 行适用于受支持的架构。Windows 的 `desktop` 行还要求开启 `desktopBaseline`。Unix 的 `desktop` 行要求同时开启 `desktopBaseline` 且通过[桌面平台判定](../../.chezmoitemplates/desktop-platform-supported)。该判定支持 macOS。在 WSL 之外，它也支持由平台规则选用 pacman 的 Arch 系发行版，以及 Ubuntu 26.04 及以上版本。图形会话影响 Linux 首次提示的默认值，后续 apply 使用已保存的选项。
- 清单中 `herdr-core`（`always`）排在 `herdr-app`（`desktop`）之前。两种平台的 GUI 安装器都可能尝试安装缺失的核心。Hook 51 确认核心启动器可用后才处理 GUI 行。
- 每个平台一个读取器，同时服务安装器、直接检查和 hook 检查。
- 测试使用 fixture 清单，不复制这些行（`AGENTS.md`，设计原则）。

### B3. 安装：只在命令缺失时运行官方安装器

开启 agents 后，hook 51 向平台 helper 传入清单路径和实际生效的桌面布尔值。未选中的桌面行不输出信息。对于已选中的行，helper 先判断架构，再查找启动器。原生 Windows ARM64 跳过两项 Herdr 工具，即使 shell 在模拟模式下运行。Intel Mac 只跳过 `herdr-app`。Apple Silicon 上的 x86_64 进程只要 `hw.optional.arm64` 或 `sysctl.proc_translated` 返回 `1`，仍可安装 GUI。安装和检查分别输出 `Agent CLI <name>: skipped (unsupported architecture: <reason>).`。原因取值为 `Windows ARM64` 或 `macOS Intel x86_64`。

对每个符合条件的行执行以下步骤。

1. 按 B5 的共享查找规则解析命令。Windows 先刷新 `Path`。刷新合并受管条目、进程和机器路径，以及持久化的用户路径。fixture 从重定向的注册表项读取用户路径。Hook 51 按生效的 Go 选项预置受管条目。找到符合条件的启动器后，跳过该行。
2. 把安装器下载到一个唯一的临时文件，Windows 上使用 `.ps1` 扩展名。不要通过管道交给 shell。成功和失败时都删除这个文件。
3. 以非交互方式运行：Unix 上用 `bash <file>`，Windows 上用 `pwsh -NoProfile -File <file>`。重定向 stdin 并关闭它。Windows 的运行器需要自己启动进程，因为 `Invoke-NativeCommand`（`bootstrap/windows/common.ps1`）只重定向 stdout 和 stderr。只在安装器子进程中设置 `CODEX_NON_INTERACTIVE=1`，Codex 安装器会因此拒绝它们的提示。在 Windows 上，如果 Codex 安装器需要确认才能替换旧的 standalone bin 目录，它会失败。
   保留有效的执行策略。在 `AllSigned` 下，apply 可能在 helper 启动之前就失败，因为仓库的 hook 没有签名。如果 helper 已经启动而 PowerShell 拒绝了某个厂商脚本，第 4 步会让 hook 失败。在设计期间采集到的安装脚本中，只有 Codex 安装器带签名块。在 `RemoteSigned` 下，下载文件上的 Internet 区域标记可能触发签名要求。入门指南已经写明：策略拦截 hook 或安装器时，停下并联系设备管理员。
4. 下载出错或退出码非零时，让 hook 失败。
5. 再次解析命令。在 Windows 上，先再运行一次同一个 agent `Path` 刷新。命令仍然缺失时失败。

按成员的例外写在 helper 里，不写进清单：

- **Unix 上的 `agy`。** 复制新文件之后，包装脚本会运行 `agy install` 并忽略它的错误。在 macOS 上，这个原生设置即使在 `~/.local/bin` 已经位于 `PATH` 时，也向 `.bashrc`、`.bash_profile`、`.profile`、`.zshrc` 和 `.zprofile` 追加了一行 `PATH` export，并删除了一个匹配的 alias。这五个文件都由 chezmoi 管理。包装脚本只接受 `--dir` 和 `--help`，所以无法转发 `--skip-path` 或 `--skip-aliases`。运行时使用一个一次性的 `HOME`，取消 `ZDOTDIR` 和 `XDG_CONFIG_HOME` 或让它们指向这个 home，并把 `--dir` 设为真实 home 的 `.local/bin` 绝对路径。一次安装器验证使用一次性的设置 home 和单独的 fixture 目标目录运行了未修改的包装脚本：五个预置的配置文件字节不变，装好的 `agy` 能运行。该报告没有记录 `ZDOTDIR` 或 `XDG_CONFIG_HOME`。另一项验证在一次性 home 中用已有的二进制运行了 `agy install --dir`：没有配置文件被修改。
  如果目标位置已经存在一个普通文件，包装脚本会在设置之前以 0 退出。如果该文件不能解析为命令，第 5 步仍然失败。
- **Windows 上的 `agy`。** 如果 `%LOCALAPPDATA%\agy\bin` 中已经有 `agy.exe`，包装脚本会在 `agy.exe install` 运行之前返回成功。复制新文件之后，它会运行 `agy.exe install` 来注册用户 `Path`，即使这一步失败也返回成功。helper 传入 `--skip-aliases`，保留用户的 alias，并允许安装器设置 Path。两种情况下，只要刷新后的查找无法解析 `agy`，第 5 步就失败，错误信息附上 Google 的 Windows `Path` 修复说明链接。

理由：

- 跳过已有命令，能让用户现有的副本（不论由哪个安装器安装）保持不变。
- 已采集的 Herdr 安装器使用发布元数据中的 SHA-256 校验下载的归档文件。Codex 和 Claude 包装脚本使用 SHA-256，Antigravity 包装脚本使用 SHA-512。相同 URL 上的安装脚本可能随时间更新。
- 安装器不锁版本。每次首次安装都拿到厂商选定的版本。

### B4. hook 触发

- agents 开启时，hook 51 对 agent 清单和对应平台的 helper 计算 hash。栈关闭时，hook 渲染为空。
- 非空的 hook 51 渲染与上次成功的结果不同时，chezmoi 会运行它。如果脚本运行失败，下次 apply 仍会尝试执行同一个渲染结果。关闭再开启时，如果输入相同，可以复用之前的成功状态。
- 当前清单中，hook 40、50、55 都没有 agents 输入。Hook 50 和 55 使用按 P3 生成的选择。Windows hook 55 仍在每次 apply 时运行。
- 两种平台的 hook 60 每次 apply 都运行，并接收完整的生效栈选择。agents 开启时，检查器读取 agent 清单，并为缺失的启动器给出修复命令。
- 厂商发布新版本时，渲染输入保持不变。
- 开启 agents 后，切换 `desktopBaseline` 会改变 hook 51 的渲染结果。在 Unix 上，即使平台判定让实际参数保持 false，渲染结果仍记录用户请求的选项。Windows 在调用中显式传入开关值。迁移引起的重跑见 B10。

### B5. 查找与检查

- 查找：每个平台一个函数，把清单中的命令解析为启动器路径。安装器、`check.sh` 和 `check.ps1` 都使用它。
  - Unix：在 hook 或检查器的 `PATH` 上解析一个可执行文件。shell 函数、alias 和内建命令不算；单独用 `command -v` 可能返回函数名。
  - Windows：`Get-Command -CommandType Application`，它包括 `PATHEXT` 覆盖的 `.exe` 和 `.cmd` 启动器。PowerShell 脚本 shim 不算。只有在解析不到符合条件的启动器时，helper 才运行厂商安装器。这种只查应用程序的查找，可能与普通的 PowerShell 命令解析不同；profile 探测先用普通解析，再检查类型。
- 查找在 hook 或检查器的环境中运行。Unix hook 的 `PATH` 把 `~/.local/bin` 放在最前。受管的 Bash 和 Zsh 默认把 mise shims 放在最前，overlay 可以改变顺序。所以交互式 shell 可能选到另一个副本。B12 检查一个新开的受管 shell。
- 两个检查器使用与安装相同的选行规则。每个符合条件的命令必须能按清单中的名称解析，且解析到的启动器运行 `--version` 后必须以 0 退出。即使其他程序占用了短名称 `hc`，检查器也使用 `herdr-core` 查找核心。
- 启动器缺失时，检查失败。修复提示对两个路径做 shell 转义，并带上实际生效的桌面选项。Unix 调用形式为 `bash <helper> <manifest> <true|false>`。Windows 使用 `& '<helper>' -ManifestPath '<manifest>' -IncludeDesktop:$true`，关闭桌面选项时使用 `-IncludeDesktop:$false`。
- 命令存在但 `--version` 失败，同样让检查失败。信息中显示解析到的路径和退出码。重跑 helper 修不好它，因为 helper 会跳过已存在的命令。用户用该副本自己的安装器修复它。

### B6. 更新归厂商负责

- 对于符合条件且已在 PATH 中的启动器，hook 51 跳过安装。更新由厂商或管理该副本的包管理器负责。
- 2026-11-30 有文档记载的官方安装行为：
  - `claude`：原生安装默认在后台更新，除非关闭。默认频道（`autoUpdatesChannel`）是 `latest`。Windows 安装器会显式传入一个频道，可能覆盖用户已有的设置。
  - `agy`：在后台更新。`AGY_CLI_DISABLE_AUTO_UPDATE=true` 可以关闭。
  - `codex`：standalone 的 `latest` 安装会在 Codex home（默认 `~/.codex`）下的 `packages/standalone` 中写入 `auto-update-version`。指定版本的安装会删除它。
- 通过官方安装器独立安装核心后，可用 `herdr-core update` 更新。GUI 发布版在后台检查更新。GUI 也可以提示用户安装或更新其所需的核心。
- 来自其他安装器（例如 Homebrew 或 npm）的副本，保持那个安装器的更新行为。
- 仓库不设更新策略。厂商安装器可能写入自己的频道或标记状态。各台机器可以运行不同的版本。
- 在人类可读模式下，`omd check` 会显示符合条件的启动器成功运行 `--version` 时的标准输出。JSON 报告给出每项检查的状态和详情，不包含版本号。

### B7. 命令之外的副作用

Unix：

- Unix hook 的 `PATH` 包含 `~/.local/bin`。`HC_INSTALL_DIR` 可以覆盖核心启动器目录。GUI 安装器单独在 `~/.local/bin` 创建 `herdr-app` 链接。B3 为 `agy` 显式设置目标目录。
- `codex` 把各版本保存在 Codex home 下；在 macOS 上，如果版本中包含 `codex-code-mode-host`，还会链接它。只有在它的安装目录不在 `PATH` 上，或检测到其他包管理器的副本时，它才会编辑 shell 配置文件。B3 只在查找不到 `codex` 时运行它。
- `claude` 把二进制装在 `~/.local/share/claude` 下，并写入 `~/.claude.json` 和 `~/.claude` 下的目录。在一个干净的一次性 home 中，它没有改动五个 shell 配置文件。
- `claude install` 还会迁移旧版安装。在 macOS 安装器 fixture 中，它删除了预置的 `~/.claude/local`，删除了匹配的绝对路径 shell alias，并调用了 `npm uninstall -g @anthropic-ai/claude-code`。含字面 `~` 的 alias 保留了下来。对 Windows 二进制的静态检查也发现了 npm 和 alias 清理。当这样的副本存在、但 `claude` 解析不到时，就可能发生这种迁移。设计作者选择在入门指南中说明这个厂商迁移，不在 helper 中检测。
- 核心安装器提供 `herdr-core`，并在短名称可用时创建 `hc` 链接。macOS 的用户级安装可以使用已签名的核心应用包。GUI 安装器在 macOS 上将 `Herdr.app` 安装到 `~/Applications`。在 Linux 上，它安装到 `${XDG_DATA_HOME:-$HOME/.local/share}/herdr-app` 并添加桌面启动项和图标。如果 PATH 中缺少启动器，厂商安装器可能替换目标位置已有的 GUI。

Windows：

| 成员 | 默认安装位置 | 用户 `Path` |
| --- | --- | --- |
| `codex` | 各版本位于 `%USERPROFILE%\.codex\packages\standalone`；junction 位于 `%LOCALAPPDATA%\Programs\OpenAI\Codex\bin` | junction 目录缺失时，或需要把它排在检测到的冲突副本之前时，将其加到最前 |
| `claude` | `%USERPROFILE%\.local\bin\claude.exe` 和一个版本仓库 | 不变；hook 15 已经加入 `%USERPROFILE%\.local\bin` |
| `agy` | `%LOCALAPPDATA%\agy\bin\agy.exe` | 复制新文件后，`agy.exe install` 尝试加入该目录。B11 验证新会话能找到启动器。 |
| `herdr-core` | `%LOCALAPPDATA%\Programs\herdr-core`，可用 `HC_INSTALL_DIR` 覆盖。包括可执行文件和 ConPTY。 | 按需加入安装目录。 |
| `herdr-app` | `%LOCALAPPDATA%\Programs\herdr-app`，并创建用户开始菜单快捷方式。重新安装时可能替换应用目录。 | 按需加入应用目录。 |

- 默认情况下，`claude.ps1` 把 `latest` 传给 `claude install`。原生安装器会保存这个频道，可能覆盖用户已有的设置。
- Hook 15 记录受管条目。`uninstall.ps1` 只删除记录过的条目，厂商专用目录继续保留在用户 `Path` 中。如果 hook 15 记录了 `%USERPROFILE%\.local\bin`，卸载时会删除一个完全匹配的条目。该目录下的 `claude.exe` 保留在磁盘上，仍需有其他条目才能被找到。

### B8. 关闭这个栈

关闭 `agents` 会停止安装和检查整个清单。保持 agents 开启并关闭 `desktopBaseline` 只会停止安装和检查桌面行。已装的副本和数据保留。[入门指南](../01-onboarding.md#ai-agent-cli-stack) 说明手动卸载前如何确认启动器归哪个安装器管理。

### B9. 范围之外

- 登录。入门指南列出 `codex`、`claude` 和 `agy` 首次运行时的登录方式。Herdr 不需要账号。
- agent 配置、Herdr 设置和用户工作树。
- 由 `uninstall.sh` 或 `uninstall.ps1` 卸载成员。仓库不拥有厂商的安装。

### B10. 升级

迁移到核心和 GUI 沿用已有的提示键。已保存有效选项的机器可直接运行 `chezmoi update`，无需重新初始化。配置不变时，Unix 机器不会重跑 hook 10–50；在由变更触发的 Unix hook 中，此次迁移只会在 `stacks.agents = true` 时重新运行 hook 51。在 Windows 上，更新 `bootstrap/windows/common.ps1` 会重跑由变更触发的 hook 20、30、40 和 50；开启 `desktopBaseline = true` 时还会重跑 hook 22，开启 `stacks.agents = true` 时还会重跑 hook 51。这些 hook 成功后，输入相同的后续 apply 会跳过它们。每次 apply 都执行的 hook 仍按原有频率运行。[CHANGELOG](../../CHANGELOG.md#manual-removal-of-the-legacy-herdr-tui) 列出了由操作员执行的 TUI 清理步骤。

### B11. Windows 执行验收

两个 Windows apply job 都开启桌面基线。开启 agents 时，每个符合条件的行都必须通过 hook 60 检查和新 profile 中的 `--version` 探测。任务校验 PowerShell profile 的字节，记录持久化的用户 `Path`，并验证无改动时的重新 apply。任务还验证卸载后记录的启动器文件和非受管 Path 条目仍然保留。Windows x64 不允许跳过任何架构。Windows ARM64 要求 hook 51 和 hook 60 对每个因架构跳过的行都给出确切的 `Windows ARM64` 提示。排除的行不参与版本探测或冷安装。

对于已经预装且符合条件的启动器，fixture 在一次性账号中屏蔽目标在机器 `Path` 上的目录，并确认目标不存在。fixture 创建开始菜单的 `Programs` 目录。只有冷安装 `herdr-app` 且无法找到核心时，才需要预装依赖。先安装符合条件的 `herdr-core` 行，刷新屏蔽后的 `Path`，确认能找到核心，再确认 GUI 仍然缺失。安装目标后再次刷新 `Path`。其他 agent 行各自独立。

#### v0.9.0 历史托管 CI 结果（PR #105，TUI）

- 两次运行的六个 apply job 均通过。在 Ubuntu host、Ubuntu desktop、Arch、macOS、Windows x64 和 Windows ARM64 上，hook 51 均未找到四个启动器，并运行了对应的厂商安装器。[运行 46399223927（`34372fa`）](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46399223927)、[运行 46402099820（`f663d23`）](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820)。
- 每个 runner 都在新开的 shell 中运行 `--version`，报告了 Codex CLI 0.172.0、Claude Code 2.1.332、Antigravity CLI 1.5.20 和 Herdr 0.9.5。
- 两种 Windows 架构均记录了安装后的用户 `Path`，并确认 PowerShell profile 状态得到保留。Herdr 的 x64 二进制文件通过模拟在 Windows ARM64 上报告了版本。[Windows x64 job](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820/job/141790970395)、[Windows ARM64 job](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820/job/141790970369)。
- 另一项验证在 macOS ARM64 fixture 的空 home 下，按绝对路径运行了上述四个版本。stdin 为 EOF，未分配 TTY，网络访问被禁用。四项版本探测均以 0 退出。

### B12. CI

- smoke 测试使用 stub 安装器和模拟的选项、架构组合。Windows fixture 将用户 `Path` 写入重定向到专用注册表项。
- [CI 分类脚本](../../bootstrap/scripts/ci-needs-agents.sh) 为改动相关输入的 PR 启用 agent 验收，包括 hook 22、桌面清单及其 Unix 软件包安装器。每周和手动触发的完整 apply 都开启 agents。其他 PR 和向 `main` 的推送在完整 apply 时关闭 agents。
- 两个平台的验收脚本均从清单读取行，分别核对安装和检查阶段的日志。开启桌面的 job 拒绝 `desktop-off` 结果。Ubuntu 主机 job 关闭桌面。Linux、原生 Apple Silicon 和 Windows x64 runner 拒绝任何架构跳过。对允许跳过的行，两项 hook 都必须记录提示，且该行不能有成功的版本探测。Windows 冷安装要求见 B11。
- 符合条件的行必须有安装成功或启动器已存在的证据，且须通过检查器。新开的受管 shell 记录版本、解析到的启动器路径、runner 架构，以及启动器的文件类型或架构。Unix 在探测前移除继承的受管路径，包括 `HC_INSTALL_DIR` 和指向同一目录的其他路径。对于预装且符合条件的 Unix 启动器，该 runner 上的冷安装仍待验证。

### B13. v0.9.0 历史上被否决的方案：用 aqua 后端的 mise

第 1 轮草稿把成员作为 mise 条目、版本写 `latest`。评审发现：

- Windows 的 `check.ps1` 把每个生效的受管 mise 键传给 `mise which`（`bootstrap/windows/mise.ps1`），Windows smoke stub 还把原始键当作文件名。在 macOS 上用 mise 2026.10.12 测试，`mise which aqua:herdrdev/herdr` 失败，而 `mise which herdr` 成功。
- 在一个冷的离线 fixture 中把 Herdr 写成 `latest`，mise 2026.10.12 的 `mise ls --current --missing --no-header` 返回 0、stdout 为空，stderr 中有警告。直接检查可能漏掉这个未解析的工具。首次 `mise install` 会明确失败。
- 更新行为因成员和目录布局而异。在测试的 macOS aqua 布局中，`agy update` 替换了 mise 版本目录中的可执行文件，`codex update` 以 "Could not detect the Codex installation method" 失败。`herdr update` 针对 mise 安装的保护没有识别测试的 aqua 路径，它的源码检查也排除了 Windows 的 `herdr.exe`。测试的 `claude` 副本在标准路径上识别出 mise，并把更新交给它；自定义的安装根目录可能逃过它基于路径的检测。

每个问题都有绕过办法，但合起来等于和每个厂商的设计对着干。设计作者还否决了 Homebrew、WinGet 和 npm 作为统一路线，因为它们都无法在三类平台上覆盖全部四个工具。Anthropic 的 README 把通过 npm 安装标为已废弃。

### v0.9.0 历史测试计划

- 在每个传入 chezmoi 数据的 fixture 中预置 `stacks.agents`。反例 fixture 仍然只在一个键上无效。已知位置：
  - `bootstrap/scripts/run-smoke-tests.sh`：普通选择、显式的全关覆盖、检查器和修复数据，以及桌面、备份和卸载配置。
  - `bootstrap/scripts/ci-apply.sh`。
  - `bootstrap/windows/tests/ci-configuration.ps1`：fixture 配置及其单独的全开分析器渲染。
  - `docs/assets/demo/Dockerfile`：设为 `false`，让演示录像不变。
- 把 `bootstrap/scripts/run-smoke-tests.sh` 中写死的栈循环换成读取 `stacks.txt`，与 `ci-configuration.ps1` 已有的做法相同。
- 把 agent helper 和一份 fixture 清单加入那些复制 helper 列表或为 hook 51 子进程打 stub 的 smoke fixture：phase source、栈切换 source，以及独立的检查器 fixture。检查器 fixture 创建在 `--version` 时退出码为 0 的 stub 命令。
- init 与升级：默认值，以及用确切提示文字无人值守地显式回答 `false`。保留 v0.6.0 的用例。新增一份 v0.7.0 配置（v0.8.0 没有新增栈的键），包含三个旧布尔值（含已存的 `false`），没有 `agents` 键。断言 guard 报出 `stacks.agents`，重新 init 保留三个选择，恢复后 `managed` 正常。
- 清单解析器：多一列、重复命令（不区分大小写）、非 `https` URL、无效命令名，都在任何安装之前失败。
- 安装 helper，使用 stub 下载器和 stub 安装器：已存在的命令跳过安装器；缺失的命令只运行一次安装器；退出码非零时失败；安装器以 0 退出但命令仍缺失时失败；后面某行失败时，前面已装好的行保持不变；stdin 已关闭；`CODEX_NON_INTERACTIVE=1` 只传给子进程；临时文件在成功和失败时都被删除。
- Unix 上的 `agy`：预置五个配置文件和一个用户 alias，首次 apply 时取消 `XDG_CONFIG_HOME` 或设为 `$HOME/.config`，因为 hook 00 会拒绝其他值。使用一个会改动 `HOME` 下配置文件的 stub `agy` 安装器，在首次 apply 之后立即比较字节。在 helper 边界单独测试非默认的 `ZDOTDIR` 和 `XDG_CONFIG_HOME`，确认调用者的配置文件和 config 文件字节不变。
- Unix 查找：与成员同名的 shell 函数不算已安装。
- 栈开启时，修改 agent 清单或 helper 会改变两种平台的 hook 51。开启 Go 时修改 Go 清单。在另一个用例中，修改一条已选中的 uv 工具条目。验证每项修改只会改变 hook 50 和 55。Hook 60 每次 apply 都运行。栈开启时，`--version` 失败会让 apply 失败。
- 其他栈保持不变时的切换：关、开、无改动的开、关。断言第一次开启时安装，关闭时保留启动器，且 hook 40、50、55 保持不变。用 Pester 比较 Windows 渲染，并用 stub 安装器运行 Unix apply 切换。
- 检查：每个命令都能解析且 `--version` 退出码为 0 时通过；命令缺失时失败并给出修复提示；副本损坏时失败并显示其路径和退出码；Windows 的 `.cmd` 启动器算数，PowerShell 脚本 shim 不算；栈关闭时忽略清单。
- Windows smoke：stub 安装器写入重定向的注册表。断言只存在于 fixture 注册表中的条目在 agent `Path` 刷新之后可见，并且一个不属于仓库的 `Path` 条目在卸载后保留。

### v0.9.0 历史文档计划

- `docs/01-onboarding.md`：提示；`codex`、`claude` 和 `agy` 的登录；如何找到某个副本的归属；厂商卸载链接；Claude 的旧版迁移；关闭后的清理。
- `docs/03-maintenance.md`：升级步骤与恢复；Windows 卸载对 `%USERPROFILE%\.local\bin` 的影响（B7）；依赖策略。写明 agent CLI 不锁版本、由厂商更新，并让基线刷新流程指向这条规则。
- `.agents/skills/refresh-devenv-baseline/SKILL.md`：遵循上述维护规则。
- `CONTRIBUTING.md`：把 `agent-clis.txt` 及其消费者加入清单契约。
- `docs/02-reference.md`、`README.md`、`README.zh.md`：工具清单、提示和升级命令。
- `docs/04-macos-preflight.md`：提示数量和全栈回答。
- `docs/design/README.md` 和两份设计文档的状态行。
- `CHANGELOG.md`：新选项、hook 51 和 60 的变化、上线时的重跑，以及升级步骤。
- `docs/design/03-optional-stacks.zh.md`：评审后同步本节。

## 2026-12-03 栈清单决策

设计作者在维护者批准的 PR B 范围内决定将栈的提示文字移入
`bootstrap/manifests/stacks.txt`。按照 P2，init 从这份清单读取栈名和提示文字。
