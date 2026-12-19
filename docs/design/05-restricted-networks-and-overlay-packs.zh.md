# 受限网络与 overlay 包

状态：已在 v0.16.0 实现。

所有者于 2026-12-12 批准六个 Wave 的路线图，并于 2026-12-14 锁定 E1–E4。
Tech Lead 采纳了下述镜像范围。设计咨询提供输入，并非决定。本文描述目标契约；
实现发布前以当前行为为准。

## 目标和现状

在 Unix 和 Windows 上支持经过审阅的非秘密引导设置。支持部分 GitHub 镜像，
以及无需 fork 即可复用经过审阅的本地配置。首次检出和秘密配置保持显式操作。

在基线 `ad78ec3`，[overlay 清单](../../bootstrap/manifests/local-overlays.tsv)
仅为 Unix 声明 `bootstrap_env`。[Unix common](../../bootstrap/scripts/common.sh)
定位该文件，[XDG 辅助程序](../../dot_local/share/oh-my-devenv/xdg.sh)将其作为
shell 代码加载。[Unix](../../bootstrap/install.sh) 和
[Windows](../../bootstrap/install.ps1) 安装器在已有配置且未请求预设时也调用
`chezmoi init --apply`。[Unix Zsh 资源安装器](../../bootstrap/scripts/install-oh-my-zsh-assets.sh)
支持核心仓库的精确 URL 覆盖，并从 GitHub 构造插件 URL。
[Unix 字体安装器](../../bootstrap/scripts/install-maple-mono-font.sh)支持精确 URL 覆盖。
[Windows 字体适配器](../../bootstrap/windows/desktop.ps1)从字体清单构造 URL 并检查归档摘要。
[Unix 分派器](../../bootstrap/scripts/omd.sh)和
[Windows 分派器](../../bootstrap/windows/omd.ps1)提供 overlay list、init 和独立的 restore。

## 已决定的契约

### 引导设置与镜像

- E1 为两个平台定义一个仅含数据的 `bootstrap.env`。将清单中的
  `bootstrap_env` 平台改为 `both`。
- 新的 `bootstrap/manifests/bootstrap-env.tsv` 拥有允许的键、类型和平台。
  按类型校验清单和每个值。具体条目和类型语法由实现确定。
- 只接受严格的字面量 `KEY=VALUE` 数据。拒绝未知键、引号、`export` 和展开。
  不得 source 或执行该文件。应用任何值之前先校验整个文件。
- 已声明的文件值优先于进程值。两者都未提供值时使用工具默认值。
  拒绝并保留不支持或格式错误的状态，指出路径和恢复步骤。诊断不得暴露值。
- 现有 `export KEY='value'` 等 shell 格式文件需要手动迁移。
  行为发布时在 `CHANGELOG.md` 记录升级影响。
- Windows 为相关进程加载相同数据。Tech Lead 采纳的约束是加载器不修改 `bootstrap/windows/common.ps1` 或
  `dot_config/oh-my-devenv/powershell/environment.ps1`。加载位置和进程生命周期由实现确定。
- `DOTFILES_GITHUB_BASE_URL` 只覆盖检出后由仓库管理的 GitHub 资源：
  Oh My Zsh 核心和插件，以及 Maple Mono release。精确的
  `DOTFILES_OH_MY_ZSH_GIT_URL` 和 `DOTFILES_MAPLE_MONO_URL` 优先于 base。
  没有覆盖时使用原 URL。
- Windows 也接受 `DOTFILES_MAPLE_MONO_URL`，并保留归档完整性检查。
  该契约不保证离线安装，也不镜像其他厂商或包管理器。
- 首次检出使用显式的 `--repo` 或 `-Repo`。GitHub 资源 base 不选择源码仓库。
- E4 修改 Wave 4 D6 中已有 chezmoi 配置的路径。两个入口安装器在此情况下
  执行 `chezmoi apply`，不重新 init。仅首次安装执行 init。预设仍只用于首次 init。
  文档须说明手动重新 init 会丢弃手工添加的 `scriptEnv`。

