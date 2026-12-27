<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo-dark.svg">
    <img src="docs/assets/logo-light.svg" alt="oh-my-devenv" width="420">
  </picture>
</p>

<p align="center">
  <strong>一条命令，把全新机器变成开箱即用的开发环境。</strong><br>
  macOS · Ubuntu / Debian · Arch Linux · 原生 Windows —— 由 <a href="https://www.chezmoi.io/">chezmoi</a> 统一管理
</p>

<p align="center">
  <a href="https://github.com/kangmingxuan/oh-my-devenv/actions/workflows/ci.yml"><img src="https://github.com/kangmingxuan/oh-my-devenv/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/platforms-macOS%20%7C%20Linux%20%7C%20Windows-informational" alt="平台：macOS、Linux、Windows">
</p>

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#你会得到什么">你会得到什么</a> ·
  <a href="#放心试用">放心试用</a> ·
  <a href="docs/README.md">文档</a> ·
  <a href="README.md">English</a>
</p>

<p align="center">
  <img src="docs/assets/demo.gif" alt="一条命令应用 oh-my-devenv：交互式选择工具栈、环境检查通过，以及开箱即用的 Zsh 与锁定版本运行时" width="820">
</p>

## 定位

oh-my-devenv 是由一位维护者按个人取舍构建的基线，经 CI 验证，覆盖 macOS、Ubuntu / Debian、Arch Linux 和原生 Windows。项目只维护一套当前设计，尽力提供更新。你可以 fork，也可以只借用所需部分。与 Nix、Home Manager、Ansible 和 Dev Containers 的比较见[为什么选 chezmoi + mise](docs/design/00-cross-platform-bootstrap.zh.md)。

## 你会得到什么

<table>
  <tr>
    <td width="50%" valign="top"><strong>一条命令</strong><br>安装脚本补齐缺少的前置工具，并在首次安装时执行 <code>chezmoi init --apply</code>。Apply 通过有序 hook 安装所选层，最后运行环境检查。</td>
    <td width="50%" valign="top"><strong>一份来源，覆盖受支持的平台</strong><br>macOS（Intel 和 Apple Silicon）、Ubuntu / Debian 与 Arch Linux 共用一套模板化基线。原生 Windows 有自己的 hook。</td>
  </tr>
  <tr>
    <td valign="top"><strong>锁定版本的运行时</strong><br>通过 <a href="https://mise.jdx.dev/">mise</a> 管理 Python 和 uv，并安装 <code>pre-commit</code>。默认开启的 <a href="docs/01-onboarding.md#go-toolchain-stack">Go</a>、<a href="docs/01-onboarding.md#nodejs-toolchain-and-python-tools">Node.js 和 Python 工具栈</a>提供 Go、golangci-lint、<code>gopls</code>、<code>dlv</code>、Node.js、<code>ruff</code> 和 <code>basedpyright</code>。</td>
    <td valign="top"><strong>顺手的 shell</strong><br>macOS 和 Linux：Zsh 带 oh-my-zsh、自动建议、语法高亮和生成的补全，macOS 和 Linux 也管理 Bash，并提供 zoxide 目录跳转。Linux 还提供 Bash 补全和 fzf Bash 集成。Windows：PowerShell 带 Oh My Posh、fzf 快捷键、zoxide 目录跳转和补全。</td>
  </tr>
  <tr>
    <td valign="top"><strong>现代 CLI 工具箱</strong><br>macOS 和 Linux：ripgrep、fd、bat、fzf、jq、direnv、tmux、shellcheck、shfmt 等。Windows 安装一套较小的 WinGet 工具。</td>
    <td valign="top"><strong>私密信息留在本地</strong><br>凭据、私有主机和机器专属值放在本地 overlay 中，公开基线可以放心克隆。</td>
  </tr>
  <tr>
    <td valign="top"><strong>可选桌面基线</strong><br>支持桌面基线的平台安装 Maple Mono NF CN。macOS 和受支持的 Linux 安装 Ghostty。Windows 安装 PowerToys 和 Windows Terminal 设置。首次运行时选择一次即可。</td>
    <td valign="top"><strong>有备份，可移除</strong><br>首次 apply 会备份受管路径上已有文件的内容。卸载脚本先预览它可能移除的文件和目录，确认后再移除。</td>
  </tr>
</table>

## 快速开始

**macOS 和 Linux 一键安装**

在可用 `curl` 的 Bash 或 Zsh 终端中运行。

```bash
(script=$(mktemp) || exit; trap 'rm -f "$script"' EXIT; curl -fsSL https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.sh -o "$script" && bash "$script")
```

