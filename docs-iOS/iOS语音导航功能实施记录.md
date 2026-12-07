# iOS 语音导航 · 实施记录（T0–T14）

> 执行时间：2026-12-06 ~ 12-07 · 工作区：`E:\DS Harness\NinebotDash_navi`
> 依据：`docs/iOS语音导航功能实施指导方案.md`（v2.0）+ `docs/iOS语音导航功能实施任务清单.md`

## 1. 完成情况

| 卡片 | 状态 | 说明 |
| :--- | :--- | :--- |
| T0 基线 | ⚠️ 部分 | 同步检查通过；`swift test`/`xcodebuild` 本机不可执行，见 §6 |
| T1 stepIndex | ✅ | Swift + Kotlin 孪生同步 |
| T2 AudioSessionCoordinator | ✅ | 唯一入口，ducking + 延迟恢复 |
| T3 后台定位 | ✅ | 幂等同步，5 处生命周期接线 |
| T4 Planner + U1–U12 | ✅ | 逻辑移植验证 12/12 |
| T5 VoiceNavigationManager | ✅ | 发声、优先级队列、delegate 对象身份归属 |
| T6 设置属性与持久化 | ✅ | 3 个 UserDefaults 键 + 启动恢复 |
| T7 回调接线 | ✅ | HUD / 偏航 |
| T8 生命周期接线 | ✅ | 规划成功/失败、重算成功、到达、结束、Demo |
| T9 设置 UI | ✅ | 开关 + 音量 + 语速 + 试听 |
| T10 工程重生成 | ✅ | 107 Swift 源文件 |
| T11 单测补齐 | ✅ | 新增 U13–U18，共 19 个用例 |
| T12 真机验证 | ⏸ 未执行 | 需真机，清单见 §7，可逐条勾选 |
| T13 回归冒烟 | ⚠️ 部分 | 静态检查通过；构建/单测需 macOS，见 §6 |
| T14 文档 | ✅ | README 新增「语音导航播报」章节 |

**功能已闭环**：开关打开后，规划成功播起始语，导航中按档位播转向，偏航/重算/到达/失败均有播报。

## 2. 文件变更

### 新增

| 文件 | 说明 |
| :--- | :--- |
| `Sources/NinebotDashCore/Voice/VoiceAnnouncementPlanner.swift` | 档位/去重/epoch/中文文案，零音频依赖 |
| `Tests/NinebotDashCoreTests/VoiceAnnouncementPlannerTests.swift` | U1–U12 + U13–U18 + 事件文案，共 19 个用例 |
| `iOSApp/AudioSessionCoordinator.swift` | AVAudioSession 唯一入口 |
| `iOSApp/VoiceNavigationManager.swift` | 发声、队列、中断、路由处理 |

### 修改

| 文件 | 改动 |
| :--- | :--- |
| `NavigationModels.swift` / `.kt` | +`stepIndex`（默认 0，参数表末位） |
| `CyclingNavigationEngine.swift` / `.kt` | 3 处构造点传值 |
| `BackgroundKeepAlive.swift` | 改走 Coordinator；去掉已无意义的 throws |
| `DashboardController.swift` | 设置属性/加载、后台定位、日志、5 处语音接线 |
| `ContentView.swift` | 语音设置区块 |
| `README.md` | 新增「语音导航播报」章节 + 特性条目 + 目录项 |
| `NinebotDash.xcodeproj/project.pbxproj` | 重新生成 |

## 3. 实施中发现的缺陷与修正

按发现顺序，全部已在代码中修复：

| # | 缺陷 | 后果 | 修正 |
| :--- | :--- | :--- | :--- |
| D1 | `AudioSessionCoordinator` 若为 `@MainActor` | `BackgroundKeepAlive.deinit` 无法释放会话 | 改为普通类 + 私有串行队列 + `NSLock` |
| D2 | `tier(forMeters:)` 按枚举正序查找 | `oneKm` 命中一切 ≤1000，`fifty`/`now` 永不可达 | 改为 `allCases.reversed().first` |
| D3 | `distanceText` 阈值 `>= 950` | 双重取整，950 米播成"1.0 公里" | 改为 `>= 1000` |
| D4 | `endSession()` 无条件 `stopAndClear()` | 到达语刚开口就被掐断 | 新增 `endSession(keepSpeaking:)` |
| D5 | 来电中断只清 `current`/`queue` 不停止播放 | `didCancel` 时 `current == nil` → `advance` 提前返回 → **duck 会话永不释放**，音乐一直闷着 | `.began` 分支改为 `stopAndClear()` |
| D6 | 队列无总量上限 | 低帧率下档位堆积，路口过了还在念 | 引入 `maxQueueDepth = 3` |
| D7 | `syncBackgroundLocationDemand()` 在 `startNavigation` 中位置过早 | 调用时 `isNavigationActive` 仍为 false，等于空调用 | 移至 `navHUDState = .planning` 之后 |
| D8 | `planningSucceeded` 里程格式化方法命名含糊 | 可读性差 | 改为 `routeDistanceText` |
| D9 | `arrivingText(destination:)` 有恒等分支 | 死代码，参数恒被忽略 | 改为 `arrivingText()` |

