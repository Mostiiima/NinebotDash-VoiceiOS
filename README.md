# NinebotDash · iOS 语音导航（v1.6.7.1）

本仓库是 **NinebotDash v1.6.7.1（build 31）的 iOS 语音导航构建分支**，用于在 GitHub 上直接编译 iOS App。

## 这是什么

在原有「高德骑行导航」基础上为 iOS 端增加了**转向语音播报**：骑行时由 iPhone 播报
「前方 200 米左转，进入望京街」，不必低头看仪表。

- 语音由系统 `AVSpeechSynthesizer` **端侧合成**，零联网、无第三方 SDK
- 播报时用 `duckOthers` 短暂压低音乐，播完恢复，**不打断播放**
- 导航期间保持后台定位，**锁屏装兜也能继续播报**
- 播报频次可调（简洁 / 标准 / 详细），每路口最多 3 次（500 / 200 / 50 米）

## 构建

需要 macOS + Xcode 16+（部署目标 iOS 16.0）。

```bash
open NinebotDash.xcodeproj          # 图形界面，选自己的签名团队后运行

# 或纯验证编译（不签名）
xcodebuild -project NinebotDash.xcodeproj -scheme NinebotDash \
  -configuration Release -sdk iphoneos -destination "generic/platform=iOS" \
  CODE_SIGNING_ALLOWED=NO build
```

抓取 CI 构建产物（无需登录）：

```bash
python3 Tools/download_ipa.py
```

单元测试：

```bash
swift test
swift run NinebotDashPreview --self-test
```

改完代码后若新增/删除 `.swift` 文件，**必须**重跑工程生成：

```bash
python3 Tools/generate_xcodeproj.py
python3 Tools/ios_preflight.py      # iOS 专用自检
```

## 本仓库与主项目的差异

本仓库**刻意不含** `AndroidApp/`、`assets/`、主项目 `README.md` 等目录——它们不参与 iOS 编译。因此：

- 上游 CI 里的 `sync_themes.py --check` / `sync_whats_new.py --check` 在这里**会失败**（它们要比对生成的 Kotlin），
  已用 `Tools/ios_preflight.py` 替代；
- 本仓库的 CI 只构建 iOS（`.github/workflows/ios-build.yml`），不含 Android 打包。

## 语音导航实现文档

- `docs-iOS/语音导航功能实施指导方案.md` —— 实现规格（架构、硬约束、反模式、验收标准）
- `docs-iOS/语音导航功能实施任务清单.md` —— T0–T14 任务卡
- `docs-iOS/iOS语音导航功能实施记录.md` —— 实施记录、缺陷修正、真机验收清单

## 许可证

GNU General Public License v3.0 with additional terms under Section 7 — 见 `LICENSE` 与 `NOTICE`。