在 `bash "$script"` 后加 `--dry-run` 可以预览安装计划，也可以先下载脚本，检查后再运行。首次安装可加 `--preset <preset>` 选择预设。

**原生 Windows 一键安装**

在 Windows 自带的 PowerShell 或 `pwsh` 中运行。WinGet 和 OpenSSH 须位于 `PATH` 上。

```powershell
$s = Join-Path $env:TEMP "oh-my-devenv-install-$([guid]::NewGuid()).ps1"; try { Invoke-WebRequest -UseBasicParsing -ErrorAction Stop https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.ps1 -OutFile $s; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s } finally { Remove-Item -LiteralPath $s -ErrorAction SilentlyContinue }
```

在 `-File $s` 后加 `-DryRun` 可以预览安装计划。也可加 `-Preset <preset>` 选择首次安装预设。`-ExecutionPolicy Bypass` 仅对安装程序进程及其子进程生效。需要时，安装脚本会通过 WinGet 安装 PowerShell，并在 `pwsh` 中继续。

请在当前用户账户的非提权终端中启动（不要使用“以管理员身份运行”）。在机器范围安装 PowerShell 时，系统可能提示 UAC 提权。架构匹配的 Visual C++ 2015+ Redistributable 必须已在机器范围安装。如果缺少该组件，或者设备策略阻止脚本或 WinGet，请联系管理员。Windows 桌面基线的前提条件见[桌面选项说明](docs/01-onboarding.md#desktop-option)。如果无法通过 `PATH` 找到 Windows Terminal，或者 LocalAppData 已重定向，请在交互式安装时关闭桌面选项，或选择关闭桌面基线的预设。

桌面开发机选 `workstation`，需要默认语言工具栈的无图形界面开发主机选 `server`，轻量主机或容器选 `minimal`，后者关闭桌面基线和可选工具栈。各预设的具体答案见 [`presets.tsv`](bootstrap/manifests/presets.tsv)。通过项目配置或 [mise 本机扩展配置](docs/local-overlay-examples/README.md#mise-machine-local-configuration)添加内置栈之外的语言或工具。

### 从已审阅的检出目录运行

在已审阅的检出目录中，运行 `bash bootstrap/install.sh --dry-run --preset '<preset>'`
预览安装。移除 `--dry-run` 后，脚本安装缺少的前置工具、检出预览中的分支并执行
`chezmoi init --apply`。Windows 使用
`powershell.exe -NoProfile -ExecutionPolicy Bypass -File bootstrap\install.ps1 -DryRun -Preset '<preset>'`；移除
`-DryRun` 后执行安装。安装脚本默认使用 `chezmoi source-path` 输出的目录，该目录不存在时会克隆所选分支的最新提交。要应用你已审阅的确切提交，请在该目录准备该提交的干净检出、切到所选分支，并确保检出目录的 `origin` 与所选仓库 URL 一致。选项和预设见 [bootstrap 参考](docs/02-reference.md#bootstrap-presets)。

- **已有 dotfiles** → [放心试用](#放心试用)介绍如何在 apply 前检查改动。
- **无桌面的虚拟机、SSH 会话或无人值守服务器** → [无人值守初始化](#无人值守初始化)。

如需手动安装，请按对应平台的步骤操作。

### macOS 和 Linux

**1. 安装 `git`、`curl` 和 `chezmoi`。**

<details>
<summary><b>macOS</b></summary>

```bash
if ! command -v brew >/dev/null 2>&1; then
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
if [[ -x /opt/homebrew/bin/brew ]]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
  eval "$(/usr/local/bin/brew shellenv)"
fi
brew install git curl chezmoi
command -v git curl chezmoi
```

</details>

<details>
<summary><b>Ubuntu / Debian</b></summary>

```bash
sudo apt-get update
sudo apt-get install -y git curl
sh -c "$(curl -fsLS https://get.chezmoi.io)" -- -b "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"
command -v git curl chezmoi
```

受管的 `merge.conflictstyle = zdiff3` 默认值要求 Git 2.35 及以上（Ubuntu 24.04+ 与 Debian 12+ 均满足此要求）。

</details>

<details>
<summary><b>Arch Linux / Omarchy</b></summary>

```bash
sudo pacman -Syu --needed git curl chezmoi
command -v git curl chezmoi
```

apply 之前请先把 Arch 完整升级。引导过程不会刷新软件包数据库，也不会升级整个系统。

</details>

最后一行为 `git`、`curl` 和 `chezmoi` 各打印出一个路径后，再继续。请在同一个终端里执行第 2 步。

> [!IMPORTANT]
> 不要设置 `XDG_CONFIG_HOME`，或者把它设为 `$HOME/.config`。其他任何值都会让 apply 停止。

**2. 应用基线。**

```bash
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

如果通过 SSH 克隆，运行 `chezmoi init --apply --branch stable git@github.com:kangmingxuan/oh-my-devenv.git`。省略 `--branch stable` 会跟踪开发分支 `main`。chezmoi 会询问你的 Git 姓名和邮箱，再询问是否安装桌面基线、Go 工具链、Node.js 工具链、Python 工具和 AI agent CLI。交互式初始化和 [`presets.tsv`](bootstrap/manifests/presets.tsv) 中的每个预设都默认关闭 AI agent CLI 工具栈。`Install AI agent CLI stack` 安装 Codex CLI、Claude Code、Antigravity CLI 和 `herdr-core`。在受支持的桌面上，同时开启桌面基线即可安装 Herdr 图形界面（`herdr-app`）。Windows ARM64 跳过两项 Herdr 工具，Intel Mac 仅跳过图形界面。详见 [agent 清单](bootstrap/manifests/ecosystem/agent-clis.txt)。在 Linux 上，安装系统软件包的步骤会请求 `sudo`。

**3. 看到成功信号。** 在环境检查的汇总里找到 `All checks passed.`。打开一个新终端，让 shell 加载新安装的工具。

### 原生 Windows 快速开始

<details>
<summary><b>展开 Windows 步骤</b></summary>

用 winget 安装前置工具：

```powershell
winget install --id Microsoft.PowerShell --exact --source winget
winget install --id Git.Git --exact --source winget --scope user
winget install --id twpayne.chezmoi --exact --source winget
```

WinGet 的 mise 包要求在机器范围安装架构匹配（x64 或 ARM64）的 Microsoft Visual C++ 2015+ Redistributable。缺少时，请设备管理员在 apply 前安装。

打开一个新的 PowerShell（`pwsh`）会话。确认版本不低于 7.6，并且 Git、OpenSSH、chezmoi 和 winget 都在 `PATH` 中：

```powershell
$PSVersionTable.PSVersion
Get-Command git, ssh, chezmoi, winget -CommandType Application
Get-ExecutionPolicy
```

如果缺少 `ssh`，请启用 Windows 的 OpenSSH 客户端可选功能，或者把已有的 OpenSSH 客户端加入 `PATH`。桌面基线要求 Windows Terminal 在 `PATH` 中。然后执行 apply：

```powershell
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

通过 SSH 克隆时，将地址替换为 `git@github.com:kangmingxuan/oh-my-devenv.git`。省略 `--branch stable` 会跟踪开发分支 `main`。

apply 成功后，打开一个新的 `pwsh` 终端，加载提示符和补全。如果设备策略阻止了 hook、`winget` 源或某个安装程序，请停下来联系设备管理员。apply 安装的内容、备份、检查和卸载见 [Native Windows](docs/01-onboarding.md#native-windows)。

</details>

要在 Windows 上构建 Linux 软件？请改为在 Ubuntu WSL 发行版中执行 macOS 和 Linux 的步骤。怎么选见 [Native Windows and WSL](docs/01-onboarding.md#native-windows-and-wsl)。

### 无人值守初始化

先安装对应平台的前置工具。将 `<name>` 和 `<email>` 换成你的 Git 作者信息。
在新机器上运行以下命令，以关闭标准输入的方式初始化。桌面基线和所有工具栈提示均回答 `false`。
有关命名预设，请参阅[引导预设](docs/02-reference.md#bootstrap-presets)。

```bash
chezmoi init --no-tty --branch stable \
  --promptString 'Git author name=<name>,Git author email address=<email>' \
  --promptBool 'Install desktop baseline=false,Install Go toolchain stack=false,Install Node.js toolchain stack=false,Install Python tools stack=false,Install AI agent CLI stack=false' \
  https://github.com/kangmingxuan/oh-my-devenv.git </dev/null
```

需要哪个工具栈，就把对应的答案改成 `true`。用 `chezmoi diff` 检查改动，
再运行 `chezmoi apply` 安装所选配置。

## 放心试用

### 在临时容器中试用

```bash
docker run --rm -it ubuntu:26.04 bash -ec '
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl
  s=$(mktemp)
  trap '\''rm -f "$s"'\'' EXIT
  curl -fsSL https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.sh -o "$s"
  bash "$s" --preset minimal --name "Demo User" --email demo@example.invalid
  zsh -i
'
```

[`minimal` 预设](bootstrap/manifests/presets.tsv)安装 shell、核心 CLI 工具和锁定版本的 Python 与 uv，不安装桌面基线或可选工具栈。退出 Zsh 后容器会被移除，宿主机的 dotfiles 和工具保持原样。

### 预览、卸载和恢复

以下命令适用于 macOS 和 Linux。原生 Windows 的备份路径、检查和卸载见 [Native Windows](docs/01-onboarding.md#native-windows)。

- **先预览。** 在还没有 chezmoi 源码的机器上，运行不带 `--apply` 的 `chezmoi init --branch stable <仓库地址>`，再用 `chezmoi diff` 查看文件改动。准备好后运行 `chezmoi apply`。如果 chezmoi 源码目录里已经有 Git 仓库，`init` 会沿用它；继续之前先确认这个仓库和它的 remote。diff 不包含安装 hook；hook 的作用见 [hook 列表](docs/01-onboarding.md#what-to-expect-during-apply)。
- **原有文件会备份。** 首次 apply 会把受管路径上已有文件的内容复制到 `${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup/<timestamp>/`。它会跟随符号链接，跳过失效的链接。
- **预览卸载。** 运行 `omd uninstall` 或 `bash "$(chezmoi source-path)/bootstrap/scripts/uninstall.sh"`，列出待移除的受管文件和引导程序自有目录。检查列表后，加上 `--confirm` 将它们归档并移除。卸载会保留已安装的软件包、运行时、`~/.oh-my-zsh` 和首次 apply 的备份。
- **恢复首次备份。** 运行 `omd restore [<timestamp>]` 预览。确认后加上 `--apply` 补回缺失文件。卸载后，使用卸载输出中从保留源码直接执行的恢复命令。详见[首次备份恢复](docs/03-maintenance.md#restore-first-run-backups)。
- **已经有别的 dotfiles 配置？** apply 之前先读[重置说明](docs/03-maintenance.md#disposable-environment-reset)。在受限网络中，从[本地 overlay 示例](docs/local-overlay-examples/README.md)开始。

## 工作原理

```mermaid
flowchart LR
    A["首次 chezmoi init --apply"] --> B["渲染 dotfiles"]
    B --> C["安装各层<br/>软件包 · shell · mise 运行时 · 工具"]
    C --> D["环境检查"]
    D --> E["All checks passed."]
```

chezmoi 先渲染 dotfiles，再运行有序 hook。hook 从 `bootstrap/manifests/` 读取软件包和工具清单，从受管的 mise 配置读取运行时。每次 apply 都会运行最后的检查。[onboarding 指南](docs/01-onboarding.md)逐个介绍每个 hook。

## 常用命令

| 任务 | 命令 |
| --- | --- |
| 使用已保存的配置更新当前安装 | `omd update` |
| 升级现有安装 | 阅读[发布说明](CHANGELOG.md)，并按[升级清单](docs/03-maintenance.md#upgrade-checklist)操作。如果 `omd` 不可用，请使用 `chezmoi update`。 |
| 编辑本地源码后重新应用 | `chezmoi apply` |
| 检查环境，不应用配置也不安装工具 | `omd check` |
| 获取[结构化检查报告](docs/02-reference.md#structured-environment-check) | `omd check --format json` |
| 打印供代理使用的排障流程 | `omd doctor` |
| 查看源码、配置、目标目录和首次备份路径 | `omd where` |
| 查看本地覆盖项及其状态 | `omd overlay list` |
| 预览[不含密钥的 overlay 包](docs/local-overlay-examples/README.md#import-an-overlay-pack) | `omd overlay import <source>` |
| 预览卸载 | `omd uninstall` |
| 预览或恢复首次 apply 保存的文件 | `omd restore [<timestamp>] [--apply]` |

`omd update` 跟踪当前分支的上游。`stable` 接收标签发布，`main` 接收开发更新。参见[命令参考](docs/02-reference.md#day-to-day-commands)和 [CHANGELOG.md](CHANGELOG.md)。

跨主版本更新前，请先阅读 [CHANGELOG.md](CHANGELOG.md)。

## 文档

- [Onboarding](docs/01-onboarding.md) —— 提示项、hook 顺序、成功信号和故障排查。
- [何时维护自己的分叉](docs/forking.md) —— 选择 overlay 包或独立基线。
- [本地 overlay 示例](docs/local-overlay-examples/README.md) —— 存放私有和机器专属值的模板。
- [文档地图](docs/README.md) —— 所有指南的入口。
- [贡献指南](CONTRIBUTING.md) —— 范围规则和密钥卫生。
- [安全策略](.github/SECURITY.md) —— 信任模型、引导安全和漏洞报告。
- [更新日志](CHANGELOG.md) —— 按版本记录用户可见的变化。

## 许可证

基于 [MIT 许可证](LICENSE) 发布。
