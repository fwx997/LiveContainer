# 汉化分支维护说明

更新于 2026-11-29。本页记录 `fwx997/LiveContainer` 当前分支的源码结构和恢复要点；三合一工作区的完整运维流程以工作区根目录 `AI_MANUAL.md` 为准。

## 源码与安装包状态

| 项目 | 当前记录 |
|---|---|
| LiveContainer 编译提交 | `2a5138b99f38638f904424eb8120e7b6a3e33e73`，分支 `codex/upstream-package-20261121` |
| 上游基线 | `b0f53e8934df325970e9b6ff52932a43b585c424`，3.8.14；以已交付 `.34` 的 `44a7149` 为基础合并 10 个提交 |
| 配套 SideStore | 编译提交 `bc3581f637954b4db99627239ba65fc6262e9662`，分支 `codex/upstream-build-20261121`；工作流工具提交 `5471722e8b39a799b654b20fcbfb983ee1a100b3` |
| 配套 SideInstaller | `5e731457714d03d33c861d96c9e3493b8ddf3348`，分支 `codex/certificate-reuse-20261122` |
| 组合构建 | [46227538043](https://github.com/fwx997/SideStore/actions/runs/46227538043)，LC 3.8.14，构建 `20261129.97.1`，包身份 `github-46227538043-1` |
| 构建与验包 | SS 原生 71 项、SI 模拟器 113 项、Rust 347 项通过；LC 回调、备份、下载及共用设置检查通过；iPhone／iPad 原生布局与浅深色已复核 |
| 当前常用交付入口 | `LiveContainer+SideStore+SideInstaller_zh.ipa`、`LiveContainer-triple-local.zip`、`install-local.sh`，文件名固定 |
| 发布与设备验证 | 本地、腾讯云及海外同步；未更新公开 GitHub Release；设备安装、续签及 VPN 跳转待真机验收 |

整理文档或忽略规则产生的提交不改变安装包内的编译提交。恢复时分别核对源码 HEAD、实际 IPA 元数据和交付收据。

当前 IPA 为 48,758,193 字节，SHA-256 `7d27fdcf84a15d3f722b5167c8b336775a0524d661ab88672da20f9b8fc03ec8`；完整 ZIP 为 54,594,578 字节，SHA-256 `2e6f3cd9f44317c9196ed85b3040b0c0c716787319ab50cb38b303299caab7aa`。工作区 `artifacts/three-app-latest.json` 保存当前交付记录。相同构建号的旧测试包需手动覆盖一次。

Live 设置的“三合一维护”统一更新、本地恢复备份和三个内置应用共用的 VPN 设置，使用新版配置默认值，不迁移旧配置。加号与应用切换按钮使用约 96pt 的原生组合，来源页左侧添加、右侧刷新；保留标准系统菜单、三个图标和当前项勾选。下载使用单层系统弹层。

更新直接下载完整 ZIP，安装时提取 IPA，siboot 二进制独立保存在 ZIP 内。自动和手动备份只更新同名 ZIP，已有入口脚本复用；Open Minis 明确挂载 `/var/minis/mounts/livecontainer`。服务器通过 SSH 本地哈希验收，不重复公网下载大包。

2026-11-29 核对官方分支与 Release：LiveContainer `main` 的 `f7965ef`、SideStore `develop` 的 `4f3d18d` 已包含，SideSign、minimuxer、AnisetteKit 的锁定提交均与官方分支一致。SideInstaller 尚有 [48b450e](https://github.com/FrizzleM/SideInstaller/commit/48b450e45b9e058f56601a3c3c48d1df7ce9e401) 一项独立 DNS 描述文件更新：更换 NextDNS 地址、移除部分网络例外并调整文字与标识；未涉及应用或 bootstrap 源码，本次只记录而未合入。官方 siboot 0.22.0 的核心源码已包含，无需为本次检查重编译。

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

上游已将 `MultitaskSupport` 移入 `LiveContainerSwiftUI`，测试、桥接头和自有 PiP 文件必须使用新路径。OpenSSL 改由 `.github/prepare_dependencies.sh` 下载固定版本，组合流程需在归档前调用。受现有凭据权限限制，打包分支保留旧的独立 `build.yml`，应使用 SideStore 的 `package-livecontainer.yml`（Xcode 27.2）；本地 `codex/upstream-refresh-20261121` 分支保留上游独立工作流改动。

真机仍需确认 HTTP/localhost 取流、暂停后返回最新直播、反复进出 PiP 与横屏恢复、首次暂停时首帧及长时间续址。

## 三合一工作区与备份

当前源码位于 `LC-upstream-20261121/`、`SS-upstream-20261121/` 和 `selfhost/siboot/source/SideInstaller/`。`LC-src/`、`SideStore-src/` 是保留 Git 主仓库的旧工作目录，不是当前编译来源。以下命令在完整工作区根目录运行：

```powershell
python -X utf8 -B tools/sync_backup.py
```

当前完整备份位于同级 `backup/lc+ss/three-app-20261129-global-audit/`，包含三款应用的实际编译源码 ZIP、后续维护提交、安装包、脚本、文档和验收记录。`source-receipt.json` 区分实际编译提交与工作区 HEAD，`backup-receipt.json` 逐文件记录大小及 SHA-256。凭据、个人资料和 Python 缓存不进入新备份。

清理保留当前完整备份与上一正式版 `.97` 的 `three-app-20261129-zip-recovery/` 回退包；已被替代的旧包、重复下载和临时预览工作树可清理。小型历史记录归档保留，Git 提交历史不清理。SideSign 已有未提交改动单独保存为基础源码和补丁，不擅自推送到第三方仓库。

先验证当前备份，再按路径、大小和哈希清单清理，最后更新备份收据。只处理本项目已确认的产物，不清理 `ios-side/` 中的个人 IPA、书源、配对文件或其他资料。

本次为 Git、备份与本地文件整理，不重新编译或重新上传安装包。服务器安装包继续使用已经验证的 `github-46227538043-1`。

恢复时克隆三个个人 fork，按收据检出对应提交并初始化其锁定的子模块；需要本机 SideSign 改动时再应用单独备份的补丁。安装包恢复使用 `installation-kit/` 中的固定文件。构建凭据留在本机配置，勿提交到 GitHub。
