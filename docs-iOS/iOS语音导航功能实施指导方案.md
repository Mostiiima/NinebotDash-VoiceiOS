# iOS 语音导航 · 终版可行性分析与实施指导方案

> 版本：v2.0（终版）· 日期：2026-12-06
> 定位：**可直接交给执行 AI 作为实施契约的权威规格**。工程决策以本文为准，不得再引用 v1.0 设计稿中与本文冲突的部分。
> 前序：`docs/iOS语音导航功能详细设计.md`（v1.0 草案）、`docs/iOS语音导航功能详细设计-可行性评审与修正.md`（可行性评审）
> 配套：`docs/iOS语音导航功能实施任务清单.md`（T0–T14 任务卡，执行顺序与验收）

---

## 0. 给执行 AI 的使用说明

1. **先读本文全文，再读任务清单**。本文定义"做成什么样"，任务卡定义"按什么顺序做、每步怎么算完成"。
2. 本文第 2 节的代码事实已逐条核对过源码，**可直接作为依赖，不要重新猜测**；若发现与仓库现状不符，以仓库为准并回写本文。
3. 本文第 3、4 节的算法与不变式是**硬约束**。文中标注 `必须` 的行为不得简化；标注 `参考实现` 的代码必须通过测试才可采信。
4. 本文第 6 节是**反模式清单**，其中每一条都是评审中确认会导致实际故障的写法，禁止采用。
5. 每完成一张任务卡，必须满足该卡的"验收"条件才能进入下一张。**禁止跳过 T1 直接写播放器**。
6. 无法完成或发现规格有误时：**停下来报告，不要自行降级设计**。

---

## 1. 结论与范围

**结论：功能可行，v1.0 可交付。** 技术选型（`AVSpeechSynthesizer` 端侧合成）无网络、无第三方依赖；复用面（后台音频权限、HUD 数据、三处回调、设置模式）全部核实存在。

可行性成立的**三个前置条件**（缺一即需降级范围）：

| 编号 | 前置条件 | 状态 |
| :--- | :--- | :--- |
| C1 | 核心层增加一个只读 `stepIndex: Int` 字段（Swift + Kotlin 孪生同步），用于稳定步骤身份 | 待实施（T1） |
| C2 | 引入 `AudioSessionCoordinator` 并在播报时启用 `.duckOthers` | 待实施（T2） |
| C3 | 后台定位在"导航会话中"也保持开启（不再仅限投屏期间） | 待实施（T3） |

C3 若被否决，则 **G3（后台可用）降级为"仅投屏场景下后台可用"**，其余功能不受影响。

### 1.1 本期范围

- iOS 端骑行导航语音播报：转向档位、到达、偏航、重算、规划失败、规划成功；
- 设置项：总开关、音量、语速、试听；
- 单元测试 + 真机验证矩阵。

### 1.2 明确不做

- Android/Kotlin 端播报实现（仅同步 `NavigationHUDState` 的字段，保持孪生可编译）；
- 第三方 TTS、在线语音、离线声学模型；
- 多语言（仅 zh-CN）；
- 仪表投屏画面改动（语音与画面完全解耦）；
- 语音唤醒/语音指令（只播报，不识别）。

---

## 2. 已验证的代码事实（可作契约依赖）

以下均逐条比对源码确认，**执行阶段不需要再验证**。

### 2.1 音频与后台

| 事实 | 位置 |
| :--- | :--- |
| `UIBackgroundModes` 已含 `location` / `audio` / `bluetooth-central` | `iOSApp/Info.plist:40-45` |
| `BackgroundKeepAlive` 以 `.playback + .mixWithOthers` 激活 session | `iOSApp/BackgroundKeepAlive.swift:65-69` |
| `stop()` 会 `setActive(false, options: .notifyOthersOnDeactivation)` | `iOSApp/BackgroundKeepAlive.swift:53` |
| 已监听 `interruptionNotification` 与 `routeChangeNotification`，并在 `.oldDeviceUnavailable/.newDeviceAvailable/.categoryChange` 时 `resumePlaybackIfNeeded` | `iOSApp/BackgroundKeepAlive.swift:100-145` |

> 关键含义：**语音不能假设 audio session 恒为激活态**。KeepAlive 只在投屏期间运行，停止投屏即 `setActive(false)`。

### 2.2 导航数据与回调

