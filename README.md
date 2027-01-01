# GlowMusic iOS

面向 iOS 26+ / iPadOS 原生打造的本地核心音乐与播客播放器，采用纯 Swift / SwiftUI / Metal / WidgetKit 构建（120Hz 逐字歌词、液态玻璃界面与灵动岛实时下载进度），无 Electron、Web 前端或外部 Node.js 桥接依赖。

## 核心特性

- **网易云单源为主，按需扩展哔哩哔哩 / QQ / 酷狗音源**：默认仅启用网易云音乐音源，零冗余后台请求；可在 `设置 → 其他音源与账号` 中按需手动开启**哔哩哔哩**（支持官方音乐综合榜、新歌热推、音乐区热榜、多 P 分集与合集展开、UP 主主页、扫码与 Cookie 登录、个人收藏夹同步、DASH 纯音频流播放与后台离线下载）、QQ 音乐、酷狗概念版或 Apple Music 搜索。
- **持久离线封面与歌词缓存 + 自定义上限**：播放列表与资料库的远程封面及歌词联网加载一次后即持久落盘缓存（断网/飞行模式依然完整展示封面与歌词），支持在 `设置 → 封面与歌词缓存` 中自定义缓存上限（100 MB ～ 2 GB / 无限制）及分类一键清理。
- **可控的全平台逐字歌词竞速 & 120Hz Metal 引擎**：保留 TTML + QQ QRC + 酷狗 KRC + 网易云 YRC 并行逐字歌词竞速（支持在设置中一键切换仅限已启用音源），歌词动效与渲染调试收纳于设置页。
- **纯 Swift 原生直连网易云播客**：支持播客推荐、热榜、节目/单集搜索、分页节目单、订阅、在线播放与付费播客 26KB 试听提示拦截；全屏播控（iPhone 竖屏 & iPad 分栏）提供 `-15s` / `+30s`、倍速切换与 Show Notes 节目简介。
- **多播放列表与独立断点状态持久化**：支持创建、编辑、排序与管理多个音乐 / 播客 / 混合播放列表，每个列表独立保存当前曲目、精确分秒位置与暂停/播放状态；待播队列与最近播放全面支持左滑删除与批量清空。
- **后台保活批量下载 + 灵动岛实时进度**：基于 `URLSessionConfiguration.background` 与系统后台唤醒回调，锁屏或切后台照常流式落盘（支持 JIT 取链防过期、HTTP 206 续传、封面与歌词同步离线缓存），并通过 `GlowMusicWidgetsExtension` 在灵动岛与锁屏横幅实时展示下载进度。
- **本地音乐播放器核心 & 局域网 Wi-Fi 传歌**：支持通过「文件」App、AirDrop、系统「打开方式」及内嵌零依赖局域网 HTTP 网页传歌导入 MP3 / M4A / FLAC / WAV / AIFF / AAC 等音频，电脑浏览器可直接拖入整个文件夹并按文件夹名自动生成播放列表，支持 SHA-256 去重、同名 `.ttml`/`.lrc` 外挂歌词配对、标签编辑与多维度排序。

## 目录结构

```text
GlowMusic-iOS/
├── GlowMusic.xcodeproj          # 独立 Xcode 工程（主 App + Widget 扩展 + 单元测试）
├── GlowMusic/
│   ├── GlowMusicApp.swift       # App 入口、后台 URLSession 代理与 Open-In 导入
│   ├── Info.plist               # 权限、后台音频、灵动岛、局域网与文件共享配置
│   ├── Models/                  # 曲目、音源策略、多播放列表、播客、下载与灵动岛模型
│   ├── Resources/               # 预构建离线资源（stage-ios.html，WebGL2 兼容兜底）
│   ├── Services/
│   │   ├── Player/              # 解耦后的播放、歌词、目录/播客与播放列表协调器
│   │   ├── NativeMusic/         # 网易云音乐/播客、哔哩哔哩及扩展音源原生直连服务
│   │   ├── NativeLyrics/        # 全平台逐字歌词竞速与解码
│   │   ├── DownloadManager.swift        # 后台 URLSession 批量下载引擎
│   │   ├── DownloadLiveActivityCoordinator.swift # 灵动岛实时活动协调器
│   │   ├── LocalAudioImporter.swift     # 本地音频导入、去重与标签管理
│   │   └── WiFiTransferServer.swift     # 局域网零内存峰值流式 HTTP 传歌服务
│   ├── Stage/Metal/             # 120Hz 原生 Metal 逐字歌词与流体背景渲染引擎
│   └── Views/                   # 主页、播放列表、播客、资料库（本地/Wi-Fi/下载）、搜索、播放页与设置
├── GlowMusicWidgets/            # WidgetKit / ActivityKit 扩展（灵动岛与锁屏下载进度）
└── GlowMusicTests/              # XCTest 单元测试与内嵌测试夹具（fixtures/）
```

## 运行与打包

1. 环境要求：macOS 与 Xcode（工程默认 `IPHONEOS_DEPLOYMENT_TARGET = 26.0`）。
2. 打开 [GlowMusic.xcodeproj](GlowMusic.xcodeproj)，在 `GlowMusic` 与 `GlowMusicWidgetsExtension` 两个 Target 的 **Signing & Capabilities** 中选择你的 Apple Developer Team，按需修改项目 Build Settings 中的 `GLOW_APP_BUNDLE_ID`（默认 `com.glowmusic.app`，扩展会自动使用 `$(GLOW_APP_BUNDLE_ID).widgets`）。
3. 连接 iPhone / iPad 真机并点击 **Run** 即可编译安装；也可在 GitHub Releases 下载 `GlowMusic-*-unsigned.ipa` 通过自签工具安装。

### 命令行构建验证

```bash
# 校验工程与配置文件格式
plutil -lint GlowMusic.xcodeproj/project.pbxproj
plutil -lint GlowMusic/Info.plist
plutil -lint GlowMusicWidgets/Info.plist

# 真机 SDK 编译（无签名检查，含灵动岛扩展）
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
