# GlowMusic iOS

面向 iOS 26+ / iPadOS 原生打造的本地核心音乐与播客播放器，采用纯 Swift / SwiftUI / Metal 构建（120Hz 逐字歌词与液态玻璃界面），无 Electron、Web 前端或外部 Node.js 桥接依赖。

## 核心特性

- **网易云单源为主，低功耗零冗余加载**：默认仅启用网易云音乐音源，隐藏 QQ 音乐与酷狗设置及前台展示，避免启动、加载与搜索时并发多平台带来的流量和功耗浪费；高级用户可在设置「其他音源与账号」中按需手动开启。
- **可控的全平台逐字歌词竞速 & 120Hz Metal 引擎**：保留 TTML + QQ QRC + 酷狗 KRC + 网易云 YRC 并行逐字歌词竞速（支持在设置中一键切换仅限已启用音源），歌词动效与渲染调试统一收纳于设置页。
- **纯 Swift 原生直连网易云播客**：支持播客推荐、热榜、节目/单集搜索、分页节目单、订阅、在线播放与付费播客 26KB 试听提示拦截；播客播放页专属提供 `-15s` / `+30s` 快退快进、`0.75×–2.0×` 倍速切换与 Show Notes 节目简介。
- **多播放列表与独立断点状态持久化**：底栏以「播放列表」替代原「调参」Tab；支持创建、编辑、排序与管理多个音乐/播客/混合播放列表，每个列表独立保存当前曲目、精确分秒位置、暂停/播放状态与倍速，切换或点播其他列表不会清空旧列表进度。
- **歌曲与播客统一批量下载 & 离线优先播放**：支持多选批量下载、流式落盘、并发上限控制、JIT 取链防过期、HTTP 206 断点续传与封面/歌词同步缓存；播放链路本地离线文件优先直出，内置存储占用可视化与下载管理中心。
- **本地音乐播放器核心**：支持通过 iOS「文件」App（含整文件夹）、AirDrop 及系统「打开方式」导入 MP3 / M4A / FLAC / WAV / AIFF / AAC 等音频，自动 SHA-256 去重、读取内嵌标签与封面、匹配同名 `.ttml`/`.lrc` 侧车歌词，支持标签编辑、8 维度排序与拖拽自定义顺序。

## 目录结构

```text
GlowMusic-iOS/
├── GlowMusic.xcodeproj          # 独立 Xcode 工程（无外部相对路径依赖）
├── GlowMusic/
│   ├── GlowMusicApp.swift       # App 入口与 Open-In 音频导入处理
│   ├── Info.plist               # 权限、后台音频、文件共享与音频文档关联配置
│   ├── Assets.xcassets          # App 图标与颜色资源
│   ├── Models/                  # 曲目、音源策略、多播放列表、播客、下载与备份模型
│   ├── Resources/               # 预构建离线资源（stage-ios.html，WebGL2 兼容兜底）
│   ├── Services/                # 音频引擎、网易云音乐/播客原生直连、多源搜词、批量下载与本地导入
│   ├── Stage/Metal/             # 120Hz 原生 Metal 逐字歌词与流体背景渲染引擎
│   └── Views/                   # 主页、播放列表、播客、资料库（本地音乐/下载管理）、搜索、播放页与设置
└── GlowMusicTests/              # XCTest 单元测试与内嵌测试夹具（fixtures/）
```

## 运行与打包

1. 环境要求：macOS 与 Xcode（工程默认 `IPHONEOS_DEPLOYMENT_TARGET = 26.0`）。
2. 打开 [GlowMusic.xcodeproj](GlowMusic.xcodeproj)，在 `GlowMusic` Target 的 **Signing & Capabilities** 中选择你的 Apple Developer Team，按需修改 `Bundle Identifier`（默认 `com.glowmusic.app`）。
3. 连接 iPhone / iPad 真机并点击 **Run** 即可编译安装；也可在 GitHub Releases 下载 `GlowMusic-*-unsigned.ipa` 通过自签工具安装。

### 命令行构建验证

```bash
# 校验工程与配置文件格式
plutil -lint GlowMusic.xcodeproj/project.pbxproj
plutil -lint GlowMusic/Info.plist

# 真机 SDK 编译（无签名检查）
xcodebuild build \
  -project GlowMusic.xcodeproj \
  -scheme GlowMusic \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData-Release \
  CODE_SIGNING_ALLOWED=NO

# 模拟器构建应用与单元测试目标
xcodebuild build-for-testing \
  -project GlowMusic.xcodeproj \
  -scheme GlowMusic \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/DerivedData-Sim \
  CODE_SIGNING_ALLOWED=NO
```

## License

[MIT](LICENSE)
