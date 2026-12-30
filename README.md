# GlowMusic iOS

从 `GlowMusic`（v4.0.1，基线提交 `4edd80b`）中单独抽出的原生 iOS / iPadOS App 工程，仅保留可直接通过 Xcode 编译并安装到 iPhone / iPad 运行的 Swift / SwiftUI / Metal 工程源码、必要离线资源及单元测试，不包含 Electron、Web 前端与 Node.js 桥接服务组件。

## 目录结构

```text
GlowMusic-iOS/
├── GlowMusic.xcodeproj      # 独立 Xcode 工程（无外部相对路径依赖）
├── GlowMusic/
│   ├── GlowMusicApp.swift   # App 入口
│   ├── Info.plist           # 权限、后台音频与显示配置
│   ├── Assets.xcassets      # App 图标与颜色资源
│   ├── Models/              # 曲目、引擎参数与备份数据模型
│   ├── Resources/           # 预构建离线资源（stage-ios.html，WebGL2 兼容模式兜底）
│   ├── Services/            # 音频播放、节拍分析、原生多平台曲库/搜词与账号同步
│   ├── Stage/Metal/         # 120Hz 原生 Metal 逐字歌词与流体背景渲染引擎
│   └── Views/               # SwiftUI 播放页、主页、搜索、资料库、调参及设置界面
└── GlowMusicTests/          # XCTest 单元测试与内嵌测试夹具（fixtures/）
```

## 运行与真机打包

1. 环境要求：macOS 与 Xcode（工程默认 `IPHONEOS_DEPLOYMENT_TARGET = 26.0`）。
2. 双击打开 [GlowMusic.xcodeproj](GlowMusic.xcodeproj)。
3. 在 `GlowMusic` Target 的 **Signing & Capabilities** 中选择你的 Apple Developer Team，并按需修改 `Bundle Identifier`（默认 `com.glowmusic.app`）。
4. 连接 iPhone 真机，选择目标设备后点击 **Run** 即可编译安装运行。

### 命令行编译验证

```bash
# 校验工程文件格式
plutil -lint GlowMusic.xcodeproj/project.pbxproj

# 真机 SDK 编译（无签名检查）
xcodebuild build \
  -project GlowMusic.xcodeproj \
  -scheme GlowMusic \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData-iOS \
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
