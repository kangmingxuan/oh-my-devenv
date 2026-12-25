# 技术设计：基于 chezmoi 的跨平台开发环境引导方案

## 1. 目标

为以下环境提供一套可重复执行、可维护的开发环境初始化方案：

- macOS
- Ubuntu / Debian
- Arch Linux 家族

[Windows 设计](02-native-windows.zh.md)涵盖原生 Windows。

要求：

- 使用 `chezmoi` 统一管理 dotfiles
- 新机器上可自动安装所需工具
- 明确区分“系统工具”“语言运行时”“生态工具”的管理职责
- 在受支持的工作站上提供一套显式选择、全有或全无的平台桌面基线，同时不影响服务器或 CI 安装
- 在 `microsoft` 内核上排除桌面基线，即使 WSLg 设置了 `DISPLAY`

## 2. 设计结论

采用以下分层：

1. **chezmoi**：只负责配置文件和脚本编排
2. **系统包管理器**：
   - macOS 使用 `Homebrew`
   - Ubuntu / Debian 使用 `apt`
   - Arch Linux 家族使用 `pacman`
   - 原生 Windows 使用 `winget`
3. **桌面资产安装器**：从独立清单安装所选平台的桌面套件。参见[参考文档中的桌面套件](../02-reference.md#what-gets-installed)。
4. **mise**：负责语言运行时与二进制分发工具的版本管理，如 Go / Node / Python / `golangci-lint` / `uv`
5. **语言生态工具安装器**：管理使用 mise 运行时构建或运行的工具。基线的运行时配置变化后，该层负责重建这些工具。
   - Go：`go install`（如 `gopls`、`dlv`）
   - Python：`uv tool`
   - Node：仅在确有必要时使用全局安装
6. **Shell 资产安装器**：负责 shell 配置显式依赖、但不适合交给系统包管理器的框架与插件
   - 安装 `oh-my-zsh` 与指定插件
7. **Agent CLI 安装器**：agents 栈开启时，使用厂商的官方安装器安装缺失的启动器。参见[可选工具栈设计](03-optional-stacks.zh.md)。

参见[参考文档中的 hook 表](../02-reference.md#bootstrap-hooks)，了解 Unix 和原生 Windows
的执行频率。Windows 专用适配器见[原生 Windows 设计](02-native-windows.zh.md)。

**约束：Linux 不使用 Homebrew。**

### 为什么选择 chezmoi + mise

同一份源码配置 Unix 和原生 Windows，无需 WSL。引导过程使用各系统的原生包管理器，
以及用户可以阅读并在 fork 中修改的 Bash 或 PowerShell 脚本。本项目无需额外引入
包管理专用语言、配置守护进程或独立的包存储，并直接配置宿主机的终端、字体和选定的图形工具。

| 备选方案 | 对本基线的取舍 |
| --- | --- |
| Nix | 固定输入和隔离构建让 Nix 具有更强的逐字节复现能力。Nix 引入自己的表达式语言和存储，也无法为本基线提供原生 Windows 路径。 |
| Home Manager | 将 Nix 的声明式模型扩展到用户软件包和 dotfiles。它继承了 Nix 的复现优势，也面临本基线的原生 Windows 限制。 |
| Ansible | 适合配置多台机器，包括 Windows 目标。引入 Ansible 会增加 playbook。Ansible 不支持将原生 Windows 用作控制节点。[控制节点要求](https://docs.ansible.com/projects/ansible/latest/installation_guide/intro_installation.html#control-node-requirements) |
| Dev Containers | 统一项目的隔离环境。宿主机的终端、字体和图形工具仍需单独配置。 |

## 3. 职责边界

### chezmoi 负责

- shell 配置
- Git 配置
- 机器选择桌面基线时的 Ghostty 配置
- 模板文件
- 安装脚本编排

### 系统包管理器负责

- 基础 CLI 工具
- 构建工具
- 常用 Unix 工具
- 受支持桌面平台上的 Ghostty

示例：

- `git`
- `curl`
- `wget`
- `bash-completion`
- `tmux`
- `jq`
- `ripgrep`
- `fzf`
- `direnv`
- `tree`
- `zip`
- `unzip`
- `build-essential`（Debian / Ubuntu）或 `base-devel`（Arch Linux）

### mise 负责

- `go`
- `golangci-lint`
- `node`
- `python`
- 其他运行时

### 生态安装器负责

- `gopls`
- `dlv`
- `ruff`
- `basedpyright`
- 其他语言生态工具

## 4. 仓库结构

建议目录结构如下：

```text
.
├── .chezmoi.toml.tmpl
├── .chezmoiscripts/
│   ├── run_before_00-banner.sh.tmpl
│   ├── run_once_before_10-bootstrap.sh.tmpl
│   ├── run_onchange_after_20-install-system-packages.sh.tmpl
│   ├── run_onchange_after_22-install-desktop-assets.sh.tmpl
│   ├── run_onchange_after_25-install-shell-assets.sh.tmpl
│   ├── run_onchange_after_30-install-mise.sh.tmpl
│   ├── run_onchange_after_40-install-runtimes.sh.tmpl
│   ├── run_onchange_after_50-sync-ecosystem-tools.sh.tmpl
│   ├── run_onchange_after_51-install-agent-clis.sh.tmpl
│   ├── run_after_55-install-shell-completions.sh.tmpl
│   └── run_after_60-check.sh.tmpl
├── bootstrap/
│   ├── manifests/
│   │   ├── desktop/
│   │   │   ├── apt-packages.txt
│   │   │   ├── Brewfile
│   │   │   ├── maple-mono-nf-cn.env
│   │   │   └── pacman-packages.txt
│   │   ├── shell/
│   │   │   ├── completions.txt
│   │   │   └── oh-my-zsh-plugins.txt
│   │   ├── system/
│   │   │   ├── apt-packages.txt
│   │   │   ├── Brewfile
│   │   │   └── pacman-packages.txt
│   │   ├── ecosystem/
│   │   │   ├── agent-clis.txt
│   │   │   ├── go-tools.txt
│   │   │   └── uv-tools.txt
│   │   └── local-overlays.tsv
│   └── scripts/
│       ├── check.sh
│       ├── common.sh
│       ├── desktop-font.sh
│       ├── go-tools.sh
│       ├── install-agent-clis.sh
│       ├── install-apt-packages.sh
│       ├── install-brew-packages.sh
│       ├── install-maple-mono-font.sh
│       ├── install-go-tools.sh
│       ├── install-oh-my-zsh-assets.sh
│       ├── install-pacman-packages.sh
│       ├── install-shell-completions.sh
│       ├── install-uv-tools.sh
│       ├── local-overlays.sh
│       ├── run-smoke-tests.sh
│       ├── startup-banner.sh
│       ├── uninstall.sh
│       └── uv-tools.sh
├── dot_local/share/oh-my-devenv/
│   └── xdg.sh
└── dot_config/
    ├── fontconfig/conf.d/
    │   └── 99-oh-my-devenv-maple-mono-nf-cn.conf.tmpl
    ├── ghostty/
    │   └── config.ghostty.tmpl
    └── mise/
        └── config.toml.tmpl
```

PowerShell 文件参见 [Windows 目录结构](02-native-windows.zh.md#4-仓库布局)。

## 5. 引导流程

新机器初始化流程：

1. 安装最小前置依赖：`git`、`curl`、`chezmoi`
2. 执行 `chezmoi init --apply <repo>`
3. 由 `chezmoi` 自动触发后续脚本：
   - 安装系统工具
   - 在受支持工作站上安装已选择的桌面资产
   - 安装 shell 资产
   - 安装 `mise`
   - 安装运行时
   - 同步 Go 和 uv 工具
   - 按选择安装缺失的 agent CLI
   - 安装 shell 补全
   - 执行检查

要求：bootstrap 本身保持轻量，不直接塞入大量安装逻辑。

## 6. 脚本顺序

建议按以下顺序执行：

1. `run_before_00-banner.sh.tmpl`
2. `run_once_before_10-bootstrap.sh.tmpl`
3. `run_onchange_after_20-install-system-packages.sh.tmpl`
4. `run_onchange_after_22-install-desktop-assets.sh.tmpl`
5. `run_onchange_after_25-install-shell-assets.sh.tmpl`
6. `run_onchange_after_30-install-mise.sh.tmpl`
7. `run_onchange_after_40-install-runtimes.sh.tmpl`
8. `run_onchange_after_50-sync-ecosystem-tools.sh.tmpl`
9. `run_onchange_after_51-install-agent-clis.sh.tmpl`
10. `run_after_55-install-shell-completions.sh.tmpl`（每次 apply）
11. `run_after_60-check.sh.tmpl`（每次 apply 都运行）

原生 Windows 的 hook 50 和 51 采用相同的分工。参见
[agents 栈设计](03-optional-stacks.zh.md#11-agents-栈设计)。

要求：

- 对于 `run_onchange_` 脚本，对各 hook 使用的清单和代码计算哈希，包括子脚本加载的文件。`common-bootstrap-hashes` partial 跟踪 `common.sh` 及其 XDG 依赖。Hook 22 的 Linux 桌面分支还对 `desktop-font.sh` 计算哈希。Hook 50 始终对 `uv-tools.sh` 计算哈希，只在 Go 栈开启时对 `go-tools.sh` 计算哈希。
- bootstrap 的 manifest 与脚本都放在 source 根目录下的 `bootstrap/`，并通过 `.chezmoiignore` 保持 source-only；运行时由 `.chezmoiscripts` 基于 `{{ .chezmoi.sourceDir }}` 调用
- 所有脚本必须幂等
- 使用 `bash` 和 `set -euo pipefail`
- 避免不必要的交互式提示（如 apt 或 pacman 询问）；Linux 的 apt 与 pacman 路径应先执行 `sudo -n true`，成功时跳过 `sudo -v`，未通过时再统一执行 `sudo -v`，并以非交互模式运行安装命令
- 失败时输出清晰错误信息

## 7. 平台策略

### macOS

- 系统工具使用 Homebrew
- 通过 `Brewfile` 管理包清单
- 使用 `brew bundle` 安装
- 选择 `desktopBaseline` 后，从独立的桌面 `Brewfile` 一起安装 Ghostty 与 Maple Mono NF CN
- shell 框架和插件不走 Homebrew，改由独立 shell 资产脚本通过 `git clone` 管理

### Ubuntu / Debian

- 系统工具只使用 `apt`
- 包清单存放于 `apt-packages.txt`
- 不引入 Homebrew
- 当 shell 层依赖 zsh 时，通过 `apt` 安装 `zsh`
- 复用与 macOS 相同的 shell 资产脚本安装 `oh-my-zsh` 与插件
- 只有 WSL 之外的 Ubuntu 26.04+ 参与已选择的桌面基线：Ghostty 和 Fontconfig 通过 apt 安装，固定并校验过的 Maple Mono 归档安装到用户字体目录
- 仅在受支持的 Ubuntu 桌面基线保留 Ghostty 未遵守显式字体设置的 Fontconfig 补丁，同时匹配 `prgname=ghostty` 和 `monospace`；其他应用和平台保留自己的字体偏好。其他环境或关闭桌面基线时模板渲染为空，chezmoi 删除此前部署的文件；字体检查验证已注册的字体样式，不要求改变系统等宽字体

### Arch Linux 家族

- 系统工具只使用 `pacman`
- 包清单存放于 `pacman-packages.txt`
- 通过 `.chezmoi.osRelease.idLike` 识别衍生发行版
- 使用 `pacman -S --needed` 基于已同步的数据库安装；绝不单独用 `-Sy` 刷新，因为完整系统升级是单独的用户操作
- 当 shell 层依赖 zsh 时，通过 `pacman` 安装 `zsh`
- 复用与 macOS 相同的 shell 资产脚本安装 `oh-my-zsh` 与插件
- WSL 之外的 Arch Linux 参与已选择的桌面基线：Ghostty 与 Fontconfig 通过 pacman 安装，固定并校验过的 Maple Mono 归档安装到用户字体目录；Ubuntu 的 Fontconfig 补丁不适用

### WSL 桌面基线排除规则

- 在 `microsoft` 内核上绝不安装桌面基线，即使 WSLg 设置了 `DISPLAY`

## 8. 平台识别

直接使用 `chezmoi` 原生模板变量来做系统级别区分，不再维护额外的 `detect-platform`：

- 区分操作系统：`{{ if eq .chezmoi.os "darwin" }}` 或 `{{ if eq .chezmoi.os "linux" }}`
- 通过 `.chezmoi.osRelease.id` 与 `.chezmoi.osRelease.versionID` 区分 Linux 发行版及版本；通过 `.chezmoi.osRelease.idLike` 将衍生发行版路由到对应的包管理器
- 检查 `.chezmoi.kernel.osrelease` 是否包含 `microsoft`，以应用 WSL 桌面基线排除规则；无需持久化额外的平台标志
- 将 macOS、原生 Windows、WSL 之外的 Arch Linux 家族，或 `versionID >= 26.04` 且位于 WSL 之外的 Ubuntu，视为支持自动安装的桌面平台
- `XDG_CURRENT_DESKTOP`、`WAYLAND_DISPLAY` 与 `DISPLAY` 只用于决定受支持 Linux 桌面上首次提示的默认值；用户的 `desktopBaseline` 答案会持久化，日常 apply 不再重新推断

## 9. 清单文件规范

### `apt-packages.txt`

- 一行一个包
- 支持空行
- 支持 `#` 注释

示例：

```text
# Core
git
curl
wget
ca-certificates
bash-completion
build-essential
pkg-config

# CLI
tmux
jq
ripgrep
fzf
direnv
fd-find
bat
```

### `pacman-packages.txt`

- 使用与 `apt-packages.txt` 相同的行格式
- 列出 Arch 包名；安装器会拒绝不是合法 pacman 包名的条目

### `go-tools.txt`

当前条目见 [`bootstrap/manifests/ecosystem/go-tools.txt`](../../bootstrap/manifests/ecosystem/go-tools.txt)。

说明：

- `go-tools.txt` 直接使用 `go install` 的 `module@version` 语法
- 固定精确版本，让全新安装与已有机器收敛到相同结果
- 有意升级版本，使 manifest hash 能触发生态工具安装 hook
- 确保每个工具都兼容固定的 Go runtime；gopls v0.22 及以上版本要求 Go 1.26

### `uv-tools.txt`

当前条目见 [`bootstrap/manifests/ecosystem/uv-tools.txt`](../../bootstrap/manifests/ecosystem/uv-tools.txt)。

说明：

- `uv-tools.txt` 接受 `name` 或 `name==version`。精确版本使用规范化的字面值。
  可用 TAB 添加可选栈归属。参见[清单语法](../03-maintenance.md#uv-tool-requirements)。
- 对变化较快、会直接影响诊断与本地自动化行为的 CLI 工具，优先固定版本

### `config.toml.tmpl`

- [`dot_config/mise/config.toml.tmpl`](../../dot_config/mise/config.toml.tmpl) 在 `[tools]` 表中固定每个运行时与二进制分发工具的版本
- Hook 40 对完整的渲染配置计算 hash。生态工具的 hash 省略 Node 条目。

## 10. helper script 职责

### `install-apt-packages`

- 仅在 Ubuntu / Debian 中运行
- 从 `bootstrap/manifests/` 中的 source-only manifest 路径读取 `apt-packages.txt`
- 通过 shared helper 先检测 `sudo -n true`，未通过时再预热 `sudo -v`，在权限不足时给出明确错误提示
- 使用非交互模式执行 `apt-get update` 与批量安装

### `install-pacman-packages`

- 仅在 Arch Linux 家族中运行
- 从 `bootstrap/manifests/` 中的 source-only manifest 路径读取 `pacman-packages.txt`
- 调用 pacman 前校验每个包名，并通过 shared helper 预检 sudo（先 `sudo -n true`，未通过再 `sudo -v`）
- 基于已有数据库执行一次批量的 `pacman -S --needed --noconfirm`，并传递其失败状态

### `install-brew-packages`

- 仅在 macOS 中运行
- 校验 `brew` 存在
- 从 `bootstrap/manifests/` 中的 source-only `Brewfile` 执行 `brew bundle`
- baseline CLI 工具保留在系统 `Brewfile`，已选择的 Ghostty/字体组合保留在桌面 `Brewfile`；无关 GUI 应用不属于本仓库的引导契约

### `install-maple-mono-font`

- 仅由受支持的 Linux 桌面路径（Arch Linux 家族与 Ubuntu）调用
- 通过 `desktop-font.sh` 中的共享加载函数，从 `bootstrap/manifests/desktop/maple-mono-nf-cn.env` 读取字体族、所需 PostScript 字面、发布基址、版本、归档名和 SHA-256 摘要。加载函数构建归档 URL。环境检查使用同一份清单。`desktop-font-family` partial 为 Ghostty 和 Fontconfig 模板读取字体族。
- 复用兼容的已有字体安装，避免制造副本
- 支持断点续传，校验摘要与所需 PostScript 名称，并且只替换带 baseline 所有权标记的目录
- 安装到 `${XDG_DATA_HOME:-$HOME/.local/share}/fonts` 并刷新 Fontconfig

### `install-oh-my-zsh-assets`

- 安装 shell 资产前校验 `zsh` 可用
- 确保 `oh-my-zsh` 位于 `$HOME/.oh-my-zsh`
- 复用已有目录。目录可能包含用户文件，因此卸载保留整个目录。
- 从 `bootstrap/manifests/shell/oh-my-zsh-plugins.txt` 读取插件列表
- 通过 `git clone` / `git pull --ff-only` 管理插件
- 对已有本地改动的目录跳过更新，避免覆盖用户修改
- `dot_zshrc.tmpl` 使用同一份 manifest 生成启用的 oh-my-zsh 插件列表；`zsh-completions` 继续以 `fpath` 特殊处理，而不是加入 `plugins=()`

### `install-shell-completions`

- 原生补全继续归包管理器所有。
- 各 CLI 使用不同的子命令和参数，因此将各命令的生成适配器保留在安装脚本中。
- 拒绝覆盖不归本项目所有的目标，以保护用户文件。
- 将 `zsh-completions` 放在 `fpath` 最后，作为后备来源。
- 平台策略和安装程序行为见 [shell completion contract](../02-reference.md#shell-completion-contract)。

### `install-go-tools`

> 2026-12-04 决定。Go 在所有受支持平台上自行决定安装目录。安装器读取 `go env GOBIN`。启用 Go 栈时，托管 mise 配置关闭其 `GOBIN` 注入。此决定取代下文记录的默认值。

- 校验 `go` 可用
- 从 `bootstrap/manifests/` 中的 source-only manifest 路径读取 `go-tools.txt`
- 通过 `bootstrap/scripts/common.sh` 中的 `setup_go_env` 固定 Go 工具安装路径
- 在未显式覆盖时，将 `GOBIN` 默认设置为 `$HOME/go/bin`
- 要求每一项都固定为精确的 `module@vX.Y.Z` 版本，否则在安装任何工具之前直接失败
- 在 `/` 下运行 `mise which go`，解析全局 Go 可执行文件。每次同步分别读取一次工具链版本、目标操作系统和目标架构。构建信息中的命令路径、固定模块版本、工具链版本和目标均匹配时，保留 Go 安装目录中的可执行文件。任一检查失败时，重新构建该工具。
- 启用 Go 工具栈时，修改仓库固定的 Go 版本会触发 hook 50。如果只在 `config.local.toml` 中修改 Go 版本，请手动运行安装器同步工具。
- 工具归属由声明它的清单决定：mise 配置负责 `golangci-lint` 等二进制分发工具，`go-tools.txt` 负责 `go install` 工具

### `install-uv-tools`

- 从 `bootstrap/manifests/` 中的 source-only manifest 路径读取 `uv-tools.txt` 清单文件
- 安装器和检查器每次从 `/` 执行一次 `mise which uv`，并用得到的绝对路径执行所有 `uv tool` 操作。
- 按 manifest 中声明的 requirement 安装工具，并通过 `--python` 指定从 `/` 运行 `mise which python` 选中的全局解释器；全局选择包含用户的 `config.local.toml` overlay，不受调用方项目目录的影响
- 工具环境健康且已安装版本与固定版本一致时跳过，除非设置 `DOTFILES_FORCE_REINSTALL=1`
- 已安装工具的解释器缺失、与环境记录的 Python 版本不一致，或与 mise 全局选中的 Python 版本（X.Y.Z）不一致时，重建该工具；先卸载再安装，因为 `uv tool install --reinstall` 会保留过期的环境
- 共享 Python 或 uv 版本变化时重跑 hook 50。只修改用户的 `config.local.toml` overlay 中的 Python 版本可能留下过期环境。`check.sh` 会报告该环境。
- 重复执行必须安全

### `check.sh` 与 `run_after_60-check`

- 将环境检查保留在 `bootstrap/scripts/check.sh`，让用户、60 号 hook 和 CI 调用同一实现
- 接受可选的 chezmoi 配置路径；调用方省略该参数时，使用 chezmoi 正常的配置选择
- 通过根目录模板 partial 解析包管理器和桌面支持。单独运行检查时，通过 chezmoi 读取已保存的桌面和工具栈选择。
- 复用安装器消费的同一份清单，而不是维护第二份硬编码工具列表
- 用 `dpkg-query` 校验 apt 清单，用 `pacman -Q` 校验 pacman 清单，用 `brew bundle check` 校验 Brewfile，在 `/` 下运行 `mise ls --current --missing`，校验包含 `config.local.toml` 在内的 mise 全局配置
- 对选中的 Go 和 uv 清单条目，检查 PATH 是否选中对应安装器管理的可执行文件。
- 在 `/` 下运行一次 `mise which go`，解析全局 Go。用 `go version -m` 读取每个选中 Go 工具的命令路径和模块版本，并与清单条目比较。
- 使用 mise 全局选中的 uv 运行一次 `uv tool list`。检查列表是否包含每个选中条目，并验证固定版本是否一致。
- 已安装的 Go 或 uv 工具版本与清单不一致时，输出对应的安装命令。
- 对清单中已安装的条目，报告解释器缺失、与环境记录的版本不一致，或与 mise 全局选中的 Python 版本不一致的 uv 工具环境
- 通过安装器的 `check` 动作检查补全清单，并在 Linux 上通过 Fontconfig、在 macOS 上通过用户字体目录检查字体清单声明的字体族与字面
- 在 `/` 下运行 `mise current` 输出 mise 管理的工具链，使摘要跟随全局配置，而不是调用方所在项目的配置
- 每次 apply 都运行 60 号 hook。将当前 chezmoi 配置和本次 apply 生效的桌面及工具栈选择传给脚本。下一步指引由 hook 输出。

## 11. PATH 与兼容性

dotfiles 需要保证：

- `mise` 已正确激活
- `~/.local/bin`和`~/bin`已进入 `PATH`

对于 Debian/Ubuntu 中的命名差异，可做最小兼容处理：

- `bash-completion` 这类 shell 启动时直接依赖的支持包，继续由系统包管理器提供
- 原生补全继续归包管理器所有，`zsh-completions` 作为后备来源。平台覆盖范围和发现方式见 [shell completion contract](../02-reference.md#shell-completion-contract)。
- 在 Linux 上使用 `fzf --bash`，在 macOS 和 Linux 上使用 `fzf --zsh`
- `fd-find` 对应 `fd`
- `bat` / `batcat` 差异按需处理

不要引入复杂兼容层。

## 12. 实现约束

实现时必须遵守：

1. 不要在 Linux 中引入 Homebrew
2. 不要替换 `chezmoi`
3. 不要引入 Nix、Ansible、Dev Container 等额外体系
4. 优先使用简单 Bash 脚本
5. 保持目录和职责边界清晰
6. 保持脚本可重复执行
7. OS 分支逻辑必须显式
8. 代码以可维护性优先，不要过度抽象

## 13. 验收标准

在一台全新机器上执行后，应满足：

1. `chezmoi apply` 成功
2. 系统工具安装完成
3. `mise` 安装并激活成功
4. 运行时安装完成
5. 生态工具安装完成
6. 新 shell 启动时无明显 `command not found` 错误
7. 重复执行 `chezmoi apply` 不会破坏环境

## 14. 最终方案摘要

[Windows 设计](02-native-windows.zh.md)涵盖原生 Windows。

最终采用的方案是：

- `chezmoi` 负责配置和编排
- 主 source 通过 `dot_config/` 将 mise、Ghostty 和 Fontconfig 配置管理到 `$HOME/.config`
- 不设置 `XDG_CONFIG_HOME`，或将其设为精确的 `$HOME/.config`；apply 和 `check.sh` 拒绝其他所有值，包括空值和相对路径
- 每次 apply 的 banner hook 会在读取 `bootstrap.env`、运行后续 hook 或更新目标前拒绝不受支持的配置根目录；排除脚本的 apply 会跳过这项检查
- 受管 Shell 在设置了其他值时警告一次，然后使用 `$HOME/.config`；`XDG_DATA_HOME` 行为不变
- 主 source 将 `~/.config` 管理为 0755，将三个配置文件管理为 0644；下次 apply 可能改变旧配置根目录的权限
- 桌面模板使用已有的平台 partial，并在停用时渲染为空；主 chezmoi 因此删除此前部署的桌面配置，同时保留用户 overlay
- 主 source 清单提供首次备份与卸载目标；用户按 `CHANGELOG.md` 手动迁移旧嵌套状态和自定义根目录
- macOS 用 Homebrew 管系统工具
- 可选 vendor 应用的 shell 与 SSH 初始化保留在用户自有的本地 overlay 中
- Ubuntu / Debian 用 `apt` 管系统工具
- Arch Linux 家族用 `pacman` 管系统工具
- `mise` 管语言运行时
- 语言生态工具用各自原生方式安装
- 整体方案必须轻量、显式、幂等、易维护
