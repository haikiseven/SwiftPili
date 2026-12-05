<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/app-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/app-icon-light.png">
    <img src="docs/images/app-icon-light.png" alt="SwiftPili Icon" width="120" height="120">
  </picture>
</p>

<h1 align="center">SwiftPili</h1>

<p align="center">
  原生 iOS / iPadOS 18+ 哔哩哔哩第三方客户端（适配 iOS 26+ Liquid Glass）
</p>

<p align="center">
  <a href="https://github.com/haikiseven/SwiftPili/actions/workflows/build.yml"><img src="https://github.com/haikiseven/SwiftPili/actions/workflows/build.yml/badge.svg" alt="Build & Release IPA"></a>
  <a href="https://github.com/haikiseven/SwiftPili/actions/workflows/nightly.yml"><img src="https://github.com/haikiseven/SwiftPili/actions/workflows/nightly.yml/badge.svg" alt="Nightly Test IPA"></a>
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%2018%2B-007AFF?logo=apple&logoColor=white" alt="iOS / iPadOS 18+">
  <a href="https://github.com/haikiseven/SwiftPili/releases"><img src="https://img.shields.io/github/v/release/haikiseven/SwiftPili?include_prereleases&label=Release&color=FB7299" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPLv3-blue.svg" alt="License: GPL v3"></a>
  <a href="https://github.com/haikiseven/SwiftPili/stargazers"><img src="https://img.shields.io/github/stars/haikiseven/SwiftPili?style=social" alt="GitHub Stars"></a>
</p>

由于在 iOS 上经历了糟糕的 flutter 使用体验，本人决定制造一个本地人 iOS 客户端。

## 声明

该项目由多个溜溜梅编写而成，所以本项目不对你的账号和使用体验负责。使用该项目即视为你同意以上条款。

## 界面预览

<p align="center">
  <img src="docs/images/screen-home.png" alt="首页推荐" width="24%">
  <img src="docs/images/screen-player.png" alt="视频播放与弹幕详情页" width="24%">
  <img src="docs/images/screen-bangumi.png" alt="番剧播放与多季选集" width="24%">
  <img src="docs/images/screen-downloads.png" alt="按 UP 分类离线中心" width="24%">
</p>

## 独特功能