| 事实 | 位置 |
| :--- | :--- |
| `NavigationHUDState` 字段齐备（含 `maneuver/nextTurnDistanceMeters/nextRoadName/instructionText/isDemoRoute/status`），**不含** `roadName` | `Sources/NinebotDashCore/Navigation/NavigationModels.swift:225-317` |
| `NavigationManeuver` 11 种 + `shortChineseAction` | `NavigationModels.swift:40-89` |
| `instructionText` 取高德原文 `curStep.instruction`（**距离数字嵌在句内**） | `CyclingNavigationEngine.swift:382-400` |
| 引擎内部已有 `activeStepIdx` 与 `flattened[].stepIndex` | `CyclingNavigationEngine.swift:41, 369-376` |
| `startRoute(isReroute:)` 会把 `matchedCumulativeMeters` 归零并重建步骤 | `CyclingNavigationEngine.swift:100-116` |
| 三个回调声明 | `DashboardController.swift:103-105` |
| 三个回调接线（`Task { @MainActor }` 内） | `DashboardController.swift:3399-3413` |
| HUD 回调：状态变化立即触发，否则每 0.6 s 一次 | `DashboardController.swift:574-578` |
| **按需渲染路径也会推 `navEngine.update` 并触发 `onNavigationArrived`，但不触发 `onNavigationHUDChanged`** | `DashboardController.swift:705-755, 874-886` |

### 2.3 导航生命周期锚点（行号已实测）

| 语义 | 行号 |
| :--- | :--- |
| `startNavigation` 入口 | `3742` |
| 规划成功：`startRoute(isReroute: false)` / `navInfoMessage = "路线已就绪"` | `3793 / 3797` |
| 规划失败：`markPlanningFailed()` / `navErrorMessage = …` | `3810 / 3816` |
| `stopNavigation` | `3822` |
| `handleNavigationArrived` | `3838`，其中 `guard navEngine.currentStatus == .idle … else { return }` 在 `3842` |
| `triggerAutomaticReroute` | `3863` |
| 重算成功 `startRoute(isReroute: true)` / 日志 | `3894 / 3896` |
| 重算失败 `markRerouteFailed()` | `3903` |
| `isDemoMode` / `keepAliveEnabled` 属性 | `1034 / 1210` |
| 私有属性块（`keepAlive` 所在） | `1434` |
| 设置加载 `keepAliveEnabled = d.bool` | `1545` |
| 投屏启停：`setBackgroundLocationEnabled(true/false)` | `1786 / 1827` |
| 设置 UI `Toggle(keepAliveEnabled)` | `ContentView.swift:1893` |
| `SettingsLabel` 定义 | `ContentView.swift:1690`（fileprivate，同文件可用） |

### 2.4 工程与构建

| 事实 | 含义 |
| :--- | :--- |
| `Tools/generate_xcodeproj.py` 用 `collect_swift_sources("iOSApp")` 全量扫描生成 `project.pbxproj` | **新增 .swift 后必须重跑并提交 pbxproj** |
| `Package.swift`：iOS 16 / macOS 13，只有一个测试 target `Tests/NinebotDashCoreTests` | **iOSApp 层无测试能力**；可测逻辑必须放 `Sources/NinebotDashCore` |
| CI `.github/workflows/build-ios-ipa.yml`：先 `swift test`，再 `xcodebuild` | 单测必须能在 macOS 上无音频栈地跑通 |
| `Tools/sync_themes.py` 只转译主题文件，**不校验 HUD 字段一致性** | 改 `NavigationHUDState` 不会破坏主题同步 |

> 结论：**播报策略必须做成纯值类型放进 `Sources/NinebotDashCore`**，这是能通过 CI 的唯一方式。这属于"新增文件、不改既有代码"，与"核心算法零改动"不冲突。

---

## 3. 最终架构与硬约束

### 3.1 分层

```
RenderPipeline（每 0.6s / 状态变化）
  ├─ onNavigationHUDChanged ──┐
  ├─ onNavigationArrived ─────┼──> DashboardController（接线 + 设置持久化）
  └─ onRequestReroute ────────┘         │
                                        ▼
                        VoiceNavigationManager  (iOSApp, @MainActor)
                          ├─ VoiceAnnouncementPlanner  (Core, 纯值类型, 可单测)
                          ├─ AVSpeechSynthesizer + 队列
                          └─ AudioSessionCoordinator (iOSApp, @MainActor)
                                        │
                                        ▼
                              AVAudioSession (.playback + duck/mix)
                                        ▼
                            扬声器 / 蓝牙耳机 / CarPlay
```

