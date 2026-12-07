# iOS 语音导航 · 实施任务清单（T0–T14）

> 配套：`docs/iOS语音导航功能实施指导方案.md`（v2.0 终版）。
> 本文是**执行契约**：按编号顺序做，每张卡的"验收"全绿才可进入下一张。
> **禁止**跨卡并行修改同一文件；**禁止**跳过 T1 直接写播放器。

---

## 0. 执行约定

### 0.1 通用规则

1. 每张卡开工前先读该卡"依赖"列出的文件当前内容，**不要凭记忆改**。
2. 每张卡完成后必须执行"验收"列出的命令/检查，并在提交说明中附结果。
3. 只允许修改本卡"涉及文件"列出的文件；需要越界时先停下来报告。
4. 所有新增 Swift 文件必须先建文件、后跑 `generate_xcodeproj.py`，不要手改 pbxproj。
5. 中文文案只允许出现在 `VoiceAnnouncementPlanner` 的工厂方法里（INV），不得散落在 manager/UI。
6. 遇到规格未覆盖的分支：**停下报告**，不要自行发明行为。

### 0.2 计划的并行度

| 阶段 | 任务 | 可并行 |
| :--- | :--- | :--- |
| 地基 | T1、T2 | 两者互不影响，可并行 |
| 逻辑 | T3、T4 | T4 依赖 T1；T3 依赖 T4 的调用点形态，建议串行 |
| 发声 | T5、T6 | T5 依赖 T2、T4 |
| 接线 | T7、T8、T9 | 依赖 T5；三者改不同区域，可并行 |
| 收尾 | T10–T14 | 串行 |

### 0.3 里程碑

- **M1（T1–T6）**：逻辑与发声闭环，可在前台手动验证。
- **M2（T7–T9）**：完整集成 + 设置 UI，功能可用。
- **M3（T10–T14）**：后台场景、工程、测试、回归、文档。

---

## T0 · 环境与基线确认（只读，不改代码）

**目标**：确认工作区干净、CI 基线通过，避免把既有问题误判为本功能引入。

**步骤**
1. 确认 `git status` 干净；记录当前 HEAD。
2. 运行基线：
   - `swift run NinebotDashPreview --self-test`
   - `swift test`
   - `python3 Tools/sync_themes.py --check`
   - `python3 Tools/sync_whats_new.py --check`

**验收**：四条命令全部通过；不通过则**先报告，不开始 T1**。

**涉及文件**：无。

---

## T1 · 核心层增加 `stepIndex`（C1 · INV-2 的前提）

**目标**：为播报提供稳定的步骤身份，同时保持 Swift/Kotlin 孪生一致。

**依赖**：`NavigationModels.swift`、`CyclingNavigationEngine.swift`、Android 对应两文件。

**步骤**
1. `Sources/NinebotDashCore/Navigation/NavigationModels.swift`
   - `NavigationHUDState` 新增 `public let stepIndex: Int`；
   - `init` 增加 `stepIndex: Int = 0`（**放在参数表靠后、带默认值**，避免影响既有调用点）。
2. `Sources/NinebotDashCore/Navigation/CyclingNavigationEngine.swift`：3 处 `NavigationHUDState(...)` 构造点（约 `484`、`580`、`853`）传入 `stepIndex`：
   - 主路径（`484` 附近）传 `activeStepIdx`；
   - Demo 路径（`580` 附近）传一个随 leg 变化的值（可传 `legIndex`，但**必须保证同一 leg 内不变**）；
   - 空/规划路径（`853` 附近）传 `0`。
3. Kotlin 孪生：`NavigationModels.kt` 的 `data class NavigationHUDState` 末尾加 `val stepIndex: Int = 0`；`CyclingNavigationEngine.kt` 的 3 处构造点（约 `413`、`665`、`741`）同步传值。

**验收**
- `swift test` 通过（既有 3000+ 行断言不回归）；
- `grep -c "stepIndex" Sources/NinebotDashCore/Navigation/NavigationModels.swift` ≥ 3；
- Kotlin 侧 `stepIndex = ` 出现在 3 处构造点；
- `python3 Tools/sync_themes.py --check` 通过（确认 HUD 增字段不影响主题转译）。

**风险**：若既有测试用全参数构造 `NavigationHUDState`，默认值可避免改动；若用位置参数，需补 `stepIndex: 0`。

---

## T2 · AudioSessionCoordinator（C2 · INV-7）

**目标**：把 AVAudioSession 收敛到唯一入口，**独立于语音功能也要落地**（消除 KeepAlive 单点隐患）。

