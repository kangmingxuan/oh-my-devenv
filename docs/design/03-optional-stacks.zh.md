# 技术设计：可选工具链栈

状态：已接受。阶段 1（Go 栈）已在 v0.6.0 发布。阶段 2（第 10 节）已在 v0.7.0 发布。阶段 3 已推迟，见第 6 节。

## 决策与归属

用户于 2026-11-29 的提议和反馈：

| 决策 | 说明 |
| --- | --- |
| 让用户跳过不需要的语言工具链 | 由用户提出，以 Go 为例。 |
| 小步交付 | 先做 Go，再做其他栈，最后做安装档位。 |
| Python 和 uv 属于核心 | 用户表示 Python 和 uv 可以归入核心。设计将两者归入核心。 |
| 阶段 1 计划 | Claude 提议为 Go 提供一个默认开启的开关，关闭时不卸载。用户表示对该阶段 1 计划没有异议。 |
| 阶段 2 计划 | Claude 向用户总结了第 10 节的决策。用户表示同意。 |
| 推迟阶段 3 | Claude 建议在出现具体需求之前推迟安装档位。用户表示同意。 |

其余决策（D2–D11 和第 5 节）由 Claude 在上述范围内做出。此前经过 Codex `gpt-6-astra`、Codex `gpt-6.2-astra` 和 agy Gemini 4 Neon 的设计评审。

## 1. 问题

基线在每个受支持的平台上声明同一套运行时和生态工具，没有语言工具链的开关。一个从不写 Go 的用户仍会得到 Go、`golangci-lint`、`gopls` 和 `dlv`，以及 `golangci-lint` 和 `dlv` 的补全。托管的 shell 环境还会设置 `GOPATH` 和 `GOBIN`，并把 `GOBIN` 加入 `PATH`。

本地 mise 设置（例如 `disable_tools`）可以把一个工具移出 mise 的有效清单。它管不到独立的 Go 工具安装器、环境设置和补全，所以不是工具链开关（见第 5 节）。

## 2. 目标与非目标

目标：

- 让每台机器把一个语言工具链作为整体关闭。
- 默认保持完整安装。已有机器运行一次 `chezmoi init` 后保持完整安装（见 D3）。
- 配置文件和清单仍是唯一的事实来源。
- 用同一个模型覆盖 macOS、Ubuntu/Debian、Arch Linux 和原生 Windows。

非目标：

- 单个工具的开关。
- 用户关闭栈时卸载这个栈。
- `minimal`、`dev` 等安装档位。阶段 3 在栈的基础上设计它们。
- 改变由哪个 Python 管理 uv 工具。Python 留在核心层。

## 3. 术语

- **核心**：始终安装。核心包括 shell 设置、Git、mise、Python、uv 和 `pre-commit`。本仓库自己的工作流需要 `pre-commit`，所以它属于核心。
- **栈**：一个机器可以整体关闭的语言工具链。栈拥有它的基线 mise 条目、生态工具、补全、环境变量、`PATH` 条目和检查。
- **桌面基线**：现有的持久化选项 `desktopBaseline`。它的默认值随平台而定。本设计不改变它。

计划中的栈：

| 栈 | 成员 | 阶段 |
| --- | --- | --- |
| `go` | mise 的 `go` 和 `golangci-lint`；`go-tools.txt`（`gopls`、`dlv`）；`golangci-lint` 和 `dlv` 的补全；`GOPATH`、`GOBIN`、`GOBIN` 目录和 `GOBIN` 的 `PATH` 条目；以及它们的检查 | 1 |
| `node` | mise 的 `node` | 2 |
| `python-tools` | `uv-tools.txt` 中的 `ruff` 和 `basedpyright`，以及 `ruff` 的补全 | 2 |

## 4. 决策

### D1. 单位是栈

一个开关覆盖整个工具链。单个工具的开关会成倍增加提问、测试状态和契约面，目前没有具体需求。想要 Go 但不要 `dlv` 的用户，仍可以通过现有 overlay 增加或固定工具。

### D2. 数据模型：`[data.stacks]`

在 chezmoi 配置的 `[data.stacks]` 下为每个栈存一个布尔值：

```toml
[data.stacks]
    go = true
```

`.chezmoi.toml.tmpl` 用 `promptBoolOnce . "stacks.go" ...` 询问一次，提问默认值为 `true`。用 chezmoi v2.73.2 测试确认：这个带点的路径会保留已存的 `true` 或 `false`。已存的值优先于 `--promptBool` 给出的答案，除非 `--prompt` 强制重新询问 once 类提问。

