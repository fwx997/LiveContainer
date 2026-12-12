# 汉化分支维护说明

更新于 2026-12-12。本页记录 `fwx997/LiveContainer` 当前分支的源码结构和恢复要点；完整运维流程见工作区根目录 `AI_MANUAL.md`，历次交付和验收收据见 `artifacts/HISTORY.md`。

## 源码与安装包状态

交付构建号使用交付日期和连续主序号。以已发布版本为准，CI 重试不跳号。历史版本 `.97.2` 是一次指定版本，后续沿用主序号递增规则。

`20261212.121` 修复了 Open Minis 重装时把连接被拒绝误判为 VPN 已连通的问题。返回前台和配对后会复查连接，优先复用已有的配对服务。三款原生应用沿用 `.120`，仅更新宿主和五个扩展的构建号。恢复这一版时须使用含新版独立安装核心的完整 ZIP。

| 项目 | 当前记录 |
|---|---|
| LiveContainer 编译提交 | `d9517ee2fdc3a891de9da6236c876bee0512a9b2`，分支 `codex/upstream-package-20261121` |
| LiveContainer 上游基线 | `5e25b29094b47cce3112de078d5cf63ac363bb8d`，3.8.15 |
| 配套 SideStore | `f19f48d0bcc59f0c4c4df8120d4090cd972c0f9b`，分支 `codex/upstream-build-20261121` |
| SideInstaller 原生应用 | 2.5.0，`cdcc11fd8d3d675bb665374c39c2749b3731e5c1`，分支 `codex/certificate-reuse-20261122` |
| Open Minis 安装核心 | `0.22.1-triple.17`，同一分支的 `5712b689223dc377c01c2e8eaae5c1eb59a3a667`，[构建 48937390080](https://github.com/fwx997/SideInstaller/actions/runs/48937390080) |
| 原生组合构建 | [LiveContainer-CI 48926219616](https://github.com/fwx997/LiveContainer-CI/actions/runs/48926219616)，构建 `20261212.120` |
| 验收 | Open Minis 222 项通过、1 项需要运行中的配对实例而跳过；`.120 → .121 → .121` 离线准备、ARM64 试运行和 15 个原生映像的测试签名通过 |
| 当前常用交付入口 | `LiveContainer+SideStore+SideInstaller_zh.ipa`、`LiveContainer-triple-local.zip`、`install-local.sh`，文件名固定 |
| 发布与设备验证 | 本地、腾讯云及海外同步；未更新公开 GitHub Release；设备安装、续签及 VPN 跳转待真机验收 |

`.121` 的 `native_inputs` 已指向本版的 `SideInstaller-source.ipa` 和 `artifacts/native-inputs/20261212.121/SideStore.ipa`。a-Shell 组件直接取自本版完整 ZIP。`.120` 只标识原生编译来源，不再需要它的构建文件或收据来提取组件。后续仅更新安装核心时，使用 `.github/native_inputs.py` 校验并登记新版本的独立输入。

整理文档或忽略规则产生的提交不改变安装包内的编译提交。恢复时分别核对源码 HEAD、实际 IPA 元数据和交付收据。

`artifacts/three-app-latest.json` 记录当前交付。`20261212.121` 的 IPA 为 30,124,280 字节，SHA-256 `fba1771c1fdf01e1135d2c29ba0fd23c3086f987969e2bd70d3703b888545507`；完整 ZIP 为 35,771,682 字节，SHA-256 `c9fc73a271fee3ed3171af2b69c581397bd5d9ddc56e79b7945deed76068143c`。

Live 设置的“三合一维护”统一更新、本地恢复备份和三个内置应用共用的 VPN 设置，使用新版配置默认值，不迁移旧配置。加号与应用切换按钮使用约 96pt 的原生组合，来源页左侧添加、右侧刷新；保留标准系统菜单、三个图标和当前项勾选。下载使用单层系统弹层。

更新直接下载完整 ZIP，安装时提取 IPA，siboot 二进制独立保存在 ZIP 内。自动和手动备份只更新同名 ZIP，已有入口脚本复用；Open Minis 明确挂载 `/var/minis/mounts/livecontainer`。服务器通过 SSH 本地哈希验收，不重复公网下载大包。

更新下载先按源 SHA-256 校验本机缓存、完整下载临时副本及用户选择的共享文件夹。iPhone、iPad 可读取同一个 iCloud ZIP；文件同步中等待，读取失败报错，避免静默再次下载；首次无包或旧包哈希不匹配则正常下载。完整下载在解压或后续安装失败前保留；已验证 ZIP 在权限确认、签名之前自动保存。相同共享 ZIP 不改写，正式保存目录的脚本和 ZIP 不删除，只清理每次安装的私有临时文件。8 项原生下载路径回归验证本地命中、失败重试、首次下载、旧包、云盘等待、读取错误、取消和普通应用路径；实际 iCloud 跨设备同步仍待用户设备验收。

上游合并记录见工作区 `artifacts/upstream-merge-20261212/README.md`，安装核心修复及其验收见 `artifacts/vpn-handoff-20261212/README.md`。a-Shell 的 siboot 与独立 BariStore `minis` 分支分别维护，三合一首装和恢复继续使用 Open Minis 版 siboot。

## 代码入口

| 文件或目录 | 维护职责 |
|---|---|
| `LiveContainer/LCOrientationBridge.h` | 客体全屏、播放状态及媒体描述接口 |
| `TweakLoader/UIKit+GuestHooks.m` | 客体 UIKit hook、桥接调用和背景通知恢复 |
| `LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m` | 宿主前台、客体连接与存活检查，方向和播放状态发布 |
| `LiveContainerSwiftUI/MultitaskSupport/VirtualWindowsHostView.m` | 虚拟窗口和方向请求协调 |
| `LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.m` | 标题栏、最大化、退出时的窗口几何恢复 |
| `LiveContainerSwiftUI/MultitaskSupport/PiPManager.m` | 容器与视频 PiP 的生命周期、接管及清理 |
| `LiveContainerSwiftUI/MultitaskSupport/LCMediaPiPController.h/.m` | AVPlayerLayer 视频 PiP、系统播放控制、直播续址和过期回调隔离 |
| `LiveContainer/Info.plist` | 宿主后台 audio、媒体 ATS 例外和本地网络配置 |
| `LiveContainer/LCCombinedSettings.m` | 三个内置应用共用的更新地址、VPN 开关与目标 |
| `LiveContainerSwiftUI/Views/Settings/` | Live 原生设置、三合一维护及本地恢复入口 |
| `.github/tests/` | 打包校验、方向、背景刷新、容器及视频 PiP 回归入口 |

## 合并上游时保留的约束

- 全屏 v2 由宿主核对客体连接、存活、前台和窗口状态，实际方向与宽高匹配后才回执成功；退出恢复原方向和浮窗状态。
- 每轮视频接管创建独立 `mediaLease`，只有匹配 `handoffLease` 的 ACK 才允许宿主加载播放器并激活音频。提议阶段不抢占客体声音。
- 接管后的播放意图由原生控制维持；后续普通描述不能覆盖系统暂停。直播继续时，按递增 `mediaRequest` 等待最新地址，超时或失败保持暂停。
- 停止、客体终止、连接失效和过期 session/lease 必须撤销许可；旧 KVO、seek 和就绪回调不能恢复已停止的播放。
- 新控制器属于 `LiveContainerSwiftUI` 目标。宿主保留 `NSAllowsArbitraryLoadsForMedia`、`NSAllowsLocalNetworking` 与后台 `audio`，并在实际 IPA 中再次核对。
- 客体需要实现媒体状态和接管协议。不能将容器 PiP 窗口正常显示等同于任意应用的视频持续播放已通过。

## 验证入口

在本仓库根目录运行已有回归：

```powershell
python -X utf8 -B -m unittest discover -s .github/tests -v
```

Windows 可执行打包和源码拼接检查；依赖 macOS Foundation、clang 或 Swift 的原生行为测试会明确跳过。本轮组合构建启用了原生回归，原有纯打包选项仍可供明确需要时使用。原生回归不能替代 iPhone/iPad 真机验收。

上游已将 `MultitaskSupport` 移入 `LiveContainerSwiftUI`，测试、桥接头和自有 PiP 文件必须使用新路径。归档前调用 `.github/prepare_dependencies.sh` 准备 OpenSSL。当前组合构建使用 `fwx997/LiveContainer-CI` 的 `three-app-native.yml`，按交付收据中的 `runs` 和 `inputs` 核对三个原生仓库的实际提交。

真机仍需确认 HTTP/localhost 取流、暂停后返回最新直播、反复进出 PiP 与横屏恢复、首次暂停时首帧及长时间续址。

## 三合一工作区与备份

当前工作树为 `LC-upstream-20261121/`、`SS-upstream-20261121/` 以及 `selfhost/siboot/source/` 下的 `SideInstaller`、`siboot`、`BariStore`。CI 配置在 `artifacts/baristore-20261130/codemagic-config-repo/`。`LC-src/` 和 `SideStore-src/` 保留共用的 Git 元数据。以下命令在完整工作区根目录运行：

```powershell
python -X utf8 -B tools/sync_backup.py
```

源码快照直接保存在 `../backup/lc+ss/` 根目录。先查 `source-latest.json`，按 `source-receipt.json` 的提交、文件大小和 SHA-256 核对源码归档；维护脚本见 `maintenance-source.zip`。SideSign 的本机修改在 `local-changes/SideSign/`，恢复时先应用补丁，再解压新增源码。构建以 SideStore 仓库中跟踪的补丁为准，不向第三方子模块推送本地改动。

只保留一套源码备份，新快照完整校验后才回收旧快照。安装包、构建产物、验收记录、截图、Git 历史和个人资料不进入源码备份。工作区保留当前交付、实际构建依赖及可通过 `artifacts/HISTORY.md` 查找的历史文档、日志和收据。

清理前按交付记录核对依赖和保留原件，保存候选路径、来源及哈希。个人 IPA、配对资料及凭据不属于旧交付产物。

本次为 Git、备份与本地文件整理，不重新编译或重新上传安装包。服务器安装包继续使用已经验证的 `github-46233084235-1`。

恢复时克隆三个个人 fork，按收据检出对应提交并初始化其锁定的子模块；需要本机 SideSign 改动时再应用单独备份的补丁。安装包恢复使用 `installation-kit/` 中的固定文件。构建凭据留在本机配置，勿提交到 GitHub。