**依赖**：`iOSApp/BackgroundKeepAlive.swift` 全文。

**步骤**
1. 新建 `iOSApp/AudioSessionCoordinator.swift`：
   - `@MainActor final class`，`static let shared`；
   - `setKeepAliveActive(_:)`、`setSpeechActive(_:)`；
   - 内部 `apply()`：`speechWanted ? [.duckOthers] : [.mixWithOthers]`；任一为 true 则 `setActive(true)`，全 false 才 `setActive(false, options: .notifyOthersOnDeactivation)`；
   - `setSpeechActive(false)` 延迟 300 ms 生效（可取消的 `Task`）。
2. 改 `BackgroundKeepAlive`：
   - `configureAndActivateAudioSession()`（`65-69`）→ `AudioSessionCoordinator.shared.setKeepAliveActive(true)`；
   - `stop()`（`53`）与 `handlePlaybackFailure()`（`61`）→ `setKeepAliveActive(false)`；
   - **保留**中断/路由监听逻辑不变。
3. 文件顶部保持 `#if os(iOS)` 包裹。

**验收**
- `grep -rn "setCategory\\|setActive" iOSApp/*.swift` 的结果中，`setCategory` 只出现于 `AudioSessionCoordinator`；
- 未启用语音时，投屏启停行为与改动前一致（真机：投屏 30 s，仪表画面不断连，日志无新增错误）；
- 新增文件后运行 `python3 Tools/generate_xcodeproj.py`，Xcode 可编译。

**风险**：`setCategory` 切换会触发 `.categoryChange` 路由通知 → `resumePlaybackIfNeeded`；确认此时 `player.isPlaying == true` 使其成为空操作。

---

## T3 · 后台定位随导航开启（C3）

**目标**：让"导航中"也保持后台定位，使锁屏播报成立。

**依赖**：`DashboardController.swift` 的 `1786/1827` 区域、`LocationMotionProvider.setBackgroundLocationEnabled`、`1034-1040`。

**步骤**
1. `DashboardController` 新增 `private func syncBackgroundLocationDemand()`，条件 `isStreamingToNinebot || isNavigationActive`。
2. 替换现有两处直接调用（`1786`、`1827`）为调用该函数。
3. 在 `startNavigation`（`3742` 进入后）、`stopNavigation`（`3822`）、`handleNavigationArrived`（`3838`）、`isDemoMode.didSet`（`1034`）补充调用。
4. 函数实现必须**幂等**：先读当前期望值，与上次已应用值相同则直接返回。

**验收**
- 真机：只导航不投屏 → 锁屏 2 分钟后 HUD 仍在更新（日志可见 GPS 新鲜）；
- 投屏行为不变；停止导航且不投屏时，后台定位关闭；
- `LocationMotionProvider.swift` **无改动**（diff 为空）。

**风险**：`authorizedWhenInUse` 时 `setBackgroundLocationEnabled(true)` 会请求 Always 授权并弹窗；被拒时不得影响前台导航，需在 `onLog` 记录原因。

**回滚**：若产品否决 C3，删除本卡全部改动即可，其余任务不受影响（语音退化为"投屏场景后台可用"）。

---

## T4 · VoiceAnnouncementPlanner（INV-1/2/3/4/5/8）

**目标**：纯逻辑的播报决策器，全部可单测。

**依赖**：终版方案 §4.1–§4.6 的参考实现。

**步骤**
1. 新建 `Sources/NinebotDashCore/Voice/VoiceAnnouncementPlanner.swift`，直接采用方案 §4.6 代码（含 `distanceText` 与全部事件工厂）。
2. 确认无 `import AVFoundation` / `UIKit`。
3. 新建 `Tests/NinebotDashCoreTests/VoiceAnnouncementPlannerTests.swift`，实现 U1–U12。

**验收**
- 12 个用例全绿（**U12 档位边界必测**，否则逆序查找写反也不会被发现）；
- `grep -c "AVFoundation\\|UIKit" Sources/NinebotDashCore/Voice/VoiceAnnouncementPlanner.swift` 为 0；
- `swift test` 整体通过。

**注意**：以下三张用例是**最容易写错**的，必须存在且必须真跑通：

- U3 跳档不补播；
- U11 非法距离返回 nil；
- **U12 档位边界** —— 若 `tier(forMeters:)` 按枚举正序查找，任何 `d ≤ 1000` 都会先命中 `oneKm`，导致 `.fifty`/`.now` 永不触发；本用例是唯一的守卫。

---

## T5 · VoiceNavigationManager · 发声与队列（INV-6）

**目标**：把 planner 的决策变成真实语音，队列与 delegate 归属正确。