- **纯正 iOS 原生**：Swift 6 + SwiftUI 构建，适配 iOS 26 Liquid Glass、6 色动态图标、iPad 分栏多窗口与硬件键盘快捷键。
- **4K 满血投屏**：支持 AirPlay 与 DLNA 双模投屏（解锁 4K / 60帧 / HDR），结束投屏自动切回原耳机或扬声器。
- **智能省流看片**：支持 AI 视频总结跳转、高能进度条、[BilibiliSponsorBlock 空降助手](#bilibilisponsorblock-空降助手)自动跳过恰饭，点击画面弹幕即可点赞、复制或屏蔽。
- **苹果生态特调**：支持 B 站官方震动视频与低频鼓点实时震动，内置自由选区边看边做 GIF，支持后台下载灵动岛。
- **重度整理利器**：收藏夹支持条件切片与满 1000 条自动建私密分卷搬运；离线视频支持按 UP 主分类与锁屏列表连播。

## 功能一览

<table>
  <tr>
    <td width="50%" valign="top">

#### 播放与画质
- DASH 点播与直播流播放
- `VideoToolbox` 硬解与 `dav1d` AV1 解码
- 多 CDN 测速切换与多连接分片加速
- 视频超分补帧与 10 段音频均衡器
- 沉浸氛围灯 / 画中画 / 小窗 / 后台听视频
- 合集 / 多 P / 番剧全屏统一选集抽屉

    </td>
    <td width="50%" valign="top">

#### 弹幕与播控
- 高帧率弹幕渲染与发送
- Mode 7 高级弹幕与 AI 人像防挡蒙版
- 画面弹幕点选（点赞 / 复制 / 屏蔽）
- 内置与外挂双语字幕
- 雪碧图拖动预览与视频章节分段
- Stein 互动视频分支与竖屏短视频流

    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">

#### 浏览与社区
- 推荐 / 热门 / 全分区 / 全局搜索
- 新番放送周历 / 每周必看 / 入站必刷
- 番剧多季与 PV 选集 / 直播间
- 动态流（多图查看 / 转发 / 评论）
- 专栏文章 / 音频区 / 私信与系统通知
- 本地关键词与 UP 屏蔽 / AI 评论过滤

    </td>
    <td width="50%" valign="top">

#### 账号与离线
- 扫码 / 密码 / 短信多账号切换
- 观看历史 / 稍后再看 / 桌面小组件
- 收藏夹分区筛选 / 跨夹搜索 / 自动分卷
- 批量选集缓存（含离线弹幕与字幕）
- 按 UP 主与剧集分类 / 离线循环连播
- 无损合并导出本地 MP4

    </td>
  </tr>
</table>

### BilibiliSponsorBlock 空降助手

空降助手在普通视频点播中读取社区标注的恰饭、片头片尾等片段。打开「我的 → 设置 → 弹幕、字幕与空降助手 → SponsorBlock」，可按类别选择自动跳过、静音、手动跳过或关闭，也可按投票分数筛选片段。

- 默认服务器为 `bsb.prts.cc`，可切换到 `bsb.mugendaimewtype.com` 或填写自定义服务器地址。原来使用 `bsbsb.top` 的设置会迁移到新的默认服务器。
- 播放器的「SponsorBlock」面板支持标记并提交片段、投票。查询和贡献请求会发送到当前选中的服务器。

## 下载安装（IPA）

产物均为**未签名 Release IPA**，支持 **SideStore、AltStore、Feather、TrollStore、Sideloadly** 自签或直装。

- **侧载源订阅（自动更新）**：在 SideStore / AltStore / Feather（或应用内「设置 -> 诊断与关于 -> 关于」）添加：
  ```text
  https://github.com/haikiseven/SwiftPili/releases/download/nightly/altsource.json
  ```
- **直接下载 [Releases](https://github.com/haikiseven/SwiftPili/releases)**：[`nightly`](https://github.com/haikiseven/SwiftPili/releases/tag/nightly)（跟踪 `main`）/ [`nightly-develop`](https://github.com/haikiseven/SwiftPili/releases/tag/nightly-develop)（跟踪 `develop`）/ `v*` 正式版。

## 从源码构建

### 环境要求

- macOS + Xcode 26+（iOS 18.0+ 部署目标，Swift 6）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- `curl` 或 [GitHub CLI](https://cli.github.com/)（`gh`）

### 1. 克隆仓库并准备同级 `SwiftVLC`

`project.yml` 与 `Package.swift` 依赖同级目录 `../SwiftVLC`：

```bash
git clone https://github.com/haikiseven/SwiftPili.git
git clone https://github.com/haikiseven/SwiftVLC.git
cd SwiftPili
./patches/apply.sh ../SwiftVLC
```

### 2. 获取预编译依赖（`libvlc` + `ExportMediaDependencies`）

**快速方式（推荐）：** 直接从本仓库的 [`deps-v1`](https://github.com/haikiseven/SwiftPili/releases/tag/deps-v1) Release 下载预编译 XCFramework，脚本会自动校验 SHA-256 并解压到对应目录（支持 `gh` 或匿名 `curl`）：

```bash
./scripts/fetch-prebuilt-deps.sh
```

**从源码自行编译（可选）：** 如需自行重新编译底层依赖，可分别参考 `patches/libvlc/README.md` 在 `../SwiftVLC` 内构建 `Vendor/libvlc.xcframework`，以及参考 `Packages/MediaExportNative/README.md` 构建导出依赖：

```bash
./scripts/build-export-media.sh --sdk iphoneos --arch arm64
./scripts/build-export-media.sh --sdk iphonesimulator --arch arm64
./scripts/build-export-media.sh --package-only
```

### 3. 配置本地代码签名

`project.yml` 默认通过 `Configuration/Signing.xcconfig` 使用空 `DEVELOPMENT_TEAM`，并自动读取仓库根目录被 git 忽略的 `LocalSigning.xcconfig`：

```bash
cp LocalSigning.xcconfig.example LocalSigning.xcconfig
# 编辑 LocalSigning.xcconfig，填入你自己的 DEVELOPMENT_TEAM（以及可选的 PRODUCT_BUNDLE_IDENTIFIER）
```

### 4. 生成 Xcode 工程并运行

```bash
xcodegen generate
open SwiftPili.xcodeproj
```

也可以通过命令行在 iOS 模拟器中构建（无需签名）：

```bash
DEVICE="$(./scripts/pick-simulator.sh)"
xcodebuild build \
  -project SwiftPili.xcodeproj \
  -scheme SwiftPili \
  -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" \
  CODE_SIGNING_ALLOWED=NO
```

## 项目结构

- `SwiftPili/App/` — 应用入口、生命周期、窗口与方向管理
- `SwiftPili/Navigation/` — 路由协调与深链解析
- `SwiftPili/Core/` — 网络层、WBI 签名、登录鉴权与 Keychain、SwiftData 持久化、离线下载与通用工具
- `SwiftPili/SharedUI/` — 通用组件、信息流列表、图片浏览器、分享卡片与主题样式定义
- `SwiftPili/Player/` — 播放器核心、解复用/解码/渲染管线、投屏代理、GIF 工作台、触感震动、弹幕与播控界面
- `SwiftPili/Features/` — 首页、视频、番剧、直播、动态、消息、搜索、专栏、音乐、我的与分类设置中心
- `SwiftPiliWidgets/` — 桌面小组件与下载实时活动（灵动岛）扩展
- `Packages/PiliPlayerKit/` — 独立 SwiftPM 播放器基础模块
- `Packages/MediaExportNative/` — 原生 C / FFmpeg 离线媒体导出与直播流解复用模块
- `patches/` — `libvlc` 与 `SwiftVLC` 补丁及验证脚本
- `scripts/` — 构建辅助、依赖拉取、侧载源生成与本地发版脚本
- `Design/` — 应用图标与品牌视觉资源生成脚本

## GitHub Actions 与自动发布

- [`build.yml`](.github/workflows/build.yml)：推送 `main` 或 `v*` 标签时归档未签名 Release IPA 与 `altsource.json`，更新 [`nightly`](https://github.com/haikiseven/SwiftPili/releases/tag/nightly) 或正式版 Release。
- [`nightly.yml`](.github/workflows/nightly.yml)：推送 `develop` 或定时构建更新 [`nightly-develop`](https://github.com/haikiseven/SwiftPili/releases/tag/nightly-develop)。
- [`tests.yml`](.github/workflows/tests.yml)：模拟器全量 Swift Testing 单元测试。
- [`scripts/publish-nightly-local.sh`](scripts/publish-nightly-local.sh)：本机一键归档 Release IPA 并直推 GitHub Releases。

## 致谢

- [PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus)
- [BilibiliSponsorBlock 空降助手](https://github.com/BilibiliSponsorBlock/plugin) · [服务端](https://github.com/BilibiliSponsorBlock/server)
- [bilibili-API-collect](https://github.com/SocialSisterYi/bilibili-API-collect)
- [SwiftVLC](https://github.com/harflabs/SwiftVLC)
- [Kingfisher](https://github.com/onevcat/Kingfisher)
- [VLC / libVLC](https://www.videolan.org/vlc/)
- [FFmpeg](https://ffmpeg.org/)
- [dav1d](https://code.videolan.org/videolan/dav1d)
- [libplacebo](https://code.videolan.org/videolan/libplacebo)
- [MoltenVK](https://github.com/KhronosGroup/MoltenVK)

## 免责声明

本项目为哔哩哔哩第三方开源客户端，仅用于学习与技术交流，与哔哩哔哩（Bilibili）官方无任何关联。

## 开源协议

本项目基于 [GNU General Public License v3.0](LICENSE) 开源协议发布。