### 3.2 硬约束（违反即视为实现错误）

| 编号 | 约束 | 说明 |
| :--- | :--- | :--- |
| **INV-1** | 播报策略全部逻辑位于 `VoiceAnnouncementPlanner`（Core），不依赖 AVFoundation/UIKit | 保证 `swift test` 可覆盖 |
| **INV-2** | 步骤身份只用 `(epoch, stepIndex, tier)` 三元组，**禁止**用 `instructionText` 或任何含距离数字的字符串做身份 | 见 §6 反模式 A1 |
| **INV-3** | 距离档位是**互斥区间**，每帧至多产生一个候选；更远的档位在更近档位触发时**一并消费**，**不得补播** | 见 §6 反模式 A2 |
| **INV-4** | 文案中的距离取**实际距离**并按 §4.4 规则格式化；档位阈值只用于调度，不用于文案 | 见 §4.4 |
| **INV-5** | 任何 `startRoute`（首次或重算）都必须**推进 epoch**；禁止只 `clear()` 已播集合 | 见 §6 反模式 A3 |
| **INV-6** | 队列状态以 `AVSpeechUtterance` **对象身份**判定归属；`didFinish` 与 `didCancel` 走同一套校验 | 见 §4.7 |
| **INV-7** | 所有 `AVAudioSession` 操作只能经 `AudioSessionCoordinator`，其它文件禁止直接 `setCategory`/`setActive` | 见 §5 |
| **INV-8** | Demo 模式、非导航状态、关闭开关三种情况下，`plan` 必须返回 `nil` | — |

### 3.3 文件清单

| 文件 | 类型 | 职责 |
| :--- | :--- | :--- |
| `Sources/NinebotDashCore/Voice/VoiceAnnouncementPlanner.swift` | 新增 | 档位、去重、epoch、文案、距离格式化（纯值类型） |
| `Sources/NinebotDashCore/Navigation/NavigationModels.swift` | 改 | `NavigationHUDState` 增 `stepIndex` |
| `Sources/NinebotDashCore/Navigation/CyclingNavigationEngine.swift` | 改 | 3 处构造点传入 `stepIndex` |
| `Tests/NinebotDashCoreTests/VoiceAnnouncementPlannerTests.swift` | 新增 | 覆盖 §7.1 全部单测 |
| `iOSApp/AudioSessionCoordinator.swift` | 新增 | AVAudioSession 唯一入口 |
| `iOSApp/VoiceNavigationManager.swift` | 新增 | 发声、队列、中断、接线适配 |
| `iOSApp/BackgroundKeepAlive.swift` | 改 | 改走 Coordinator |
| `iOSApp/DashboardController.swift` | 改 | 属性、设置、接线、后台定位 |
| `iOSApp/ContentView.swift` | 改 | 设置 UI |
| `iOSApp/LocationMotionProvider.swift` | **不改** | 复用既有 `setBackgroundLocationEnabled` |
| `NinebotDash.xcodeproj/project.pbxproj` | 重新生成 | `python3 Tools/generate_xcodeproj.py` |
| `AndroidApp/core/.../navigation/NavigationModels.kt` + `CyclingNavigationEngine.kt` | 改 | 孪生同步 `stepIndex`（仅保证 Kotlin 可编译） |

---

## 4. 核心算法规范（VoiceAnnouncementPlanner）

### 4.1 状态

```swift
public struct VoiceAnnouncementPlanner: Sendable {
    public private(set) var epoch: UInt64 = 0        // 每条路线唯一，单调递增
    public private(set) var step: Int = 0            // 当前步骤，来自 hud.stepIndex
    private var spoken: Set<VoiceAnnounceKey> = []   // (epoch, step, tier)
    private var lastDistance: Double = .infinity     // 仅用于降级启发式
    private var arrivalAnnounced = false
}
```

### 4.2 档位定义（互斥区间）

| 档位 | 覆盖区间（米） | 语义 |
| :--- | :--- | :--- |
| `oneKm` | (500, 1000] | 首次提示 |
| `fiveHundred` | (200, 500] | |
| `twoHundred` | (50, 200] | |
| `fifty` | (15, 50] | |
| `now` | [0, 15] | 立即动作 |

