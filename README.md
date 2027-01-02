# Lumia

> **官方网站**：[https://zhangkx5522.github.io/Lumia/](https://zhangkx5522.github.io/Lumia/)

面向 **iOS 26+ / iPadOS**、**HarmonyOS 6+ / API 23–26** 与 **macOS 26+** 原生打造的本地核心音乐与播客播放器。三端均采用各自平台的纯原生架构（iOS / macOS：Swift / SwiftUI / Metal / AppKit / WidgetKit；HarmonyOS：ArkTS / ArkUI V2 / Stage Model / HarmonyOS Kits），视觉审美、信息架构与数据模型 1:1 对标并互通。

## 仓库目录结构

```text
├── docs/                        # Lumia 官方网站静态源码（GitHub Pages 自动托管）
├── ios/                         # Lumia iOS & macOS v4.7.2 原生多平台工程（SwiftUI + 120Hz Metal）
│   ├── Lumia.xcodeproj          # Xcode 工程（iOS App + macOS App + Widget 扩展 + 单元测试）
│   ├── Lumia/                   # 共享核心源码（Models / Services / Stage / Views / Platform）
│   ├── LumiaWidgets/            # WidgetKit / ActivityKit 扩展（iOS 灵动岛与锁屏下载进度）
│   └── LumiaTests/              # XCTest 单元测试与 TTML 验收夹具
├── harmonyos/                   # Lumia HarmonyOS 原生工程（Stage Model · ArkTS + ArkUI V2）
│   ├── AppScope/                # 应用包名（com.lumia.music）与统一图标资源
│   ├── common/core/             # lumia_core HAR（数据模型、原子持久化、AVPlayer、AVSession、PlayerStore）
│   ├── features/ui/             # lumia_ui HAR（Design Tokens、液态玻璃组件、4 Tab 视图、播放页与设置）
│   └── entry/                   # 主入口 HAP（HdsTabs + HdsTabsMiniBar / HdsSideBar 响应式壳与 Hypium 测试）
└── 迁移计划.md                   # iOS → HarmonyOS 原生分阶段迁移路线图（Phase 0 ～ Phase 8）
```

## 核心特性

### iOS 端（v4.7.2 · 已发布）
- **本地与离线优先的 4 Tab 架构**：**资料库（默认首屏）｜播放列表｜发现｜搜索**；搜索页顶部常驻搜索框，无需下拉。
- **网易云单源为主，按需扩展哔哩哔哩 / QQ / 酷狗音源**：默认仅启用网易云音乐，零冗余请求；可在设置中按需开启哔哩哔哩、QQ 音乐、酷狗概念版与 Apple Music 搜索。
- **持久离线封面与歌词缓存 + 自定义上限**：联网加载一次即持久落盘缓存，支持 `100 MB ～ 2 GB / 无限制` 预算及分类清理。
- **多播放列表与独立断点状态持久化**：每个播放列表独立保存当前曲目、精确分秒与暂停/播放状态，切换列表绝不清空旧进度。
- **120Hz Metal 逐字歌词舞台 + 后台批量下载 + 灵动岛 + 局域网 Wi-Fi 传歌**：全链路纯 Swift 原生实现。

### macOS 端（v4.7.2 · 已发布 · Universal arm64 + x86_64）
- **原生桌面悬浮液态玻璃架构**：四周独立悬浮圆角液态玻璃侧边栏（支持 `⌥⌘S` 平滑收起与展开）+ 底部齐平的 64pt 悬浮迷你播控胶囊 + 全窗口沉浸双栏 Metal 逐字歌词舞台，支持浅色 / 深色模式自适应与 `960×620` 紧凑窗口防挤压。
- **状态栏菜单栏迷你播控（`MenuBarExtra`）**：随时在顶部状态栏一键切歌、拖拽实时进度条、收藏、调节音量、查看 CoreAudio 输出设备及直达主窗口或逐字舞台（可在设置中按需开关）。
- **macOS 专属可调逐字歌词字号**：桌面端默认调优为更精致的 **标准 36pt**，并在设置页、播放页「…」菜单、迷你条与顶部 `播放控制` 菜单栏提供 **小 28pt / 精巧 32pt / 标准 36pt / 舒展 42pt / 大号 48pt** 五档即时切换（不影响 iOS 与 HarmonyOS）。
- **原生键鼠与 Finder 工作流**：支持触控板双指自然惯性滚词与点击跳转、`Space` 播放暂停 / `Esc` 收起 / `⌘L` 逐字舞台 / `⌘F` 搜索 / `⌘O` 导入 / `⌘,` 设置，支持从 Finder 直接拖入音频或整个专辑文件夹自动入库并按文件夹生成播放列表。

### HarmonyOS 端（v4.7.2 · 全阶段 0–7 已完成）
- **Phase 0（工程骨架与设计系统）**：多模块 Stage Model 工程（`entry` / `lumia_core` / `lumia_ui`），统一品牌红 Design Tokens、`sys.symbol` 符号体系、`HapticsManager`（`@kit.SensorServiceKit`），以及手机端 `@kit.UIDesignKit` `HdsTabs + HdsTabsFloatingStyle + HdsTabsMiniBar` / 折叠屏与平板端 `HdsSideBar` 响应式 4 Tab 壳。
- **Phase 1（数据模型与原子持久化）**：1:1 对齐 iOS JSON Schema（`lumia-library-backup.json` 直接互通）、`@kit.CoreFileKit` `fileIo` 原子写盘（`tmp -> fsync -> rename` + `.backup.json` 灾难恢复与损坏隔离）、`@kit.AssetStoreKit` 硬件级凭据库、`MediaCacheConfig` 缓存预算与 `PlaylistStore` 多播放列表独立断点状态机。
- **Phase 2（原生音频底座与系统播控）**：`@kit.MediaKit` `AVPlayer`（`fdSrc` 精准离线优先 + `media.createMediaSourceWithUrl` 自定义 Header + 0.5x–2.5x 倍速 + 备用 CDN 容灾 + 演示时钟）、`@kit.BasicServicesKit` 单调平滑进度锚点（140ms 防抖死区 / 650ms 硬对齐）、`@kit.AVSessionKit` 系统播控与原生桌面歌词、`@kit.BackgroundTasksKit` 后台音频保活、`AVCastPicker` 音频路由与 `PlayerStore` 全局协调器。
- **Phase 3（多源协议直连与账号镜像同步）**：基于 `@kit.RemoteCommunicationKit`（`rcp`）纯 ArkTS 实现网易云（含播客搜索/节目单分页/订阅与 26KB 付费假成功拦截）、哔哩哔哩（SPI `buvid3/4`、WBI 签名、6 大官方榜单、3 级搜索、多 P/合集、DASH 音轨 `Referer` 注入与标题清洗）、QQ 音乐（`musicu.fcg` + `shc6` + `CgiGetVkey`）、酷狗概念版（`appid=3116` + 签名 + `dfid`）与可选电脑桥接服务；集成 `@kit.ScanKit` 原生扫码登录、`LibraryMirrorStore` 代次隔离镜像与 `FavoriteCoordinator` 统一红心 Outbox 协调器，全面遵循 `AudioSourcePolicy` 零冗余请求策略。
- **Phase 4（逐字歌词多源竞速与原生 120Hz GPU 舞台）**：纯 ArkTS 实现 RFC 1950/1951 zlib 解压、QQ QRC 非标准 3DES、酷狗 KRC XOR+zlib、网易云 EAPI AES-128、TTML / YRC / QRC / KRC / Enhanced LRC 统一解析器、多源并发竞速（LunaBeat / am-lyrics / AMLL TTML + QQ / 酷狗 / 网易云 / 汽水 / LRCLIB）与 O(L+T) 两阶段无阻塞中文翻译补全；原生 C++20 NDK `liblumia_stage.so`（`OH_NativeXComponent` + `EGL 1.5 / OpenGL ES 3.0` + `OH_DisplaySoloist` 智能变频）1:1 移植四层旋转封面流体、Dual-Kawase 模糊与 Pinch 丝绒后处理，叠合 `@kit.ArkGraphics2D` `displaySync` 120Hz 逐字扫光、5pt 轮廓外光、长音弹簧膨胀、50ms 级联波浪滚屏、手动长音编辑器与舞台调参台。
- **Phase 5（持久离线封面缓存、6 色动态取色与后台批量下载 + 实况窗）**：`ArtworkCacheManager` 实现封面首次联网即原子落盘持久化、飞行模式 0ms 秒出图、B 站防盗链 `Referer` 自动注入、Magic Bytes 校验、资料库/歌单/下载封面优先保护的 LRU 预算淘汰与 `@kit.ArkGraphics2D` `effectKit.createColorPicker` 6 色暗丝绒动态取色；`DownloadManager` 基于 `@kit.BasicServicesKit` `request.agent`（`Mode.BACKGROUND`）与 `@kit.BackgroundTasksKit` 音频/数据传输双模式引用计数保活，实现锁屏/退后台流式落盘、JIT 取链防 CDN 过期与 403/410 自动刷新重试、`<4KB` 损坏与 26KB 付费播客拦截、伴随离线封面与歌词预缓存及 `fdSrc` 零网络优先起播；`LiveViewCoordinator` 接入 `@kit.LiveViewKit` 鸿蒙实况窗并支持 `@kit.NotificationKit` 进度条通知优雅降级；配套完整 `DownloadsManagerView` 下载管理页、歌单/播客批量下载入口与设置页下载偏好。
- **Phase 6（本地音频核心、元数据/封面解析与零依赖局域网 Wi-Fi 传歌）**：`LocalAudioStore` 基于 `@kit.CoreFileKit` `DocumentViewPicker` / `AudioViewPicker` / `hash` 与 `@kit.MediaKit` `AVMetadataExtractor` 实现系统文件/文件夹与「用其他应用打开」音频流式拷贝入库、SHA-256 自动去重、ID3/FLAC/MP4 标签与内嵌封面提取（直接持久化进 `ArtworkCacheManager` 并驱动动态 6 色流体舞台）、同目录 `.ttml`/`.lrc` 外挂歌词配对、8 维排序、实时检索与元数据编辑；`WiFiTransferServer` 基于 `@kit.NetworkKit` `TCPSocketServer` + `@kit.ConnectivityKit` 构建零内存峰值流式 HTTP/1.1 传歌服务，内嵌响应式拖拽整文件夹上传页、支持按顶层文件夹自动创建/合并本地播放列表与 `@kit.ScanKit` 访问二维码；同步打通设置页兼容 iOS 的 `lumia-library-backup.json` 系统文件导入导出。
- **Phase 7（多形态适配、艺人/专辑主页与全量代码审核加固）**：补齐带 5 分钟 TTL + 24 条 LRU 缓存的艺人 / UP 主主页与专辑详情页（支持从搜索、播放页歌手名与专辑页无缝跳转）；折叠屏展开与平板宽屏（`>= 720vp`）自动启用双栏沉浸播放页（左侧封面与播控、右侧常驻 120Hz 逐字歌词舞台），手机歌词态新增 4 秒沉浸自动隐控；全量代码审计修复 C++ EGL 上下文释放与跨进程安全问题、`AVPlayer` 并发初始化竞态与本地 `fdSrc` 精准 Seek、副音源关闭后搜索/发现页零泄漏回退、歌单红心同步一致性及本地内嵌封面纹理上传，全量 7 组 Hypium 测试与未签名 Release HAP/APP 打包通过。

---

## 构建与验证

### iOS 端（macOS + Xcode）

```bash
# 校验工程与配置文件格式
plutil -lint ios/Lumia.xcodeproj/project.pbxproj
plutil -lint ios/Lumia/Info.plist
plutil -lint ios/LumiaWidgets/Info.plist

# 模拟器构建应用与单元测试目标
xcodebuild build-for-testing \
  -project ios/Lumia.xcodeproj \
  -scheme Lumia \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/lumia-ios-sim \
  CODE_SIGNING_ALLOWED=NO
```

### macOS 端（macOS 26+ · Universal Binary）

```bash
# 编译 Release 通用二进制（Apple Silicon + Intel）
xcodebuild build \
  -project ios/Lumia.xcodeproj \
  -scheme LumiaMac \
  -configuration Release \
  -derivedDataPath /tmp/lumia-mac-release
```

### HarmonyOS 端（Command Line Tools · HarmonyOS SDK API 26）

```bash
cd harmonyos

# 安装模块依赖
ohpm install --all

# 静态代码检查（CodeLinter）
codelinter .

# 编译 Debug / Release HAP 与单元测试目标
hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon
hvigorw assembleHap --mode module -p module=entry@ohosTest -p product=default --no-daemon
```

## License

[MIT](LICENSE)
