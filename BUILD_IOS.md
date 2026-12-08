# NinebotDash · iOS 语音导航构建树

> 本目录是**只用于 iOS 构建**的独立精简树，由 `E:\DS Harness\NinebotDash_navi` 抽取生成。
> 内容与主工作区逐字节一致，仅去除了 iOS 构建用不到的目录。

---

## 1. 目录内容

| 路径 | 用途 |
| :--- | :--- |
| `NinebotDash.xcodeproj/` | **Xcode 工程**（107 个 Swift 源文件），已生成，可直接打开 |
| `iOSApp/` | App 层：SwiftUI 界面、控制器、BLE、语音导航、音频会话 |
| `Sources/NinebotDashCore/` | 跨端核心库（含 `Navigation/`、`Voice/`） |
| `Sources/NinebotDashPreview/` | 命令行预览器（`swift run NinebotDashPreview --self-test` 用） |
| `Tests/NinebotDashCoreTests/` | 单元测试，含 26 条语音导航用例 |
| `Tools/` | `generate_xcodeproj.py`（工程生成）、`ios_preflight.py`（iOS 预检） |
| `Package.swift` | SwiftPM 清单（`swift build` / `swift test`） |
| `WHATS_NEW.json` | 版本更新数据（`GeneratedWhatsNew.swift` 的来源） |
| `LICENSE` / `NOTICE` | 许可证，会一并打进 App bundle |

**刻意不含**：`AndroidApp/`、`docs/`、`assets/`、`README.md`、`RELEASE_NOTES.md` ——
这些都不参与 iOS 编译。

> 注意：因为不含 `AndroidApp/`，仓库级的 `Tools/sync_themes.py --check` 与
> `Tools/sync_whats_new.py --check` **在本目录一定会报错**（它们要比对生成的 Kotlin）。
> 这是预期行为，请改用下面的 `ios_preflight.py`。

---

## 2. 构建 iOS App

用 Xcode 打开 `NinebotDash.xcodeproj`，选择自己的签名团队后运行：

    # 图形界面
    open NinebotDash.xcodeproj

或命令行（无需签名，用于验证编译）：

    xcodebuild \
      -project NinebotDash.xcodeproj \
      -scheme NinebotDash \
      -configuration Release \
      -sdk iphoneos \
      -destination "generic/platform=iOS" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
      build

真机安装需要用你自己的签名团队（Xcode → Signing & Capabilities → Team）。

---

## 3. 运行单元测试

    swift test

语音导航的 26 条用例在 `Tests/NinebotDashCoreTests/VoiceAnnouncementPlannerTests.swift`，
纯逻辑、不依赖 AVFoundation，可在 macOS 上无音频环境直接跑。

预览器自检：

    swift run NinebotDashPreview --self-test

---

## 4. 改代码后重新生成工程

新增或删除 `iOSApp/*.swift`、`Sources/` 下的文件后，**必须**重跑生成脚本，
否则 Xcode 找不到新文件、CI 编译不到：

    python3 Tools/generate_xcodeproj.py

`Tools/generate_xcodeproj.py` 会全量扫描 `Sources/NinebotDashCore` 与 `iOSApp`，
写入 `NinebotDash.xcodeproj/project.pbxproj`。不要手动编辑 pbxproj。

---

## 5. 改完代码后的自检

    python3 Tools/ios_preflight.py

它会检查：

1. `Package.swift` 声明的 target 目录都存在；
2. `Sources/` 与 `iOSApp/` 下每个 `.swift` 都被 Xcode 工程引用；
3. 语音导航的关键不变量（`AVAudioSession` 只在 `AudioSessionCoordinator.swift` 里操作；
   planner 没有回退到 v1.1 的 5 档；`tier(forMeters:)` 仍是逆序查找；planner 不引入音频/UI 框架；
   `plan(hud:now:)` 保留注入式时钟）；
4. 必需的构建输入齐全（`Info.plist`、`Assets.xcassets`、生成的主题注册表、`Resources`）。

全部通过时输出 `[ios_preflight] OK`。

---

## 6. 语音导航功能速览

| 项 | 说明 |
| :--- | :--- |
| 开关 | 设置 → 骑行语音导航（默认**关闭**） |
| 档位 | 每步 500 / 200 / 50 米各播一次（v1.2 起 3 档，不再是 5 档） |
| 播报频次 | 简洁（20 秒间隔，不播 500 米）/ 标准（10 秒，默认）/ 详细（5 秒） |
| 文案 | 500 米档只报动作；200 / 50 米档追加路名 |
| 事件 | 规划成功、偏航、重算成功、到达、规划失败 |
| 音频 | `duckOthers` 压低音乐不打断；播完 300ms 恢复混音 |
| 后台 | 导航期间保持后台定位，锁屏装兜可继续播报 |

---

## 7. 尚未验证的部分

这套代码**还没有在 macOS / Xcode 上编译过**。逻辑层已用等价移植验证，但编译期问题
（`@MainActor` 隔离、`nonisolated` delegate 方法、`VoiceAnnounceDensity` 的 `Identifiable` 等）未确认。
首次构建时请优先处理编译错误。