**依赖**：T2 的 Coordinator、T4 的 planner。

**步骤**
1. 新建 `iOSApp/VoiceNavigationManager.swift`，`#if os(iOS)` 包裹：
   - `@MainActor final class VoiceNavigationManager: NSObject, AVSpeechSynthesizerDelegate`；
   - 属性：`synthesizer`、`voice`、`planner`、`isEnabled`、`volume`、`rate`、`sessionActive`、`current/queue`、`lastArrivalKey`；
   - `consumeHUD(_:)` → `planner.plan(hud:)`；
   - `announce(_:)` 供事件类调用；
   - `beginSession(...)` / `endSession()` / `stopAndClear()` / `playSample()`。
2. 实现 §4.8 的 `PendingSpeech` + `advance(from:)`（`didFinish` 与 `didCancel` 都走同一校验）。
3. 语音开始/结束调用 `AudioSessionCoordinator.shared.setSpeechActive`。
4. 音色解析：`zh-CN` 优先，取不到降级 `AVSpeechSynthesisVoice(language: "zh-CN")`；失败静默记日志，不弹窗。

**验收**
- 前台手动播 `playSample()` 能出声；
- 连续触发 3 条 high 播报，不出现叠句；
- `grep -c "isSpeaking" iOSApp/VoiceNavigationManager.swift` 为 0（不得用裸布尔量）。

---

## T6 · 设置属性与持久化

**目标**：开关/音量/语速落到 `DashboardController`。

**依赖**：`1210-1212`、`1545` 的既有模式。

**步骤**
1. `1210` 附近新增：
   ```swift
   @Published var voiceNavEnabled: Bool = false {
       didSet {
           UserDefaults.standard.set(voiceNavEnabled, forKey: "nd_voice_nav")
           voiceNav.isEnabled = voiceNavEnabled
           if !voiceNavEnabled { voiceNav.stopAndClear() }
       }
   }
   @Published var voiceVolume: Double = 0.8 {
       didSet {
           UserDefaults.standard.set(voiceVolume, forKey: "nd_voice_volume")
           voiceNav.volume = Float(voiceVolume)
       }
   }
   @Published var voiceSpeechRate: Double = 0.51 {
       didSet {
           UserDefaults.standard.set(voiceSpeechRate, forKey: "nd_voice_rate")
           voiceNav.rate = Float(voiceSpeechRate)
       }
   }
   ```
   > didSet 遵循 `keepAliveEnabled`（`1210-1211`）的既有风格：**只持久化**，不做副作用扩散；`stopAndClear()` 是唯一允许的副作用，保证关开关立刻静默。
2. `1545` 附近读取上述三个键（用 `d.object(forKey:) != nil` 判断后再赋值，与既有风格一致）。
3. `1434` 附近新增 `private let voiceNav = VoiceNavigationManager()`。

**验收**：改设置后杀进程重启，值保持；默认值为 `false / 0.8 / 0.51`。

---

## T7 · 三处回调接线

**目标**：接上 HUD/到达/偏航三类事件。

**依赖**：`3399-3413`。

**步骤**
1. `onNavigationHUDChanged`（`3399`）：`self?.voiceNav.consumeHUD(hud)`。
2. `onNavigationArrived`（`3404`）：仅调用 `announceArrival`；**不要**在此清空会话（清理放在 T8 的 `handleNavigationArrived`）。
3. `onRequestReroute`（`3409`）：加 `voiceNav.announce(.rerouting())`。

**验收**：真机导航时，转向档位按距离播报；Demo 模式零播报。

---

## T8 · 导航生命周期接线（含两处易错点）

**目标**：起始语、偏航重算成功、到达语、结束清理。

**依赖**：方案 §2.3 行号表。

**步骤**
1. 规划成功（`3793-3797` 之后）：`voiceNav.beginSession(destination: poi.name, totalMeters: route.totalDistanceMeters)` —— 内部推进 epoch 并播起始语。
2. 规划失败（`3816` 同处）：`voiceNav.announce(.planningFailed())` + `voiceNav.endSession()`。
3. **重算成功**（`3894` 的 `startRoute(isReroute: true)` 之后，**当前没有播报调用，需新增**）：调用 `voiceNav.beginSession(destination: route.destinationName, totalMeters: route.totalDistanceMeters, isReroute: true)` —— `beginSession` 内部按 `isReroute` 决定播"已为您规划…"还是 `rerouteSucceeded(destination:)`，两种情况都**推进 epoch**（INV-5）。
4. **到达**（`3838` 函数**最开头**，早于 `3842` 的 guard）：`voiceNav.announceArrival(destinationName)` —— 内部按 `(epoch, destination)` 去重。
5. `stopNavigation`（`3822`）：`voiceNav.stopAndClear()`。
6. `isDemoMode.didSet`（`1034`）：`voiceNav.setSessionActive(false)`（幂等）。

