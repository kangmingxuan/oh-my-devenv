# 受限网络与 overlay 包

状态：已在 v0.16.0 实现。

维护者于 2026-12-12 批准分六批实施的路线图，并于 2026-12-14 确定 E1–E4。
受托的设计负责方在评审后采纳了下述镜像范围。本文记录已发布的设计。

## 目标和现状

在 Unix 和 Windows 上支持经过审阅的非秘密引导设置。支持部分 GitHub 镜像，
以及无需 fork 即可复用经过审阅的本地配置。首次检出和秘密配置保持显式操作。

[Overlay 清单](../../bootstrap/manifests/local-overlays.tsv)为两个平台声明
`bootstrap_env`。[Unix 通用辅助脚本](../../bootstrap/scripts/common.sh)从清单解析路径，
再将文件按数据解析。[XDG 辅助程序](../../dot_local/share/oh-my-devenv/xdg.sh)
负责另行加载 shell overlay。
[Windows 加载器](../../bootstrap/windows/bootstrap-env.ps1)使用相同的数据契约。
[Unix](../../bootstrap/install.sh) 和 [Windows](../../bootstrap/install.ps1)
安装器在已有配置时执行 `chezmoi apply`，首次安装时执行 `chezmoi init --apply`。

Unix 的 [Zsh 资源安装器](../../bootstrap/scripts/install-oh-my-zsh-assets.sh)和
[字体安装器](../../bootstrap/scripts/install-maple-mono-font.sh)遵循下述镜像与精确 URL
规则。[Windows 字体适配器](../../bootstrap/windows/desktop.ps1)遵循同样的字体 URL
规则，并检查归档摘要。[Unix](../../bootstrap/scripts/omd.sh) 和
[Windows](../../bootstrap/windows/omd.ps1) 分派器提供 overlay list、init、import
和独立的 restore 操作。

在设计基线 `ad78ec3`，该 overlay 仅支持 Unix，并作为 shell 代码加载。
入口安装器可能对已有配置重新执行 init。

## 已决定的契约

### 引导设置与镜像

- E1 为两个平台定义一个仅含数据的 `bootstrap.env`。
- [`bootstrap-env.tsv`](../../bootstrap/manifests/bootstrap-env.tsv)定义允许的键、
  类型和平台。解析器校验清单，并按类型校验每个值。
- 只接受严格的字面量 `KEY=VALUE` 数据。拒绝未知键、引号、`export` 和展开。
  不得 source 或执行该文件。应用任何值之前先校验整个文件。
- 已声明的文件值优先于进程值。两者都未提供值时使用工具默认值。
  拒绝并保留不支持或格式错误的状态，指出路径和恢复步骤。诊断不得暴露值。