`tier(forMeters:)` 返回**唯一**档位：**从最小阈值向上找第一个满足 `d <= threshold` 的档**（等价于逆序遍历，见参考实现）；`d > 1000` 返回 `nil`。

> ⚠️ 这是实现时最容易写错的一处：若按枚举正序（`oneKm → now`）查找，任何 `d <= 1000` 都会先命中 `oneKm`，`.now` 与 `.fifty` 永远不可达。U12 用例专门锁死这个边界。

### 4.3 一帧的处理顺序（必须按此顺序）

1. `status` 必须为 `.navigating` 或 `.rerouting`；
2. `isDemoRoute` 为 `true` → 返回 `nil`；
3. `step = hud.stepIndex`；
4. 若 `maneuver == .arrive` → 走到达分支（每 epoch 只播一次"即将到达目的地"），**不再播转向**；
5. 取当前距离的档位；`nil` 则返回 `nil`；
6. **把比当前档更远的所有档位标记为已消费**（写入 `spoken`）；
7. 当前档位已在 `spoken` 中 → 返回 `nil`；否则写入并返回文案。

### 4.4 距离文案规则（确定性、可测）

```swift
static func distanceText(_ d: Double) -> String {
    if d >= 1000 { return String(format: "%.1f 公里", (d / 100.0).rounded() / 10.0) }
    if d >= 500  { return "\(Int((d / 50.0).rounded()) * 50) 米" }
    if d >= 100  { return "\(Int((d / 10.0).rounded()) * 10) 米" }
    return "\(max(10, Int((d / 10.0).rounded()) * 10)) 米"
}
```

- `.now` 档不输出距离，直接 `"现在" + 动作`；
- **禁止**复用 `navigationSummaryLine` 里给屏显用的 `max(5, …)` 规则（会在 3 米处仍播"前方 5 米"）。

### 4.5 文案模板

| 场景 | 模板 | 示例 |
| :--- | :--- | :--- |
| 转向（普通） | `前方 {距离}{动作}{，进入{路名}}` | 前方 200 米左转，进入望京街 |
| 转向（临近） | `现在{动作}{，进入{路名}}` | 现在左转，进入望京街 |
| 到达口径 | `即将到达目的地` | — |
| 已到达 | `已到达目的地，导航结束` | — |
| 规划成功 | `已为您规划到{目的地}的路线，全程{里程}` | …全程 3.2 公里 |
| 已偏航 | `已偏航，正在重新规划路线` | — |
| 重算成功 | `路线已更新，继续前往{目的地}` | — |
| 规划失败 | `路线规划失败，请检查网络后重试` | — |
| 试听 | `前方 200 米左转，进入望京街` | — |

路名规则：`nextRoadName` 非空、长度 ≤ 12 字、且 `maneuver != .straight` 时才追加"进入{路名}"；其余一律省略（骑行速度下长路名无意义）。**不做按字数截断**。

### 4.6 参考实现（可直接采用，必须通过 §7.1 单测）