## 4. 关键不变量（改动前必读）

1. `VoiceAnnounceTier.tier(forMeters:)` 的 `reversed()` **不可删除**，否则 `fifty`/`now` 永不可达（U12 守卫）。
2. `plan(hud:)` 中"消费更远档位"的循环是去重正确性核心（U3 守卫）。
3. 队列归属必须用 `current.utterance === utterance` 对象身份；**禁止**用 `isSpeaking` 布尔量。
4. `AudioSessionCoordinator` 是唯一允许出现 `setCategory`/`setActive` 的文件（INV-7）。
   ```sh
   grep -rn "setCategory\\|setActive(" iOSApp/*.swift   # 只应命中 AudioSessionCoordinator.swift
   ```
5. 到达播报必须在 `handleNavigationArrived` 的 guard **之前**。
6. 中文文案只允许出现在 `VoiceAnnouncementPlanner` 的静态工厂里。

## 5. 测试覆盖（26 个用例）

| 用例 | 内容 |
| :--- | :--- |
| U1 | 距离序列按档位各播一次 |
| U2 | 同档连续帧只播一次 |
| U3 | 跳档不补播（起点 200m，不补播 1 公里） |
| U4 | 步骤切换重新起档 |
| U5 | 重算后不重播 |
| U6 | 到达只播一次 |
| U7 | Demo 静默 |
| U8 | 非导航状态静默 |
| U9 | 距离文案（1000→"1.0 公里"、950→"950 米"…） |
| U10 | 长路名省略 |
| U11 | 非法距离返回 nil |
| U12 | **档位边界**（锁死逆序查找） |
| U13 | `endRoute` 推进 epoch，迟到回调不命中 |
| U14 | 直行不报路名 |
| U15 | 整句拼装（含"现在"档） |
| U16 | 里程文案与未知距离兜底 |
| U17 | 重算/到达/起始语均为 high 优先级 |
| U18 | 所有档位文案非空 |
| — | 事件文案逐字断言 |
| D1–D7 | v1.2 播报频次：三档总量、>500m 静默、500 米不带路名、间隔抑制与消费、三档预设差异、运行时切换、事件无档位 |

## 6. 本机未能执行的验证（重要）

本机为 Windows，**无 Swift 工具链、无 Xcode**。以下必须在 macOS/CI 上补跑：

| 命令 | 状态 |
| :--- | :--- |
| `swift test`（19 个用例） | ❌ 未执行 |
| `swift run NinebotDashPreview --self-test` | ❌ 未执行 |
| `xcodebuild -scheme NinebotDash build` | ❌ 未执行 |
| `Tools/sync_themes.py --check` | ✅ 通过 |
| `Tools/sync_whats_new.py --check` | ✅ 通过 |
| `Tools/generate_xcodeproj.py` | ✅ 通过（107 文件） |
| 结构平衡检查（括号配对/权限收敛/依赖扫描） | ✅ 通过 |

为弥补无法运行 XCTest，`VoiceAnnouncementPlanner` 的判定逻辑已逐行移植为等价 JS 并执行 U1–U12，**12/12 通过**（U13–U18 为新增，未移植）。

⚠️ **移植只证明逻辑正确，不证明能编译**。语法、类型、`@MainActor` 隔离、`nonisolated` delegate 方法仍需在 macOS 确认。首次在 Xcode 打开时请优先处理编译错误。

## 7. 真机验证清单（T12）