### Overlay 导入

- E2 接受本地目录或 HTTPS Git 仓库。默认预览。执行时只填补缺失目标，
  不覆盖冲突。
- 远程执行必须提供 `--commit <full SHA>`，且该值必须等于预览时显示的 HEAD。
  HEAD 变化后必须重新预览。commit 标识内容，不能认证作者。
- E3 用槽位 ID 命名包内容。根目录文件使用精确槽位 ID。glob 槽位使用同名目录，
  其中包含叶子文件。包不含 manifest。目标路径由已安装检出的
  `bootstrap/manifests/local-overlays.tsv` 解析。
- 拒绝秘密槽位。写入前校验包结构和目标安全性。保留冲突或不支持的状态，
  并告知操作者如何检查。详细校验和发布机制由实现确定；没有证据时不得承诺批量原子恢复。
- 导入的 overlay 可能包含可执行配置。执行前审阅本地文件或固定的远程 commit。
  槽位有效不代表内容可信。导入不授权执行导入的代码。

### Fork

PR 5.2 增加 `docs/forking.md` 和可执行的 owner 字符串检查。说明何时使用
overlay，以及 fork 所有者需要更新的内容。从仓库的所属输入推导检查所需的
检出 owner。测试过期引用和 fork 变更，不依赖固定 owner 字符串。具体扫描边界由实现确定。

## 失败、所有权与重跑

P1 要求每个输入只有一个当前契约。使用或修改前拒绝无效数据。不得自动转换旧
shell 文件或覆盖现有 overlay。P2 由新清单拥有允许的环境键，由现有清单拥有
overlay 成员，由现有拥有方和适配器管理 URL 组成部分。消费者和测试必须跟随各自的拥有方。

在该基线，[Unix 共享哈希 partial](../../.chezmoitemplates/common-bootstrap-hashes)
包含 common 代码和 overlay 清单。[`.chezmoiscripts`](../../.chezmoiscripts)
中的 Hook 20、22、25、30、40、50 和 51 引用该 partial，并受平台和选择条件约束。
因此共享代码变更可能重跑选中的安装器。Windows Hook 20、22、30、40、50 和 51 模板也对 common 和
environment 辅助程序计算哈希。保持这两个 Windows 辅助程序不变。实现必须声明并测试
加载器的实际哈希依赖。不能假定仅修改用户数据文件就会重跑已成功的 onchange hook；
文档须说明直接恢复和重跑步骤。

## 验证与顺序

| 步骤 | 范围与验收 |
| --- | --- |
| FU-1 | 所有者决定先用独立 PR 修复现有 Unix 输入安全问题。验证不安全文件类型在使用前失败。 |
| PR 5.1 | 实现 E1、镜像范围、Windows 字体覆盖和 E4。测试双平台解析器、无效输入、优先级、平台选择、安全诊断、已有配置的安装器行为和相关 hook 重跑。 |
| PR 5.2 | 实现 E2–E3、fork 指南和检查。测试本地输入、固定的远程输入、HEAD 变化、秘密拒绝、不安全路径、冲突保留、预览不写目标和发布失败。 |

失败测试使用合成输入和 fixture。对受影响的实现运行 Bash 3.2 冒烟测试和 Windows 测试。
在目标平台验证实际 Windows 加载和规定的 CI 检查。根据所有者的 R1，Wave 5 后发布
v0.16.0；发布 PR、带注解的标签和 stable 快进仍是独立的发布操作。

## 其他方案

所有者选择允许列表，而非接受任意环境键；选择文件优先于进程；选择同时支持固定的
远程导入和本地输入；并拒绝秘密槽位。Tech Lead 采纳仅镜像检出后资源的范围，而非从
镜像 base 推导首次检出。这些选择减少隐式输入，并保留明确的审阅边界。所有者选择槽位
ID 而非包 manifest。所有者也选择已有配置时执行 apply 而不重新 init；自动重新 init
可能丢失手工添加的 `scriptEnv`。