```swift
// Sources/NinebotDashCore/Voice/VoiceAnnouncementPlanner.swift
import Foundation

public enum VoiceAnnouncePriority: Int, Sendable, Comparable {
    case normal = 1
    case high = 2
    public static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }
}

public enum VoiceAnnounceTier: Int, CaseIterable, Sendable, Comparable {
    case oneKm = 0, fiveHundred = 1, twoHundred = 2, fifty = 3, now = 4

    public var thresholdMeters: Double {
        switch self {
        case .oneKm: return 1000
        case .fiveHundred: return 500
        case .twoHundred: return 200
        case .fifty: return 50
        case .now: return 15
        }
    }

    public static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }

    /// 唯一档位：取"能覆盖 d 的最小阈值"；d > 1000 或非法值返回 nil。
    /// 注意必须**逆序**查找——正序会永远命中最大的 oneKm，导致 .now/.fifty 不可达。
    public static func tier(forMeters d: Double) -> VoiceAnnounceTier? {
        guard d.isFinite, d >= 0, d <= 1000 else { return nil }
        return allCases.reversed().first { d <= $0.thresholdMeters }
    }
}

public struct VoiceAnnounceKey: Hashable, Sendable {
    public let epoch: UInt64
    public let step: Int
    public let tier: Int
}

public struct VoiceAnnouncement: Equatable, Sendable {
    public let text: String
    public let tier: VoiceAnnounceTier
    public let priority: VoiceAnnouncePriority
    public init(text: String, tier: VoiceAnnounceTier, priority: VoiceAnnouncePriority) {
        self.text = text; self.tier = tier; self.priority = priority
    }
}

public struct VoiceAnnouncementPlanner: Sendable {
    public private(set) var epoch: UInt64 = 0
    public private(set) var step: Int = 0
    private var spoken: Set<VoiceAnnounceKey> = []
    private var arrivalAnnounced = false

    public init() {}

    /// 新路线（首次规划或偏航重算成功）：推进 epoch 并清空去重集合。
    public mutating func beginRoute() {
        epoch &+= 1
        spoken.removeAll(keepingCapacity: true)
        step = 0
        arrivalAnnounced = false
    }

    /// 停止/结束导航：推进 epoch，确保迟到的回调不会命中。
    public mutating func endRoute() { beginRoute() }

    public mutating func plan(hud: NavigationHUDState) -> VoiceAnnouncement? {
        guard hud.status == .navigating || hud.status == .rerouting else { return nil }
        guard !hud.isDemoRoute else { return nil }

        // INV-4/U11：距离非法（nan/±inf）时不播报，也不改动状态
        let raw = hud.nextTurnDistanceMeters
        guard raw.isFinite, raw >= 0 else { return nil }
        step = hud.stepIndex
        let distance = raw

        if hud.maneuver == .arrive {
            guard !arrivalAnnounced else { return nil }
            arrivalAnnounced = true
            return VoiceAnnouncement(text: "即将到达目的地", tier: .now, priority: .normal)
        }

        guard let tier = VoiceAnnounceTier.tier(forMeters: distance) else { return nil }

        // INV-3：消费所有更远的档位
        for t in VoiceAnnounceTier.allCases where t < tier {
            spoken.insert(VoiceAnnounceKey(epoch: epoch, step: step, tier: t.rawValue))
        }

        let key = VoiceAnnounceKey(epoch: epoch, step: step, tier: tier.rawValue)
        guard !spoken.contains(key) else { return nil }
        spoken.insert(key)
        return VoiceAnnouncement(
            text: Self.text(for: tier, distance: distance, hud: hud),
            tier: tier,
            priority: .normal
        )
    }

    // MARK: - 文案

    static func text(for tier: VoiceAnnounceTier, distance: Double, hud: NavigationHUDState) -> String {
        let act = hud.maneuver.shortChineseAction
        let tail = roadTail(hud)
        if tier == .now { return "现在" + act + tail }
        return "前方 " + distanceText(distance) + act + tail
    }

    /// 路名 ≤12 字且非直行时才追加；否则省略（见 §4.5）
    static func roadTail(_ hud: NavigationHUDState) -> String {
        let road = hud.nextRoadName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hud.maneuver != .straight, !road.isEmpty, road.count <= 12 else { return "" }
        return "，进入" + road
    }

    /// 与 §4.4 完全一致：≥1000 用公里，否则按 50/10 米取整
    static func distanceText(_ d: Double) -> String {
        guard d.isFinite, d >= 0 else { return "" }
        if d >= 1000 { return String(format: "%.1f 公里", (d / 100.0).rounded() / 10.0) }
        if d >= 500  { return "\(Int((d / 50.0).rounded()) * 50) 米" }
        if d >= 100  { return "\(Int((d / 10.0).rounded()) * 10) 米" }
        return "\(max(10, Int((d / 10.0).rounded()) * 10)) 米"
    }

    // MARK: - 事件文案工厂（中文只出现在这里，便于单测）

    public static func planningSucceeded(destination: String, totalMeters: Double) -> VoiceAnnouncement {
        VoiceAnnouncement(text: "已为您规划到\(destination)的路线，全程\(distanceText(totalMeters))", tier: .oneKm, priority: .high)
    }
    public static func planningFailed() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "路线规划失败，请检查网络后重试", tier: .now, priority: .high)
    }
    public static func rerouting() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "已偏航，正在重新规划路线", tier: .now, priority: .high)
    }
    public static func rerouteSucceeded(destination: String) -> VoiceAnnouncement {
        VoiceAnnouncement(text: "已重新规划路线，继续前往\(destination)", tier: .oneKm, priority: .high)
    }
    public static func arrived() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "已到达目的地，导航结束", tier: .now, priority: .high)
    }
    public static func sample() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "前方 200 米左转，进入望京街", tier: .twoHundred, priority: .high)
    }
}
```

