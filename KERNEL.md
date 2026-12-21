# Muse One 播放内核说明与第三核评估

> 现行：双核（系统核 AVPlayer + VLC 核 VLCKit），智能选核、失败自动换核、
> 断线重连、卡顿分级自救、下一集预加载、双核字幕/音轨。
> 第三核（强核）：接口已预留，评估后**暂不接入**，理由与接入条件见下。
> 本文不构成法律意见；正式分发前许可证结论需再核。

## 双核分工与格式覆盖

| 格式 | 系统核 | VLC 核 | 说明 |
|---|---|---|---|
| HLS (.m3u8) | ✅ | ✅ | 直播/点播首选系统核，延迟低、画中画 |
| MP4 / MOV / M4V | ✅ | ✅ | 系统核主场，AirPlay、自适应清晰度 |
| MKV | ❌ | ✅ | 自动走 VLC，内嵌字幕/音轨可手动切 |
| AVI / FLV / WMV / RMVB / WebM / ISO 等 | ❌ | ✅ | 老格式/怪格式自动走 VLC |
| 裸 TS / M2TS 流 | ❌ | ✅ | 系统核播不了，走 VLC |
| RTSP / RTMP / UDP | ❌ | ✅ | 直播协议走 VLC |
| 无扩展名直链 | 先试 | 兜底 | 系统核失败自动换 VLC 接着播 |

选核逻辑在 `App/MuseTwo.swift` 的 `SmartKernel`（格式/协议/直播/手动偏好，
含签名直链查询串里的格式识别）；失败处理在 `App/PlaybackEngine.swift`
（`KernelFallbackPlanner` / `ReconnectPolicy` / `StallEscalation`）。

## 失败与卡顿自救（已实现）

- **自动换核**：格式不支持立刻换另一核；网络失败先同核退避重连
  （1→2→4→8→15 秒，点播 3 次、直播 5 次），用尽后自动换核。
  手动指定内核时不擅自换，只提示。换核/重连从原进度接着播。
- **卡顿分级**：60 秒内卡 2 次自动降码率一档，4 次再降一档，
  6 次提示并给一键换核按钮；90 秒没再卡自动恢复清晰度。
  卡顿后预缓冲加大（点播 30→45 秒，VLC 缓存 3→6 秒）。
- **下一集预加载**：剩 2 分钟或进度过 85% 预热下一集直链资产，
  下一集播放页直接复用预热资产，不从零加载。
- **字幕/音轨**：系统核内置字幕轨（legible）与音轨可切；
  VLC 核内嵌音轨/字幕轨可手动切（此前只能按首选语言自动选）；
  外挂 SRT/VTT 双核叠加显示，带 ±0.5 秒偏移调节并记住。

## 第三核（mpv / KSPlayer 类）评估

### KSPlayer（FFmpeg + AVPlayer 混合）

- 功能强：HDR10+/杜比视界、ASS 特效字幕、多音轨，支持 iOS/tvOS/macOS。
- **许可证是硬伤**：默认 GPL-3.0（要求整个项目开源）；LGPL 版是付费授权。
  且 GPL 版核心模块是二进制分发、仅覆盖 macOS/模拟器/tvOS，
  **iOS 真机不在免费版覆盖内**——主力设备 iPhone 直接用不了。
- 结论：除非购买 LGPL 授权，不接。

### MPVKit（libmpv 打包）

- LGPL-3.0 打包版存在，iOS/tvOS/macOS 都有 xcframework。
- 但官方自述「仅适合学习 libmpv、不会频繁维护」，Metal 渲染靠未合并补丁；
  与已接入的 VLC（同为 FFmpeg 系解码）功能大面积重叠，
  再塞一份 FFmpeg 级二进制，包体积预计再涨数十 MB，收益主要是
  ASS 特效字幕与 mpv 的色调映射，性价比低。
- CI/签名风险：第三方二进制 xcframework 需逐平台嵌入签名、
  补隐私清单，TestFlight 阶段任何一环出错都卡真机验证；
  当前无真机可验，盲接风险大于收益。
- 结论：暂不接；等 TestFlight 跑通、双核真机数据齐了再评估。

### 现有 VLC 核的许可证提醒

VLCKit 为 LGPL-2.1-or-later：可用于闭源 App，但分发时需履行
LGPL 义务（标注、提供对应源码获取方式等）。当前仓库为 Public，
个人/TestFlight 内部测试风险低；公开分发前在「关于」页补
开源许可证标注与源码链接（待办）。

## 接口预留（强核接入时不用改界面）

- `PlaybackKernelRegistry`（`App/PlaybackEngine.swift`）：内核注册表，
  强核条目 `isAvailable=false`，设置页已显示「强核（规划中）」。
- 设置值 `playbackKernel = "strong"` 已通：`SmartKernel.decide`
  识别后如实说明并回退自动双核；接入后把该分支换成真选核即可。
- 失败/卡顿/轨道/进度回调已抽象为统一模型
  （`PlaybackTrackInfo`、`KernelFallbackPlanner` 等），
  强核只需实现同样的回调面，PlayerView 不用大改。

## 强核接入条件（满足再动手）

1. TestFlight 真机跑通双核，确认包体积与签名流程稳定；
2. 选定方案许可证合规（LGPL 授权或自维护 LGPL 构建）；
3. 在独立分支接入，CI 三端编译 + 包体积增量可接受（建议 < +40MB）；
4. 真机验证：MKV/ASS 字幕/杜比视界/直播四类样本不劣于 VLC 核；
5. 选核策略更新：强核只接它明显更强的场景，其余仍走双核省电。
