# BiliMac 阶段 2 · iPad mini 8.3" 原生重构设计规范与工程蓝图

> **状态**：设计稿 v2 已完成，等待验收确认后开始 SwiftUI 编码落地（当前零代码改动）。
> **配合查看**：打开交互式全画板 [bilimac-figma-board.html](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/docs/design/bilimac-figma-board.html)（支持缩放、红线标注、深浅切换、画板打点批注及导出）。

---

## 一、六大 iPad mini 8.3" 原生重构工程铁律

1. **铁律 1 · 横竖屏物理封面一致 (`344 pt` ↔ `350 pt`)**：
   - 取消桌面端 `8 pt` 黑色外框与固定左栏占位，采用 Edge-to-edge 无边界画布。
   - 竖屏 (`744 pt`) 锁定 **2 列大封面**（单卡宽 ≈ `344 pt`，面积较旧版 4 列放大 `4.4×`）；横屏 (`1133 pt`) 锁定 **3 列大封面**（单卡宽 ≈ `350 pt`），横竖屏旋转时卡片物理大小几乎一致。
2. **铁律 2 · 全站卡片「单一点击意图」防误触（彻底解决推荐栏/卡片点歪）**：
   - **现状问题**：[DetailView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/DetailView.swift#L467-L492) 的 `RelatedRow` 与 [Components.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Components.swift#L314) 的视频卡片内嵌了仅 ~`14 pt` 高的 `OwnerLink`，iPad 手指点击时极易误触跳转到 UP 主主页。
   - **重构规范（`iOS` 专属）**：全站所有视频封面卡与右侧推荐行 **100% 整卡单一意图 = 播放视频**；`OwnerLink` 在列表卡片中降级为纯文本展示。进入 UP 主主页仅通过两条无歧义路径：
     1. 卡片 / 推荐行独立 `44×44 pt` **`···` 菜单按钮** 及长按 `contextMenu`（提供「查看 UP 主主页 / 稍后再看 / 分享」）；
     2. 视频详情页专属 `56 pt` 高 **UP 主名片整行**，以及直播间顶栏与精选信息卡的主播入口。
3. **铁律 3 · 触控最小热区与双端图标语义统一**：
   - 常规按钮/行高/头像入口统一保证 **`≥ 44 × 44 pt`** 触控热区；播放器紧凑底栏内控制图标最低保持 `34 × 40 pt` 且相邻边缘留白 `≥ 8 pt`。
   - 固化 Build 13 已确定的跨端图标语义统一：
     - **历史记录**：`clock` / `clock.fill`（不再使用叠放清单图标）
     - **稍后再看**：`rectangle.stack.badge.play` / `rectangle.stack.badge.play.fill`
4. **铁律 4 · 全断点像素预算与极端超长 0 重叠**：
   - 严格按 `1133 pt`（全屏/横屏整页）、`744 pt`（竖屏吸顶）、`712 pt`（横屏详情 64% 左栏）与 `480 pt`（Split View 窄分屏）四个真实断点分配顶栏与底栏预算：
     - 顶栏 `InfoStrip` 通过 `compact 0...4` 五级逐级缩减并在极窄宽度下安全让位或隐藏；
     - 底栏 `ControlsBar` 通过 `AdaptiveRow` 7 级自适应降级，将非核心控制项收进 `···` 更多面板，并在极限 `2:15:30` 时长 + 长标题场景下保证 0 px 重叠。
5. **铁律 5 · 播放器手势三区互斥**：
   - 顶部 `22%` 区域或中间 `40%`（`30% ~ 70%` 宽度）向下滑动：收到底栏（全屏态下为退出全屏），拦截外层 `ScrollView` 避免联动滚动；
   - 左侧 `30%`（非顶边缘）：调节屏幕亮度；
   - 右侧 `30%`（非顶边缘）：通过 `MPVolumeView` + `AVAudioSession` 调节系统/AirPlay 真实音量；
   - 横向拖动：进度快进/快退；长按：`2.0×` 倍速；「精选」纵滑切条页面保留独立切换手势。
6. **铁律 6 · 零位移原地显隐与低延迟跟手（Zero-Drift Fixed-Anchor Chrome）**：
   - **现状根因**：全屏模式下 `ControlsBar` 使用 `.offset(y: show ? 0 : 10)`，每次呼出/消失上下漂移 `10 pt`；同时 `InfoStrip` 与 `header` 的 `padding` / 可用宽度判断依赖 `show`，导致显隐动画期间触发二次重排、控件横向跳动；SwiftUI `TapGesture` 等待双击超时（~`350 ms`）导致点击呼出迟滞。
   - **重构规范**：
     - 顶栏合并为**单一固定锚点 `HStack`**（`[topLeading] [header] Spacer [InfoStrip] [topTrailing]`），禁用随 `show` 变化而改变的任何 `padding` / `reserve` / `.offset(y:)`；
     - 控件显隐严格只做**纯 `.opacity` 过渡**（呼出 `0.16 s easeOut`，隐藏 `0.24 s easeOut`），动画全程 `Δx = 0, Δy = 0`；
     - 单击/双击采用低延迟 `UITapGestureRecognizer` 仲裁（快速单击呼出），做到手指点击即显、控件稳待原地。

---

## 二、18 张画板索引与 SwiftUI 源码映射表

| 分区 | 画板 ID | 页面与尺寸 | 对应源码文件与核心重构点 |
| :--- | :--- | :--- | :--- |
| **0. 规范与契约** | `DS-01` | Tokens、主题色板、封面密度对比 (`1280×840`) | [Components.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Components.swift), [iPadNavigation.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/iPadNavigation.swift) |
| | `SPEC-01` | 触控单一意图、防误触规范与双端图标统一 (`1280×860`) | [DetailView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/DetailView.swift), [Components.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Components.swift), [SearchResults.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/SearchResults.swift) |
| | `SPEC-02` | 四断点像素预算、极限超长压力测试与零位移原地显隐契约 (`1280×920`) | [PlayerSurface.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/PlayerSurface.swift), [PlayerController.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/PlayerController.swift), [Motion.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Motion.swift) |
| **1. macOS 基准** | `Mac-01` ~ `Mac-04` | 桌面基准对照稿（首页 / 详情 / 精选 / 设置） | 保留桌面端现有体验与快捷键，Phase 2 所有触控排版差异隔离在 iPadOS 分支与 `#if os(iOS)` 内 |
| **2. iPad 竖屏** | `iPad-P01` | 竖屏 · 首页推荐 (`744×1133`) | [RootView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/RootView.swift), [Pages.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Pages.swift), [iPadNavigation.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/iPadNavigation.swift) — 0pt 外框、2 列 344pt 大封面、悬浮玻璃胶囊底栏 + 迷你播控条 |
| | `iPad-P02` | 竖屏 · 视频详情吸顶播放 (`744×1133`) | [DetailView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/DetailView.swift), [Comments.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Comments.swift) — 744×418.5pt 16:9 吸顶播放器 + 分段 Tab（简介与推荐 \| 评论 \| 选集）+ 56pt UP 名片 + 单意图 2 列推荐 |
| | `iPad-P03` | 竖屏 · 精选沉浸刷视频 (`744×1133`, Always Dark) | [FeaturedView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/FeaturedView.swift) — 16:9 居中画面 + 封面光晕 + 右手拇指高频操作柱 + 评论/发评抽屉 |
| | `iPad-P04` | 竖屏 · 动态与直播发现 (`744×1133`) | [LiveNow.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/LiveNow.swift), [LiveHome.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/LiveHome.swift), [Pages.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Pages.swift) — 置顶关注直播头像环 + 2 列 344pt 大封面流 |
| | `iPad-P05` | 竖屏 · 我的空间与触控设置 (`744×1133`) | [iPadNavigation.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/iPadNavigation.swift), [SettingsPage.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/SettingsPage.swift) — 账号 Hero + 2×2 Bento（含 `clock` 历史 & `rectangle.stack.badge.play` 稍后再看）+ Inset Grouped 外接/HomePod/增强设置 |
| | `iPad-P06` | 竖屏 · 搜索与 UP 主主页触控流 (`744×1133`) | [SearchResults.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/SearchResults.swift), [Space.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Space.swift) — 大号搜索胶囊 + 2 列单意图结果 + 56pt UP 主主页投稿/合集布局 |
| **3. iPad 横屏/全屏/影院** | `iPad-L01` | 横屏 · 首页推荐 3 列大封面 (`1133×744`) | [RootView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/RootView.swift), [Pages.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Pages.swift) — 顶部居中悬浮 Pill Tab + 3 列 350pt 大封面 |
| | `iPad-L02` | 横屏 · 视频详情双栏 + 单意图推荐 (`1133×744`) | [DetailView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/DetailView.swift), [Comments.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Comments.swift) — 64% 影院区 + 36% 可切换右侧抽屉（相关推荐 / 评论 / 选集），推荐行整行单意图播放 + 右侧 `44pt ···` |
| | `iPad-L03` | 横屏 · 直播间双栏弹幕 (`1133×744`) | [Live.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Live.swift), [LiveDanmaku.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/LiveDanmaku.swift) — 68% 直播画面 + 32% 实时聊天室/SC/发弹幕 |
| | `iPad-L04` | 横屏 · 外接显示器影院遥控台 (`1133×744`, Always Dark) | [iOSMediaSession.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/iOSMediaSession.swift) — 全区域可点 AirPlay 状态胶囊（HomePod 自动绑定）、热力曲线 + 拖动预览帧、`✨ 增强`、右侧单意图队列 |
| | `iPad-L05` | 横屏 · 应用内全屏播放与零位移手势规范 (`1133×744`, Always Dark) | [RootView.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/RootView.swift), [PlayerSurface.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/PlayerSurface.swift), [Platform.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/Platform.swift) — 单 `HStack` 固定锚点顶栏、Δx=0/Δy=0 纯透明度显隐、三区手势互斥、Level 0 全展开底栏 |

---

## 三、关键交互与底层能力继承契约

- **全部保留 Build 10–16 已落地的核心能力**：
  - 本地代理 `HLSProxy` `/ping` 探活与休眠唤醒自愈（[HLSProxy.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/HLSProxy.swift)）
  - 独立外接显示器视频流 + 合盖/锁屏续播 + `DisplayAudioProfile` HomePod 自动音频切换（[iOSMediaSession.swift](file:///Users/wenbopan/orca/workspaces/BiliMac/接入iPad-Mini/Sources/BiliMac/iOSMediaSession.swift)）
  - MetalFX/ML 超分辨率、防挡人物 `PersonMask`、响度均衡/人声增强 `AudioFollower`、外接大屏弹幕等比放大
  - 真实系统音量滑动调节 (`SystemVolumeController`) + 右侧/顶部无冲突手势

---

## 四、阶段 2 实施里程碑（设计稿确认后按顺序推进）

- **里程碑 2A · 导航外壳 + 首页大封面 + 全站单意图防误触**
  - 无边界 `0pt` 画布、横屏顶部居中悬浮 Pill Tab / 竖屏悬浮玻璃胶囊底栏 + 迷你播放器胶囊；
  - 竖屏 2 列 (`344pt`) / 横屏 3 列 (`350pt`) 大封面网格；
  - iPad 端剥离视频卡与推荐行内嵌 `OwnerLink`，统一改用整卡单意图播放 + 显式 `44pt ···` 菜单与长按 `contextMenu`。
- **里程碑 2B · 视频详情页与全屏零位移重构**
  - 竖屏：`16:9` 播放器吸顶固定 + 原生分段 Tab（简介与推荐 / 评论 / 选集）+ 56pt UP 名片；
  - 横屏：64% 左影院 + 36% 右侧独立可切换抽屉；
  - 播放器顶栏/底栏重做为单层固定锚点 + 纯 `.opacity` 原地显隐（Δx=0, Δy=0）+ 低延迟单双击识别，彻底解决全屏控件漂移与滞后问题。
- **里程碑 2C · 精选竖屏沉浸流 + 搜索/UP 主页 + 我的空间 Bento**
  - 精选竖屏采用单手拇指操作柱与氛围背景；搜索/UP 空间/我的空间与外接遥控台全数与设计稿对齐。
- **里程碑 2D · 多尺寸真机/模拟器验证 & 双端零回归**
  - 在 `iPad mini (A20 Pro)` 竖屏 (`744×1133`)、横屏 (`1133×744`)、窄分屏 (`480pt`)、外接显示器影院模式 (`Studio Display` / 4K) 与 `macOS` (`/Applications/BiliMac.app`) 全量构建验收。