**验收**
- 到达语在"到达瞬间立即重规划"的场景下仍播出（V5）；
- 重算后不重播 1 公里档（V3）；
- 连点两次目的地只播一次起始语。

---

## T9 · 设置 UI

**目标**：开关 + 音量 + 语速 + 试听。

**依赖**：`ContentView.swift:1893` 与 `SettingsLabel`（`1690`，fileprivate 同文件可用）。

**步骤**
1. 在 `1893` 的 `Toggle(keepAliveEnabled)` 之后插入语音 Toggle：
   - title "骑行语音导航"、subtitle "转向、偏航与到达由 iPhone 语音播报，不上传任何数据"、icon `speaker.wave.2.fill`、tint `DS.accent`。
2. 开启时显示：音量 `Slider(0.3...1.0)`、语速 `Slider(0.42...0.60)`、`Button("试听语音")`。
3. 若不实施 C3，subtitle 必须补一句"锁屏播报需在投屏状态下"。
4. 若实施 C3，补一句耗电提示。

**验收**：UI 在浅色/深色主题下均正常；试听按钮在关闭开关时禁用。

---

## T10 · 工程重生成（A10 · 强制）

**目标**：让新文件进入编译。

**步骤**
1. `python3 Tools/generate_xcodeproj.py`
2. `git diff NinebotDash.xcodeproj/project.pbxproj` 应包含 `VoiceNavigationManager.swift`、`AudioSessionCoordinator.swift` 两个新引用。
3. Xcode 打开工程，Clean Build 一次。

**验收**：pbxproj 出现两个新文件；`xcodebuild ... build` 通过；无 "cannot find type" 报错。

---

## T11 · 单测补齐与 CI 对齐

**步骤**
1. 复核 U1–U12 全部存在且断言与方案 §7.1 一致。
2. 为事件工厂补 3 条文案断言（起始语含目的地与里程、偏航语、到达语）。
3. `swift test` 本地全绿。

**验收**：CI 的 "Verify Cross-Platform Theme & What's New Sync, Self-Test & XCTest" 步骤可通过。

---

## T12 · 真机验证（V1–V10）

**步骤**：按方案 §7.2 逐条执行，记录实测结果；重点：
- V1 投屏 + 导航 + 锁屏 3 分钟；
- V6 播报中来电/挂断，确认保活 loop 未中断；
- V10 省电模式下档位不丢。

**验收**：10 条全部有明确结论；任何失败项回到对应任务卡修复，不得标记"已知问题"了事。

---

## T13 · 回归与冒烟

**步骤**
1. `swift run NinebotDashPreview --self-test`
2. `swift test`
3. `python3 Tools/sync_themes.py --check` / `sync_whats_new.py --check`
4. 投屏 5 分钟：画面帧率、HUD、日志无异常。

**验收**：全绿；`git diff --stat` 与方案 §3.3 文件清单一致（不多改文件）。

---

## T14 · 文档与变更记录

**步骤**
1. `README.md` 功能清单补"骑行语音导航"；
2. `RELEASE_NOTES.md` 增加本次条目；
3. 若上线用户可见开关，按仓库既有流程更新 `WHATS_NEW.json`（`Tools/sync_whats_new.py`）；
4. 在 `docs/iOS语音导航功能实施指导方案.md` 末尾追加"实施记录"：实际行号、与规格的偏差、遗留项。

**验收**：文档与实际代码一致；偏差项已回写。

---

## 附录 A · 完成定义（DoD）

一个任务卡"完成"必须同时满足：

1. 代码符合方案 §3.2 全部 INV；
2. 该卡"验收"全部通过并附证据；
3. 未修改"涉及文件"以外的文件；
4. 新增文件已进入 pbxproj；
5. 提交说明包含：卡片编号、验收命令与结果、遗留项。

## 附录 B · 停线与上报条件

出现以下任一情况，**立即停止并上报**，不要自行绕过：

- T0 基线不通过；
- T1 导致既有测试失败且无法用默认参数解决；
- T2 改造后 KeepAlive 静音 loop 在投屏中失效；
- T3 被产品否决（转 §5.3 降级路径，由人决定）；
- 规格与源码事实冲突（例如 §4 引用的字段在仓库中不存在）；
- 需要修改 §3.3 清单以外的文件。