> 上述 struct 是**精简参考实现**：档位/去重/文案三部分逻辑都在其中，可直接采用。唯一未包含的是“降级启发式”（见本节末尾），因为 T1 完成后它不应存在。

**关于 `stepIndex` 缺失的降级路径（仅当 T1 被否决时）**：把 `step = hud.stepIndex` 换成距离回升启发式——新增私有字段 `private var lastDistance: Double = .infinity`，在距离计算后插入 `if distance > lastDistance + 100 { step &+= 1 }` 与 `lastDistance = distance`，并在 §8 风险表登记"同路段连续两次相同转向可能漏播一次"的已知限制。**T1 已实施时不要加这段代码。**

### 4.7 事件类播报（不经 planner 去重，由 manager 按 epoch 去重）

| 事件 | 触发位置 | 文案 | 优先级 | 是否推进 epoch |
| :--- | :--- | :--- | :--- | :--- |
| 规划成功 | `DashboardController.swift:3793-3797` 之后 | 厂方法 `planningSucceeded` | high | **是** |
| 规划失败 | `3816` 同处 | `planningFailed()` | high | 否（并 `endRoute()`） |
| 已偏航 | `onRequestReroute` → `triggerAutomaticReroute` 入口 | `rerouting()` | high | 否 |
| 重算成功 | `3894` 之后（**新增调用**） | `rerouteSucceeded(destination:)` | high | **是** |
| 到达 | `3838` 函数**最开头**（早于 `3842` 的 guard） | `arrived()` | high | 是（`endRoute()`） |
| 试听 | 设置页按钮 | `sample()` | high | 否 |

**到达去重**：`onNavigationArrived` 会被实时管线与按需渲染两条路径同时触发（`568` 与 `881`），manager 必须用 `(epoch, destination)` 记录"本 epoch 已播到达"，避免播两遍。

### 4.8 播放队列与 delegate 归属

```swift
private struct PendingSpeech {
    let utterance: AVSpeechUtterance     // 用对象身份判定归属
    let priority: VoiceAnnouncePriority
}
private var current: PendingSpeech?
private var queue: [PendingSpeech] = []
```

- `speak`：优先级更高则 `stopSpeaking(at: .immediate)` 后再 `speak`，并丢弃队列中优先级更低者；
- `synthesizer(_:didFinish:)` 与 `synthesizer(_:didCancel:)` **都**跳 `Task { @MainActor in advance(from: utterance) }`；
- `advance` 用 `ObjectIdentifier(u) == ObjectIdentifier(current.utterance)` 判定；不匹配即忽略（这是被抢占旧句的迟到回调）；
- 绝不使用裸 `isSpeaking` 布尔量。

---

## 5. 音频会话与后台规范

### 5.1 AudioSessionCoordinator（唯一入口，INV-7）

```swift
@MainActor
final class AudioSessionCoordinator {
    static let shared = AudioSessionCoordinator()
    private var keepAliveWanted = false
    private var speechWanted = false
    private var restoreTask: Task<Void, Never>?

    func setKeepAliveActive(_ active: Bool)   // BackgroundKeepAlive 启停时调用
    func setSpeechActive(_ active: Bool)      // 语音开始/结束时调用

    private func apply() {
        // speechWanted  → [.duckOthers]
        // 否则           → [.mixWithOthers]
        // keepAliveWanted || speechWanted → setActive(true)
    }
}
```

规则：

1. `setSpeechActive(true)` 立即生效；`setSpeechActive(false)` **延迟 300 ms** 再恢复 `[.mixWithOthers]`，避免连续播报时反复切 category；
2. `BackgroundKeepAlive.configureAndActivateAudioSession()`（`:65-69`）改为调 `AudioSessionCoordinator.shared.setKeepAliveActive(true)`，`stop()`/`handlePlaybackFailure` 调 `setKeepAliveActive(false)`；
3. `setActive(false)` 只在 `keepAliveWanted == false && speechWanted == false` 时执行；
4. 语音结束但 KeepAlive 仍在运行时，**不得** `setActive(false)`。

### 5.2 已知交互点（必须真机验证）