chezmoi 也有 `promptMultichoiceOnce`。阶段 1 只有一个栈，所以 yes/no 提问最直接，每个栈一个布尔值也让各个值互相独立。阶段 2 再考虑提问的形式。

用户可以用以下方式之一修改选择：

- 运行 `chezmoi init --prompt` 并重新回答。
- 编辑 chezmoi 配置文件中的 `stacks.go`，然后 apply。

无人值守的首次 init，传入 `--promptBool '<提问文本>=false'`，并同时给出其他提问的答案。提问文本是这个接口的一部分，发布后保持不变。

### D3. 缺少 key 是错误，不取默认值

没有 `stacks.go` 的配置会失败，并提示运行 `chezmoi init`。仓库不允许回退加载器的规则支持这样做。运行时默认值还会让已有机器在不回答新问题的情况下继续 apply，直到它的配置下次重新生成。

先例只是部分成立。`check.sh` 已经在缺少 `desktopBaseline` 时以这条提示失败。`.chezmoiignore` 的 Windows 分支、Windows hook 00 和 60，以及 `check.ps1` 把缺少的 `desktopBaseline` 当作 `false`。本设计不改变 `desktopBaseline`。

把查找逻辑放进 `.chezmoitemplates/` 下的一个共享 partial。缺少 key 或值不是布尔值时，partial 报错。值是布尔值时，partial 输出 `true` 或 `false`。调用方把它的输出与字面量 `"true"` 比较，因为字符串 `"false"` 在模板条件中为真。

chezmoi 逐个 apply 条目，并在 apply 某个条目时才渲染它。所以后面某个模板的失败，可能发生在前面的写入和 `run_before` hook 之后。为了在仓库的 `run_*` 脚本和托管目标写入之前失败，由 `.chezmoiignore` 调用这个 partial。chezmoi 在读取源状态时渲染 `.chezmoiignore`。用 chezmoi v2.73.2 测试确认：那里的 `fail` 会让 apply 在 `run_before` 脚本运行之前、在任何托管文件写入之前停止。这个保证不覆盖 chezmoi 自己的命令 hook 和它的持久化状态。

会求值 `.chezmoiignore` 的命令都会经过这道检查，包括 `apply` 和 `managed`。`chezmoi execute-template` 会跳过 `.chezmoiignore`；只有当探测模板调用了 partial 时，探测才会触发检查。`uninstall.sh` 和 `uninstall.ps1` 会调用 `chezmoi managed`，所以在当前配置提供合法的 `stacks.go` 布尔值之前，它们也会失败。运行 `chezmoi init` 是恢复这个值的一种方式。