| # | 场景 | 期望 | 状态 |
| :--- | :--- | :--- | :--- |
| V1 | 投屏 + 导航 + 锁屏 3 分钟 | 档位齐全，每步每档 ≤1 次，音乐被 duck 后恢复 | ☐ |
| V2 | 导航中停止投屏并锁屏 | 继续播报（依赖 T3 后台定位） | ☐ |
| V3 | 人为偏航触发重算 | 播一次"已偏航"，成功后播"路线已更新"，不重播 500 米档 | ☐ |
| V4 | 15 秒内再次偏航 | 不重复播报 | ☐ |
| V5 | 到达瞬间选新目的地 | 到达语完整播出，新起始语不打断 | ☐ |
| V6 | 播报中来电 / 挂断 | 语音暂停并恢复；keepAlive 静音 loop 不中断；**音乐恢复正常音量**（D5 回归） | ☐ |
| V7 | 蓝牙耳机断开 | 从扬声器继续播 | ☐ |
| V8 | 关闭语音开关 | 立即静默，10 秒内零播报 | ☐ |
| V9 | Demo 模式 + 导航演示 | 零播报 | ☐ |
| V10 | 省电模式（低帧率）下导航 | 档位不丢、不重复 | ☐ |

## 8. v1.2 播报频次优化（对齐 Android §10）

依据 `docs/语音导航实现交付说明.md` §10，iOS 端同步落地，两端行为一致。

### 调整内容

| 项 | v1.1（旧） | **v1.2（现行）** |
| :--- | :--- | :--- |
| 档位 | 1km / 500 / 200 / 50 / now（5 档） | **500 / 200 / 50（3 档）** |
| 每步最多播报 | 5 次 | **3 次** |
| 播报间隔 | 无 | **≥ 10 秒**（可调） |
| 500 米档文案 | 带路名 | **只报动作**，200/50 才带路名 |
| 设置项 | 无 | **播报频次：简洁 / 标准 / 详细** |

### 三档预设（与 Android 完全一致）

| 档位 | 最小间隔 | 500 米提前提示 | 存储值 |
| :--- | :--- | :--- | :--- |
| 简洁 | 20 秒 | 关闭 | `quiet` |
| **标准（默认）** | **10 秒** | 开启 | `standard` |
| 详细 | 5 秒 | 开启 | `detailed` |

存储键 `nd_voice_density`，与 Android 同名。

### 实现要点

1. `VoiceAnnounceTier` 枚举收敛为 `fiveHundred / twoHundred / fifty` 三档，`tier(forMeters:)` 上限改为 500。
2. `VoiceAnnounceDensity` 新增，携带 `minGapSeconds` / `includesFiveHundredCue` / 中文 `displayName` / `summary`。
3. `plan(hud:now:)` 新增**注入式单调时钟**参数——不读系统时钟，保证间隔规则可确定性单测。
4. 超间隔时**该档位标记为已消费**（不补播），避免间隔过后用陈旧距离重播。
5. `VoiceAnnouncement.tier` 改为**可选**：事件类播报（起始语/偏航/到达/失败）不是档位调度，一律 `nil`。
6. 密度切换即时生效（`didSet` 同步到 planner），无需重启导航。

### 测试

新增 **D1–D7** 共 7 条用例（三档总量、>500m 静默、500 米档不带路名、间隔抑制与消费、三档预设差异、运行时切换、事件无档位），单测总数 **13 → 26**。

全部 23 条可移植逻辑用例经等价 JS 移植验证 **23/23 通过**。

### 与 Android 实现的差异（有意为之）

| 项 | Android | iOS | 说明 |
| :--- | :--- | :--- | :--- |
| 步骤身份 | `instructionText + nextRoadName` | `(epoch, stepIndex, tier)` | iOS 的 `instructionText` 含距离数字会逐帧变化，不可用作身份（见 iOS 评审 P0-1） |
| 重算后去重 | `spokenKeys.clear()` | 推进 epoch | 清空 + 索引归零会造成重播 |
| 距离取整 | 5 米 | 10 米（<100m）/ 50 米（≥500m） | 沿用 iOS 既有规则 |

## 9. 工作区注意事项

当前 `NinebotDash_navi` 中同时存在**另一条并行的 Android 语音导航改动**（`AndroidVoiceNavigationManager.kt`、`DashboardRuntime.kt`、`SettingsSheet.kt` 等），不属于本次 iOS 交付范围。本次 iOS 改动与它无重叠文件，但 `git status` 会一并显示。

## 10. 待办

- 在 macOS 上首次编译并修复编译错误（最高优先级）
- 跑 `swift test` 确认 **26 个用例**
- 按 §7 执行真机验证 V1–V10（V3 描述已按 3 档更新）
- 真机确认「播报频次」切换后立即生效、重启后保持