切换 category 会触发 `routeChangeNotification`（reason `.categoryChange`），进入 `BackgroundKeepAlive.handleRouteChange` → `resumePlaybackIfNeeded`。由于此时 `player.isPlaying == true`，该方法应**不做任何事**。验证点见 §7.2 V6。

### 5.3 后台可用性

| 场景 | 语音能否工作 | 依据 |
| :--- | :--- | :--- |
| 投屏中 + 导航 + 锁屏 | 能 | KeepAlive 持有 session，后台定位已开 |
| 前台导航 | 能 | — |
| 导航中 + 锁屏 + **未投屏** | **取决于 C3** | `allowsBackgroundLocationUpdates` 默认只在投屏时开 |

C3 实施细则（T3）：

- 在 `DashboardController` 新增统一同步函数，条件为 `isStreamingToNinebot || isNavigationActive`；
- 调用点：投屏启动（`1786` 附近）、投屏停止（`1827` 附近）、`startNavigation`、`stopNavigation`、`handleNavigationArrived`、`isDemoMode.didSet`；
- **风险**：该函数在授权为 `authorizedWhenInUse` 时会请求 Always 授权并弹窗。必须保证弹窗被拒绝时**不影响前台导航与投屏既有行为**；
- **耗电提示**：导航期间后台持续定位会显著耗电，需在设置页文案中说明（T9）。

---

## 6. 反模式清单（评审中确认会造成实际故障的写法）

| 编号 | 反模式 | 后果 | 正确做法 |
| :--- | :--- | :--- | :--- |
| **A1** | 用 `instructionText` / 含距离的字符串做步骤身份 | 每帧都变 → 每 0.6 s 念一次 | 用 `(epoch, stepIndex, tier)` |
| **A2** | "从大到小遍历，取第一个未播档位" | 只剩 200 米时播"前方 1 公里" | 互斥区间 + 消费更远档位 |
| **A3** | 重算后只 `spokenKeys.removeAll()` | 步骤索引归零后重播全部档位 | 推进 epoch |
| **A4** | 用 `isSpeaking` 布尔量管队列 | `didCancel` 迟到 → 两句叠加 | 按 `AVSpeechUtterance` 对象身份判定 |
| **A5** | 自建队列但 `speak` 前不 `stopSpeaking` | 与 synthesizer 内部队列叠加，迟到句子自己冒出来 | 二选一：全托管或抢占式 |
| **A6** | 语音不碰 session、依赖 KeepAlive 已激活（v1.0 方案 B） | 未投屏时无声；投屏时被音乐盖住 | `AudioSessionCoordinator` + `.duckOthers` |
| **A7** | 到达播报放在 `handleNavigationArrived` 的 guard 之后 | 到达瞬间已重规划时到达语永不播 | 放在函数最开头 |
| **A8** | 按字数截断中文文案 | 切出病句（"…进入望京"） | 约束模板长度；路名 >12 字直接省略 |
| **A9** | 语音调用写进 `CyclingNavigationEngine` / `markPlanningFailed()` | 核心层被 AVFoundation 污染，Kotlin 孪生失配 | 全部留在 iOSApp 层 |
| **A10** | 新增 `iOSApp/*.swift` 后不重跑 `generate_xcodeproj.py` | CI 编译不到新文件 | T12 强制项 |

---

## 7. 验收标准

### 7.1 单元测试（`swift test`，无音频依赖）

新建 `Tests/NinebotDashCoreTests/VoiceAnnouncementPlannerTests.swift`，必须覆盖：

