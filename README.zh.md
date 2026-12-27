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
  <a href="#在-docker-中试用">Docker 试用</a> ·
  <a href="#放心试用">放心试用</a> ·
  <a href="docs/README.md">文档</a> ·
  <a href="README.md">English</a>
</p>

<p align="center">
  <img src="docs/assets/demo.gif" alt="一条命令应用 oh-my-devenv：交互式选择工具栈、环境检查通过，以及开箱即用的 Zsh 与锁定版本运行时" width="820">
</p>

## 定位

oh-my-devenv 是一位维护者按个人取舍构建、经 CI 验证的开发基线，覆盖 macOS、Ubuntu / Debian、Arch Linux 和原生 Windows。项目只维护一套当前设计，尽力提供更新。你可以 fork，也可以只借用所需部分。与 Nix、Home Manager、Ansible 和 Dev Containers 的比较见[为什么选 chezmoi + mise](docs/design/00-cross-platform-bootstrap.zh.md)。

## 你会得到什么

- **开箱即用的 Shell** —— macOS 和 Linux 提供带 oh-my-zsh、自动建议、语法高亮和补全的 Zsh，同时托管 Bash 与 zoxide 目录跳转；Windows 提供带 Oh My Posh、fzf 快捷键、zoxide 和补全的 PowerShell。
- **现代 CLI 工具集** —— macOS 和 Linux 预装 ripgrep、fd、bat、fzf、jq、direnv、tmux、shellcheck、shfmt [等工具](bootstrap/manifests/system/)；Windows 通过 WinGet 安装一套较精简的工具集。
- **锁定版本的运行时和工具** —— 通过 [mise](https://mise.jdx.dev/) 管理 Python 和 `uv`，并安装 `pre-commit`。默认启用的 [Node.js 和 Python 工具栈](docs/01-onboarding.md#nodejs-toolchain-and-python-tools)提供 Node.js、`ruff` 和 `basedpyright`。显式开启的 [Go 工具链栈](docs/01-onboarding.md#go-toolchain-stack)提供 Go、golangci-lint、`gopls` 和 `dlv`。
- **一份源码覆盖四平台** —— macOS（Intel 和 Apple Silicon）、Ubuntu / Debian 和 Arch Linux 共用一套模板化基线；原生 Windows 拥有独立的 hook。
- **私密信息留在本地** —— 凭据、私有主机和本机专属设置均存放在[本地 overlay](docs/local-overlay-examples/README.md)中，公开基线可放心克隆。
- **可选桌面基线** —— 首次运行按需选择：安装 Maple Mono NF CN 字体；macOS 和受支持的 Linux 安装 Ghostty，Windows 安装 PowerToys 并配置 Windows Terminal。

## 快速开始

首次运行会询问 Git 姓名和邮箱，以及要安装哪些可选组件。用预设跳过组件选择，或先按[放心试用](#放心试用)中的说明预览改动。

| 预设 | 适用场景 |
| --- | --- |
| `workstation` | 桌面开发机 |
| `server` | 需要默认语言工具栈的无图形界面开发主机 |
| `minimal` | 无需桌面基线或可选工具栈的轻量主机或容器 |

各预设的具体答案见 [`presets.tsv`](bootstrap/manifests/presets.tsv)。额外的语言或工具可放在项目配置或 [mise 本机扩展配置](docs/local-overlay-examples/README.md#mise-machine-local-configuration)中。

### macOS 和 Linux

在可用 `curl` 的 Bash 或 Zsh 中运行。请取消设置 `XDG_CONFIG_HOME`，或将其设为 `$HOME/.config`（必须完全一致，否则安装会停止）。Arch 请先完整升级系统。Linux 安装软件包时会按需请求 `sudo`。

```bash
(script=$(mktemp) || exit; trap 'rm -f "$script"' EXIT; curl -fsSL https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.sh -o "$script" && bash "$script")
```

在 `bash "$script"` 后（最后的 `)` 前）加 `--dry-run` 可预览，首次安装时加 `--preset <preset>` 可指定预设。

<details>
<summary><b>不使用引导脚本，手动安装</b></summary>

**1. 安装 `git`、`curl` 和 `chezmoi`。**

**macOS**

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

**Ubuntu / Debian**

```bash
sudo apt-get update
sudo apt-get install -y git curl
sh -c "$(curl -fsLS https://get.chezmoi.io)" -- -b "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"
command -v git curl chezmoi
```

`merge.conflictstyle = zdiff3` 要求 Git 2.35 或更高版本（Ubuntu 24.04+ 和 Debian 12+ 均满足要求）。

**Arch Linux / Omarchy**

```bash
sudo pacman -Syu --needed git curl chezmoi
command -v git curl chezmoi
```

应用基线前请先完整升级 Arch；引导流程不会刷新软件包数据库，也不会升级整个系统。

确认最后一行打印了每个工具的路径，然后在同一终端执行第 2 步。

**2. 应用基线。**

```bash
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

通过 SSH 克隆时，运行 `chezmoi init --apply --branch stable git@github.com:kangmingxuan/oh-my-devenv.git`。省略 `--branch stable` 会跟踪开发分支 `main`。[Go 工具链栈](docs/01-onboarding.md#go-toolchain-stack)和 [AI agent CLI 工具栈](docs/01-onboarding.md#ai-agent-cli-stack)在交互式安装和所有预设中都默认关闭。AI agent CLI 工具栈包含的工具见 [agent 清单](bootstrap/manifests/ecosystem/agent-clis.txt)。

**3. 检查结果。** 在环境检查汇总中确认出现 `All checks passed.`，然后打开新终端加载工具。

</details>

### 原生 Windows 快速开始

用自己的账户打开**普通权限**的终端，运行 Windows 自带的 PowerShell 或 `pwsh`。WinGet 和 OpenSSH 必须在 `PATH` 上。

```powershell
$s = Join-Path $env:TEMP "oh-my-devenv-install-$([guid]::NewGuid()).ps1"; try { Invoke-WebRequest -UseBasicParsing -ErrorAction Stop https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.ps1 -OutFile $s; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s } finally { Remove-Item -LiteralPath $s -ErrorAction SilentlyContinue }
```

在 `-File $s` 后加 `-DryRun` 可预览，首次安装时加 `-Preset <preset>` 可指定预设。

> [!NOTE]
> - `-ExecutionPolicy Bypass` 仅对安装程序及其子进程生效。
> - 安装程序会按需通过 WinGet 安装 PowerShell，再在 `pwsh` 中继续。机器范围的安装可能触发 UAC 提权提示。
> - 运行前须已在机器范围安装与系统架构匹配的 Microsoft Visual C++ 2015+ Redistributable。
> - [桌面基线](docs/01-onboarding.md#desktop-option)要求 Windows Terminal 在 `PATH` 上，且 `LocalAppData` 未重定向。条件不满足时，请关闭桌面选项，或在 [`presets.tsv`](bootstrap/manifests/presets.tsv) 中选择 `desktopBaseline` 为 `false` 的预设。
> - 如果设备策略阻止脚本、hook、WinGet 源或某个安装程序，请停止操作并联系管理员。

要在 Windows 上构建 Linux 软件？在 WSL 中按 Ubuntu 步骤安装。详见[原生 Windows 和 WSL](docs/01-onboarding.md#native-windows-and-wsl)。

<details>
<summary><b>手动安装 Windows 基线</b></summary>

用 WinGet 安装前置工具。

```powershell
winget install --id Microsoft.PowerShell --exact --source winget
winget install --id Git.Git --exact --source winget --scope user
winget install --id twpayne.chezmoi --exact --source winget
```

打开新的 PowerShell（`pwsh`）会话，确认版本不低于 7.6，再检查命令路径和执行策略。

```powershell
$PSVersionTable.PSVersion
Get-Command git, ssh, chezmoi, winget -CommandType Application
Get-ExecutionPolicy
```

如果找不到 `ssh`，请启用 Windows OpenSSH 客户端可选功能，或将已有 OpenSSH 客户端加入 `PATH`。如需桌面基线，先确认满足上文的前置条件，再应用基线。

```powershell
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

通过 SSH 克隆时，将 URL 换成 `git@github.com:kangmingxuan/oh-my-devenv.git`。省略 `--branch stable` 会跟踪开发分支 `main`。

应用成功后，打开新的 `pwsh` 终端加载提示符和补全。安装内容、备份、检查和卸载见[原生 Windows](docs/01-onboarding.md#native-windows)。

</details>

### 在 Docker 中试用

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

[`minimal` 预设](bootstrap/manifests/presets.tsv)安装 shell、核心 CLI 工具和锁定版本的 Python 与 `uv`，关闭桌面基线和可选工具栈。退出 Zsh 即可移除容器，宿主机上的 dotfiles 和工具保持原样。

### 无人值守初始化

在新主机上以关闭标准输入的方式初始化，将桌面基线和所有可选工具栈设为关闭，再用 `chezmoi diff` 查看改动后运行 `chezmoi apply`。

<details>
<summary><b>查看无人值守初始化命令</b></summary>

安装对应平台的前置工具。将 `<name>` 和 `<email>` 换成你的 Git 作者信息。

```bash
chezmoi init --no-tty --branch stable \
  --promptString 'Git author name=<name>,Git author email address=<email>' \
  --promptBool 'Install desktop baseline=false,Install Go toolchain stack=false,Install Node.js toolchain stack=false,Install Python tools stack=false,Install AI agent CLI stack=false' \
  https://github.com/kangmingxuan/oh-my-devenv.git </dev/null
```

运行前，可将所需工具栈的答案改为 `true`。命名预设见[引导预设](docs/02-reference.md#bootstrap-presets)。

</details>

## 放心试用

- **先预览再写入** —— 为安装程序添加 `--dry-run` 或 `-DryRun`，或运行不带 `--apply` 的 `chezmoi init --branch stable <repo-url>` 再用 `chezmoi diff` 查看改动（差异不含[安装 hook](docs/01-onboarding.md#what-to-expect-during-apply)；若源码目录已存在，`init` 会复用该检出目录，请先检查其远程仓库）。
- **首次应用自动备份** —— 在 macOS 和 Linux 上，首次应用会将受管路径中已有文件的内容复制到 `${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup/<timestamp>/`，跟随符号链接并跳过失效链接（Windows 路径见[原生 Windows](docs/01-onboarding.md#native-windows)）。
- **卸载与恢复均可预览** —— `omd uninstall` 列出可移除的受管文件和引导程序自有目录，加 `--confirm` 后才归档并移除（保留软件包、运行时、`~/.oh-my-zsh` 和首次备份）；`omd restore [<timestamp>]` 预览恢复，加 `--apply` 补回缺失文件（卸载后的恢复命令见[恢复指南](docs/03-maintenance.md#restore-first-run-backups)）。
- **已有 dotfiles 或网络受限** —— 已有其他 dotfiles 配置请先阅读[重置说明](docs/03-maintenance.md#disposable-environment-reset)；镜像和代理配置见[本地 overlay 示例](docs/local-overlay-examples/README.md)。

<details>
<summary><b>从已审阅的本地检出目录运行</b></summary>

在已审阅的检出目录中，运行 `bash bootstrap/install.sh --dry-run --preset '<preset>'` 预览安装。去掉 `--dry-run` 后，脚本会安装缺少的前置工具，检出预览所示的分支，然后执行 `chezmoi init --apply`。

Windows 使用 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File bootstrap\install.ps1 -DryRun -Preset '<preset>'`。移除 `-DryRun` 后执行安装。安装脚本使用 `chezmoi source-path` 输出的目录。该目录不存在时，脚本会克隆所选分支的最新提交。

要应用已审阅的确切提交，请在该目录准备该提交的干净检出，确保当前分支为预览所示分支，且 `origin` 与所选仓库 URL 一致。选项和预设来源见 [bootstrap 参考](docs/02-reference.md#bootstrap-presets)。

</details>

## 工作原理

```mermaid
flowchart LR
    A["首次 chezmoi init --apply"] --> B["渲染 dotfiles"]
    B --> C["安装各层<br/>软件包 · shell · mise 运行时 · 工具"]
    C --> D["环境检查"]
    D --> E["All checks passed."]
```

chezmoi 先渲染 dotfiles，再按顺序运行 hook，读取软件包和工具清单以及受管的 mise 配置。每次应用都会运行最终的环境检查，详见[入门指南](docs/01-onboarding.md)。

## 常用命令

| 任务 | 命令 |
| --- | --- |
| 拉取并应用所跟踪分支的更新 | `omd update` |
| 编辑本地源码或配置后重新应用 | `chezmoi apply` |
| 检查环境，不改动文件。加 `--format json` 可获取[结构化输出](docs/02-reference.md#structured-environment-check)。 | `omd check` |
| 打印供 AI agent 使用的排障流程 | `omd doctor` |
| 查看源码、配置、目标目录和备份路径 | `omd where` |
| 列出本地 overlay 及其状态。用 `omd overlay import <source>` 预览[不含密钥的 overlay 包](docs/local-overlay-examples/README.md#import-an-overlay-pack)。 | `omd overlay list` |
| 预览基线卸载 | `omd uninstall` |
| 预览或恢复首次备份 | `omd restore [<timestamp>] [--apply]` |

`omd update` 跟踪当前分支的上游。`stable` 接收标签发布，`main` 接收开发更新。`omd` 不可用时，运行 `chezmoi update`。跨版本升级前，尤其是跨主版本时，请先查看 [CHANGELOG.md](CHANGELOG.md) 和[升级清单](docs/03-maintenance.md#upgrade-checklist)。所有选项见[日常命令](docs/02-reference.md#day-to-day-commands)。

## 文档

- [入门指南](docs/01-onboarding.md) —— 提示项、hook 顺序、成功信号和故障排查。
- [何时维护自己的分叉](docs/forking.md) —— 选择 overlay 包或独立基线。
- [本地 overlay 示例](docs/local-overlay-examples/README.md) —— 存放私有和机器专属值的模板。
- [文档地图](docs/README.md) —— 所有指南的入口。
- [贡献指南](CONTRIBUTING.md) —— 范围规则和密钥卫生。
- [安全策略](.github/SECURITY.md) —— 信任模型、引导安全和漏洞报告。
- [更新日志](CHANGELOG.md) —— 按版本记录用户可见的变化。

## 许可证

基于 [MIT 许可证](LICENSE) 发布。