- [v0.16.0 变更记录](../../CHANGELOG.md#0160---2026-12-14)记录了如何手动迁移
  `export KEY='value'` 等 shell 格式的设置。
- 受托的设计负责方决定将 Windows 加载器与 `bootstrap/windows/common.ps1`
  和部署到目标机器的 `dot_config/oh-my-devenv/powershell/environment.ps1` 分开。
  加载器在相关 hook 操作期间应用设置，随后恢复进程原有的值。
- `DOTFILES_GITHUB_BASE_URL` 只覆盖检出后由仓库管理的 GitHub 资源：
  Oh My Zsh 核心和插件，以及 Maple Mono release。精确的
  `DOTFILES_OH_MY_ZSH_GIT_URL` 和 `DOTFILES_MAPLE_MONO_URL` 优先于 base。
  没有覆盖时使用原 URL。
- Windows 也接受 `DOTFILES_MAPLE_MONO_URL`，并保留归档完整性检查。
  该契约不保证离线安装，也不镜像其他厂商或包管理器。
- 首次检出使用显式的 `--repo` 或 `-Repo`。GitHub 资源 base 不选择源码仓库。
- E4 修改 [D6](04-omd-cli-and-bootstrap.zh.md#所有者决定) 中已有 chezmoi 配置的路径。两个入口安装器在此情况下
  执行 `chezmoi apply`，不重新 init。仅首次安装执行 init。预设仍只用于首次 init。
  手动重新 init 会丢弃手工添加的 `scriptEnv`。

### Overlay 导入

- E2 接受本地目录或 HTTPS Git 仓库。默认预览。执行时只填补缺失目标，
  不覆盖冲突。
- 远程执行必须提供 `--commit <full SHA>`，且该值必须等于预览时显示的 HEAD。
  HEAD 变化后必须重新预览。commit 标识内容，不能认证作者。
- E3 用槽位 ID 命名包内容。根目录文件使用精确槽位 ID。glob 槽位使用同名目录，
  其中包含叶子文件。包不含 manifest。目标路径由已安装检出的
  `bootstrap/manifests/local-overlays.tsv` 解析。
- 拒绝秘密槽位。写入前校验包结构和目标安全性。保留冲突或不支持的状态，
  并告知操作者如何检查。校验和写入行为见 [overlay 包契约](../local-overlay-examples/README.md#import-an-overlay-pack)。
  契约适用于单个目标文件，不保证整批操作的原子性。
- 导入的 overlay 可能包含可执行配置。执行前审阅本地文件或固定的远程 commit。
  槽位有效不代表内容可信。导入不授权执行导入的代码。

### Fork

PR 5.2 增加了 [fork 指南](../forking.md)和可执行的检出 owner 检查。指南说明
何时使用 overlay，以及 fork 所有者需要更新哪些内容。检查从检出输入推导预期的
owner。测试使用合成的 owner 覆盖过期引用和 fork 变更。

## 失败、所有权与重跑

P1 要求每个输入只有一个当前契约。使用或修改前拒绝无效数据。不得自动转换旧
shell 文件或覆盖现有 overlay。P2 由引导设置清单定义允许的环境键。Overlay 清单
定义槽位。现有负责方和适配器提供 URL 组成部分。消费者和测试必须使用这些来源。

[Unix 共享哈希 partial](../../.chezmoitemplates/common-bootstrap-hashes)
和 [Windows 引导设置哈希 partial](../../.chezmoitemplates/windows-bootstrap-env-hashes)
包含各自加载器依赖的源码文件。[`.chezmoiscripts`](../../.chezmoiscripts)
中的相关 hook 使用这些哈希，因此源码变更可能重跑选中的安装器。修改用户自有
的数据文件后，请按[重跑安装器的步骤](../local-overlay-examples/README.md#bootstrap-settings)操作。

## 验证与顺序

| 步骤 | 范围与验收 |
| --- | --- |
| FU-1 | 维护者决定先用独立 PR 修复现有 Unix 输入安全问题。验证不安全文件类型在使用前失败。 |
| PR 5.1 | 实现 E1、镜像范围、Windows 字体覆盖和 E4。测试双平台解析器、无效输入、优先级、平台选择、安全诊断、已有配置的安装器行为和相关 hook 重跑。 |
| PR 5.2 | 实现 E2–E3、fork 指南和检查。测试本地输入、固定的远程输入、HEAD 变化、秘密拒绝、不安全路径、冲突保留、预览不写目标和发布失败。 |

失败测试使用合成输入和 fixture。对受影响的实现运行 Bash 3.2 冒烟测试和 Windows 测试。
在目标平台验证实际 Windows 加载和规定的 CI 检查。维护者在 R1 中安排受限网络和
overlay 工作完成后发布 v0.16.0。发布流程要求发布 PR、带注解的标签和 stable 快进。

## 其他方案

维护者选择允许列表，而非接受任意环境键；选择文件优先于进程；选择同时支持固定的
远程导入和本地输入，并拒绝秘密槽位。受托的设计负责方采纳了仅镜像检出后资源的
方案。另一个方案从镜像 base 推导首次检出。这些选择减少隐式输入，并保留明确的审阅边界。维护者选择槽位
ID 而非包 manifest。维护者也选择已有配置时执行 apply 而不重新 init；自动重新 init
可能丢失手工添加的 `scriptEnv`。