| 用例 | 输入 | 断言 |
| :--- | :--- | :--- |
| U1 档位序列 | 同一 step 距离 `[1200, 900, 600, 450, 180, 140, 40, 10]` | 输出恰为 `oneKm, fiveHundred, twoHundred, fifty, now` 各 1 次 |
| U2 同档去重 | 同 step 距离连续 `200, 199, 198` | 只输出 1 次 |
| U3 跳档不补播 | `beginRoute()` 后首帧距离 200 | 只输出 `twoHundred`，文案含"200 米"，且**不含**"1 公里" |
| U4 步骤切换 | stepIndex 0→1，距离从 10 回到 300 | 新 step 重新播报，不与旧 step 冲突 |
| U5 重算后不重播 | epoch 推进后距离 200 | 播一次；再给 190 不重复 |
| U6 到达口径 | `maneuver == .arrive` | 输出"即将到达目的地"，且再调用返回 nil |
| U7 Demo 互斥 | `isDemoRoute = true` | 返回 nil |
| U8 非导航状态 | `status = .planning/.idle/.arrived/.error` | 返回 nil |
| U9 文案格式化 | 距离 1000 / 950 / 480 / 45 / 16 | "1.0 公里" / "950 米" / "480 米" / "50 米" / "20 米" |
| U10 长路名 | 路名 15 字 | 文案不含"进入" |
| U11 非有限距离 | `.nan / .infinity / -5` | **返回 nil**（非法距离不产生播报，也不改变 planner 状态） |
| U12 档位边界（锁死逆序查找） | `15, 16, 50, 51, 200, 201, 500, 501, 1000, 1001` | `now, fifty, fifty, twoHundred, twoHundred, fiveHundred, fiveHundred, oneKm, oneKm, nil` |

### 7.2 真机验证矩阵（iOS 16+）

| 编号 | 场景 | 期望 | 关联 |
| :--- | :--- | :--- | :--- |
| V1 | 投屏 + 导航 + 锁屏 3 分钟 | 档位齐全；每步每档 ≤1 次；音乐 duck 后恢复 | INV-3/5,C2 |
| V2 | 导航中停止投屏（进后台） | 若 C3 已实施：继续播报；否则记录"HUD 停更 → 语音自然停止"为已知边界 | C3 |
| V3 | 人为偏航触发重算 | 播一次"已偏航"；成功后播"路线已更新"；之后不重播 1 公里档 | INV-5 |
| V4 | 15 s 内再次偏航 | 不重复播报 | — |
| V5 | 到达瞬间选新目的地 | 到达语仍播出，新会话起始语不被打断 | A7 |
| V6 | 播报中来电 / 挂断 | 语音暂停并恢复；保活静音 loop 不中断 | §5.2 |
| V7 | 关闭语音开关 | 立即停止 + 清队列，10 s 内零播报 | INV-8 |
| V8 | Demo 模式 + 导航演示 | 零播报 | INV-8 |
| V9 | 蓝牙耳机断开 | 从扬声器继续播（不做静默） | 待产品确认 |
| V10 | 省电模式（低帧率）下导航 | 档位不丢、不重复 | INV-3 |

### 7.3 回归

- `swift run NinebotDashPreview --self-test` 通过；
- `python3 Tools/sync_themes.py --check` 通过（HUD 增字段不应影响主题转译）；
- `python3 Tools/sync_whats_new.py --check` 通过；
- 投屏帧率、HUD 画面、KeepAlive 日志无变化。

---

## 8. 风险与开放问题

| 风险 | 等级 | 缓解 |
| :--- | :--- | :--- |
| 音频会话竞争（KeepAlive vs 语音） | **高** | INV-7 单一入口 + T2 先落地 + V6 真机验证 |
| 后台定位扩展带来耗电与授权弹窗 | **高** | C3 独立任务卡；被拒授权时降级不影响前台；设置页文案说明 |
| 锁屏长时后 TTS 被系统回收 | 中 | 真机 V1 长测；必要时在 KeepAlive 恢复时重建语音会话 |
| 中文高质量音色设备缺失 | 低 | 降级 default + 设置页轻提示 |
| 步骤身份依赖核心改动 | 中 | T1 独立可回退；有 4.6 的降级启发式兜底 |

### 待产品确认（不阻塞 T1–T8）

1. 是否播报"正在规划中"（建议不播，避免噪音）；
2. 蓝牙耳机断开时是否静默（**建议继续从扬声器播**，骑行更需要听到）；
3. 默认开关状态（**建议 false**）；
4. 是否播报高德 `assistant_action`（红绿灯/测速，当前未进 HUD）；
5. 语音开关是否随导航类主题（`NavHudTheme` 等）自动开启。

---

## 9. 变更影响与回滚

- **可回滚单元**：语音功能完全由 `voiceNavEnabled` 开关与三处回调调用控制；删除 `VoiceNavigationManager.swift` 与三处调用即回到原行为。
- **不可单独回滚项**：T1（HUD 增字段）与 T2（KeepAlive 改走 Coordinator）。二者各自独立、行为等价，即使语音功能整体下架也应保留。
- **Kotlin 孪生**：只加默认参数，不改变任何计算，Android 端行为零变化。