上段描述的是阶段 1 的检查。阶段 2 要求三个工具栈的值都是布尔值。参见 [P7](#p7-升级)。

已有机器的升级只需一条命令：`chezmoi update --init`。它拉取新源码，重新生成配置（提问默认保留 Go），然后 apply。普通的 `chezmoi update` 会先更新源码检出目录，然后在改动任何目标文件之前以 `chezmoi init` 提示失败。阶段 1 在 CHANGELOG 和维护文档中写明这一步。阶段 2 会新增 key，并再重复一次这一步。

### D4. 在各条目所在之处声明归属

| 条目 | 如何声明属于 Go 栈 |
| --- | --- |
| `dot_config/mise/config.toml.tmpl` | `go` 和 `golangci-lint` 放在栈条件块内。 |
| `bootstrap/manifests/ecosystem/go-tools.txt` | 整个文件属于 Go 栈。栈关闭时，hook 50 和检查跳过它。 |
| `bootstrap/manifests/shell/completions.txt` | 新增一个可选的第二列，写明所属的栈，例如 `dlv<TAB>go`。没有这一列的行属于核心。 |
| `dot_zsh/env.zsh.tmpl`、`dot_bash/env.bash.tmpl` | `GOPATH`、`GOBIN` 和 `GOBIN` 的 `PATH` 条目放在栈条件块内。 |
| Unix hook 50 和 55、`check.sh` | 只在栈开启时调用 `setup_go_env` 并把 `GOBIN` 加入 `PATH`。`setup_go_env` 会创建 `GOBIN` 目录，所以关闭状态的机器不能调用它。`check.sh` 先设置核心 `PATH`，读取开关，再按需设置 Go。 |
| Windows PowerShell 辅助脚本 | 见 D10。 |

补全的新列改变了清单格式。在同一个改动中更新这个契约的所有使用方：

- `install-shell-completions.sh` 和 Windows 的 `completions.ps1` 读取器在任何改动之前校验整个清单：列数、重复项和未知的栈名。
- `install` 和 `check` 通过显式参数从调用方获得已开启的栈。它们先选出目标条目，再探测可执行文件。关闭后仍在 `PATH` 上的 Go 命令，不能保留或重新生成它的补全。
- `list` 保持不筛选。它在任何栈状态下都列出所有自有的补全文件，这样 `uninstall.sh` 和 `uninstall.ps1` 仍能删除遗留的 Go 补全。
- 清理仍是对已开启目标集合的一次遍历。这是现有的归属契约。
- 传入已开启栈的调用方：Unix hook 55、经由 `check.sh` 的 Unix hook 60，以及 Windows hook 55 和 60。

拆分清单（一个核心文件加每个栈一个文件）也能用一次遍历完成清理。带归属列的单个文件只需一种解析格式、读一份清单，所以本设计保留单个文件。

### D5. hook 重跑跟随渲染后的状态

现在的 `run_onchange` hook 对原始源文件计算 hash。用户切换 `stacks.go` 时，原始的 mise 配置模板不变，所以 hook 40 不会重跑，`mise install` 也不会获取 Go。

规则：

- 用 `includeTemplate "dot_config/mise/config.toml.tmpl" .` 代替 `include`，对渲染后的 mise 配置计算 hash。这样，当栈的切换改变了 mise 工具表时，对它计算 hash 的 hook 就会变化；只提高源模板中的 Go 版本号时，关闭 Go 的机器也不会因此重跑这些 hook。
- 只在栈开启时，对仅属于 Go 的输入（`go-tools.txt`、`install-go-tools.sh`、`install-go-tools.ps1`）计算 hash，做法与 hook 60 中的桌面输入相同。
- 不改变 mise 工具表的栈（例如阶段 2 的 `python-tools`），必须通过每个受影响 hook 实际使用的输入，或通过一个显式渲染的开关值，让这些 hook 发生变化。
- 阶段 1 受影响的 `run_onchange` hook 是 Unix 40、50、55、60，以及 Windows 40、50。它们都已经对 mise 模板计算 hash，所以渲染后的 hash 会在 Go 切换时改变每一个 hook。
- Windows 55 和 60 是 `run_after` hook，每次 apply 都会运行。它们通过参数获得开关。Windows 55 先加入每个可用目标，再检查这个目标已存的指纹；收集完所有目标后再清理。在这个循环之前按归属筛选。这样，归属筛选和清理在指纹不变时也能工作。D5 对输入 hash 的修改仍可能在切换时改变指纹。切换测试覆盖这一点。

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

`check.sh` 已经通过一次 `chezmoi execute-template` 探测读取 `desktopBaseline`。扩展这次探测，通过 D3 的 partial 读取 `stacks.go`。

`check.ps1` 有两个入口，两个都必须可用：

- hook 60 显式传入开关。
- 直接运行（onboarding 文档中有说明）不传任何参数。这时 `check.ps1` 像 `check.sh` 一样，通过 `chezmoi execute-template` 和 D3 的 partial 读取 `stacks.go`。

`check.ps1` 先设置核心可执行文件搜索路径，以便找到 `chezmoi`。然后它解析并校验开关，再按需设置 Go 环境，并执行 profile、`Path`、生态工具和补全检查。显式绑定的值优先于已存的值。现有的较晚的 `desktopBaseline` 查找，以及它在缺少 key 时默默取 `false` 的行为，不在本次改动范围内。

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
- **`bootstrap.env` 变量**：只有 Unix 引导脚本读取这个文件。模板、shell 启动、Windows hook 和 PowerShell profile 都不读。开关必须送达模板，所以 chezmoi 数据才是合适的位置。
- **把缺少的 key 当作 `true`**：升级更顺，但已有机器会在不回答这个问题的情况下继续 apply，直到它的配置下次重新生成。D3 说明了这个选择。
- **先做档位**：档位是一组栈的默认值。没有栈，就没有可以组合的东西。
- **关闭时卸载**：见 D6。

## 6. 阶段

1. **Go 栈**：在所有平台上为 Go 实现 D2–D11，包括测试和文档。这个阶段同时验证栈机制。
2. **`node` 和 `python-tools` 栈**：复用阶段 1 的机制。`uv-tools.txt` 把核心的 `pre-commit` 和可选工具混在一起，所以它需要像 `completions.txt` 那样按条目声明归属，不能整个文件跳过。是否为 `python` 开启 mise 原生版本文件，另行决定。
3. **安装档位**：命名的栈默认值和桌面默认值组合。`promptBoolOnce` 会保留已存的答案，所以档位可以为新配置提供初始值，但不能通过普通提问改变已存的值。阶段 3 决定用户如何在已有机器上切换档位。
   - 状态：已推迟。三个栈选项和 `desktopBaseline` 都有默认值，首次 init 时逐个回答并不麻烦。之后可以用 `chezmoi init --prompt` 或编辑 chezmoi 配置中已存的值来修改。在已有机器上切换档位的成本高于它省下的回答。
   - 当用户需要为多台机器设置相同的关闭项，或选项数量增加到逐个回答成为负担时，再重新考虑。届时按实际的机器类型设计档位。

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
- `docs/03-maintenance.md`：`chezmoi update --init` 升级步骤。
- `docs/04-macos-preflight.md`：preflight 要求回答一组固定的提问，并运行每个 Go 工具。加入 Go 提问，并把启用 Go 栈列为覆盖全部工具链栈的签收前提。
- `docs/02-reference.md` 和 README 中列出已安装工具的地方。
- `CHANGELOG.md`：新选项和升级步骤。

## 9. 待定问题

- CI 是否加一个 `stacks.go = false` 的 Linux apply 作业？第 7 节计划用桩测试切换时的 hook 行为。Go 构建缓存步骤现在只检查事件类型，所以关闭状态的作业还需要一个感知栈的缓存条件。

## 10. 阶段 2 设计

阶段 2 新增 `node` 和 `python-tools` 两个栈，沿用阶段 1 的机制。用户于 2026-11-29 要求按商定的顺序继续。下列决策由 Claude 提出，并向用户做了总结，用户于 2026-11-29 表示同意。Codex `gpt-6.2-astra` 和 agy Gemini 4 Carbon 评审了初稿。Codex `gpt-6.2-sol` 和 agy Gemini 4 Neon 对修订稿做了事实核查。本版纳入了它们的发现，条目中另有说明的除外。

### P1. 键与提示

- 在 `stacks.go` 旁新增 `stacks.node` 和 `stacks.python-tools`。每个键各用一个 `promptBoolOnce`，提示默认值为 `true`。提示文字为 `Install Node.js toolchain stack` 和 `Install Python tools stack`。它们是稳定的 `--promptBool` 键，不含逗号。
- 保留独立的一次性提示和现有的布尔表。以后重新设计提示（例如改成多选提示）时，必须保留这种存储方式。用 chezmoi v2.73.2 做的测试确认，已保存的 `stacks.go = false` 在新增这两个键的 init 之后仍然保留。
- Go 模板不能写 `.stacks.python-tools`，因为名字里有连字符。所有读取都通过 P2 的 partial，它使用 `index`。

### P2. 一个通用 partial 和一份栈清单

- 已知的栈名保存在 `bootstrap/manifests/stacks.txt`，每行一个。模板、Bash 和 PowerShell 都要校验归属名，一份清单可以避免三份副本。清单只放名字。提示留在 `.chezmoi.toml.tmpl`，成员关系留在各自的清单里。Carbon 提议改为在 partial 里内联列表。Claude 按 Astra 的建议保留了这个文件，因为 Bash 和 PowerShell 的清单解析器也需要这些名字。
- 用 `stack-enabled` 替换 `.chezmoitemplates/stack-go`。调用时传入一个 map：`includeTemplate "stack-enabled" (dict "data" . "name" "node")`。遇到未知的名字、缺失的值或非布尔值时它会失败，否则输出 `true` 或 `false`。
- `.chezmoiignore` 遍历 `stacks.txt`，对每个名字调用该 partial。配置缺少任何一个键时，都会像 D3 那样在 hook 和写入之前失败。
- `check.sh` 和 `check.ps1` 用 `execute-template` 探测，它会跳过 `.chezmoiignore`。它们的探测会校验清单里的每个栈，而不只是自己用到的栈。

### P3. 选择传到每个安装器和检查器

hash 变化只会让 hook 被调度，hook 运行的命令仍然需要拿到选择。

- 在 Bash 中以空格分隔的参数传递启用集合，在 PowerShell 中以 `[string[]]$EnabledStacks` 传递。传入的空字符串或空数组是有效的全关选择。省略参数绝不能表示“全部工具”或“只装核心”。
- 只有单独运行的 uv 安装器和直接运行的环境检查器，会在省略参数时从当前 chezmoi 配置解析集合。它们像 `check.sh` 一样，用脚本所在的源码 checkout 探测（`--source`），并另外遵从所选的配置。
- 补全：把 `install-shell-completions.sh` 中单一的 `go` 值，以及 `install-shell-completions.ps1` 和 `Invoke-PowerShellCompletion` 中的 `-Go` 开关，换成启用集合。`install` 和 `check` 必须显式传入集合，与 D4 目前的要求一致。查找可执行文件之前，先按精确成员关系过滤。`list` 不接收集合，不读取任何栈的值，并为卸载器保持不过滤。
- uv 工具：
  - Unix：hook 50 把渲染出的集合传给 `install-uv-tools.sh`。未传入集合参数的单独运行用 `execute-template` 解析集合，并遵从 `--config`。
  - Windows：hook 50 dot-source `install-uv-tools.ps1` 并调用 `Install-UvTool`，所以 `Install-UvTool` 接收 `-EnabledStacks`。脚本入口从自己的源码 checkout 解析省略的集合，并遵从 `-Config`。`Confirm-EcosystemTool` 也接收 `-EnabledStacks`。
  - `check.sh` 的修复提示带上当前配置和检查器实际使用的集合（包括显式的空集合），这样修复安装的正是检查所要求的内容。
- 检查器：
  - Unix hook 60 把渲染出的集合传给 `check.sh`。这样即使 `--override-data` 与已保存的数据不同，hook 50、55 和 60 也使用同一个选择。直接运行 `check.sh` 时从配置解析集合。
  - `check.sh` 有两个 uv 消费者：可执行文件检查（`check_manifest_cmds`）和环境检查（`check_uv_tool_envs`）。两者都接收选中的行。
  - Windows hook 60 把集合传给 `check.ps1`。直接运行时从配置解析。`check.ps1` 先过滤 uv 和补全检查，再构建 profile 探测的预期。
- Go 专用的消费者保留一个从启用集合推导出的 Go 标志：`Update-HookPath`、`Get-ManagedProfilePathEntry`、`Get-ProfileProbePath`、`Confirm-ManagedProfile` 和 `profile-probe.ps1`。

### P4. Node 栈

- 成员：只有 mise 的 `node` 条目。没有核心工具需要 Node：pre-commit 运行 gitleaks 和 shellcheck，也没有 bootstrap 脚本调用 `npm` 或 `npx`。固定版本的 `basedpyright` 声明并使用 `nodejs-wheel-binaries`，所以关闭 Node、开启 Python 工具是有效组合。
- `npmrc` 覆盖层仍归用户所有，不属于这个栈。通用的 mise 检查仍会覆盖由覆盖层选择的 Node，与 D7 一致。
- 切换 Node 会改变渲染出的 mise 工具表。D5 的渲染 hash 随之让 Unix hook 40、50、55、60 和 Windows hook 40、50 重新运行，并改变 Windows 55 的补全 fingerprint。Windows hook 55 和 60 每次 apply 都运行。

### P5. Python 工具栈与 uv 清单

- 成员：`uv-tools.txt` 中的 `ruff` 和 `basedpyright`，以及 `ruff` 的补全。`pre-commit`、uv 和 Python 仍属于核心。
- `uv-tools.txt` 采用与 `completions.txt` 相同的可选归属列：`<requirement><TAB><stack>`。没有该列的行属于核心。
- Codex `gpt-6.2-astra` 评审后，Claude 在已批准的阶段 2 范围内收窄了第一列的语法。接受工具名或 `name==version`，精确版本使用规范化的字面值。拒绝 extras、URL、marker、版本范围、通配符版本以及条目内的空白。参见[清单语法](../03-maintenance.md#uv-tool-requirements)。
- 解析规则：
  - 跳过纯空白行并去掉以 `#` 开始的注释。先按字面 TAB 拆分其余行，再去除列的首尾空白。
  - 在过滤或安装之前校验每一行。拒绝无效条目、为空或未知的归属、多余的列，以及跨归属重复的工具名。
  - 只把 requirement 传给 uv 和版本提取。
  - 在 Bash 中先确认清单可读，再解析。在使用选中的条目前检查解析器的退出状态。
- 解析器的位置：
  - Unix：新增一个无副作用、供 source 的辅助脚本，例如 `bootstrap/scripts/uv-tools.sh`，负责读取并选择 uv 行。`install-uv-tools.sh` 和 `check.sh` source 它。hook 50 和 60 对它做 hash。不要把读取器放进 `install-uv-tools.sh`，因为它在顶层校验参数并执行安装。
  - Windows：解析器留在 `ecosystem.ps1`，`Read-UvToolManifest` 目前就在那里。
  - 不要为此修改 `common.sh` 或 `common.ps1`。每个平台上从 20 起渲染出的 `run_onchange` hook 都对它们做 hash。关闭桌面基线时，Unix hook 22 渲染为空，Windows 则把 hook 22 排除在受管源状态之外。Windows 55 的 fingerprint 也包含 `common.ps1`。在每台 v0.6.0 机器上，这类修改之后的下一次受支持的完整 apply 会重新运行系统包 hook 20，以及渲染输入发生变化的下游 hook。
- 关闭这个栈后，安装和检查都会跳过这些条目。已安装的工具保留，与 D6 一致。用户用 `uv tool uninstall` 删除它们。补全安装器会清理自有的 `ruff` 补全。

### P6. mise 工具表之外的栈的 hook 触发

切换 `python-tools` 不会改变 mise 工具表。通过一个模板 partial，只对 `uv-tools.txt` 和 `completions.txt` 中启用的行做 hash，而不是对原始文件做 hash。

- 该 partial 在输出选中的行之前校验整个清单，遇到格式错误的行就失败。两份清单共用归属列规则。各自按自己的约定校验第一列和重复键：`uv-tools.txt` 使用 P5 的工具名或精确版本语法，`completions.txt` 要求命令名，并跨所有归属不区分大小写地校验重复键。这样，即使选中的行没有变化，一行格式错误的已关闭条目也会让 apply 停止。
- 在 Unix hook 50、55、60，Windows hook 50，以及 Windows 55 fingerprint 的两个清单输入中使用该 partial。
- 切换会改变 Unix hook 50、55、60，Windows hook 50，以及 Windows 55 的 fingerprint。hook 40 不变。
- 已关闭工具的版本升级不会让 hook 重新运行，也不会改变 fingerprint，这保持了 D5 的规则。
- Windows 55 先收集目标再复用 fingerprint，所以即使 fingerprint 不变，关闭该栈也会清理 `ruff`。
- smoke 套件的清单 hash 约定检查要识别新的 partial。

### P7. 升级

- 已有的 v0.6.0 机器需要再运行一次 `chezmoi update --init`。它保留已保存的 `stacks.go`，并询问两个新的提示，默认都是“是”。
- 普通的 `chezmoi update` 拉取源码后会在 `.chezmoiignore` 处停止。在当前配置包含全部三个布尔值之前，`chezmoi managed` 和卸载器也会停止。恢复方法是先运行 `chezmoi init`，再运行 `chezmoi apply`。
- 在 CHANGELOG、维护指南和两份 README 的命令表中写明这一点。

### P8. 测试

- 在每个传入 chezmoi 数据的 fixture 中设置全部三个布尔值。隔离的模板源复制该 partial 和 `stacks.txt`。每个反向 fixture 只删除或破坏一个键，并断言该键的名字。
- 把直接调用者和 stub 调用者迁移到新约定：`run-smoke-tests.sh` 中的 Unix uv 修复测试和 `run_uv_installer`，传入字面 `go` 的补全测试包装，`Phase4.Tests.ps1`、`Phase5.Tests.ps1`，以及 `ci-configuration.ps1` 中的直接调用。为 stub 测试提供显式选择。为单独运行的修复用例提供一次性配置。从 fixture 数据和清单推导全栈预期。
- 覆盖只切换 Python 工具、保持 Go 和 Node 不变的转换：干净关闭、开启、关闭、关闭不变、再次开启。记录选中的 uv requirement、hook 40 的调用和自有的 `ruff` 补全。在每个状态下检查核心的 `pre-commit`，关闭后保留的二进制文件、干净的直接检查，以及未被改动的相邻文件。单独测试 Node 的切换。
- 覆盖已关闭工具的有效版本升级之后、关闭状态不变的 apply：没有额外的变更触发 hook 运行，Windows 55 的 fingerprint 保持不变，已启用的补全文件不被改动。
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

- mise 对 `python` 的惯用版本文件设置不属于阶段 2。Claude 提议把它作为单独的 PR。用户于 2026-11-29 表示，他们的 uv 项目按各自需要使用不同的 Python 版本。Claude 在 PR #96 中实现了它。
- 安装档位留在阶段 3。独立保存的布尔值让阶段 3 可以提供首次 init 的默认值。
