# Muse One 播放内核说明与第三核评估

> 现行：三核（系统核 AVPlayer + VLC 核 VLCKit + 强核 mpv/MPVKit LGPL 版），
> 智能选核、三级失败自动换核、断线重连、卡顿分级自救、下一集预加载、
> 三核字幕/音轨。强核选型复核与证据见下（2026-12-22 接入）。
> 本文不构成法律意见；正式分发前许可证结论需再核。

## 双核分工与格式覆盖

| 格式 | 系统核 | VLC 核 | 强核 mpv | 说明 |
|---|---|---|---|---|
| HLS (.m3u8) | ✅ | ✅ | ✅ | 直播/点播首选系统核，延迟低、画中画 |
| MP4 / MOV / M4V | ✅ | ✅ | ✅ | 系统核主场，AirPlay、自适应清晰度 |
| MKV | ❌ | ✅ | ✅ | 自动走 VLC，内嵌字幕/音轨可手动切 |
| AVI / FLV / WMV / RMVB / WebM / ISO 等 | ❌ | ✅ | ✅ | 老格式/怪格式自动走 VLC |
| 裸 TS / M2TS 流 | ❌ | ✅ | ✅ | 系统核播不了，走 VLC |
| RTSP / RTMP / UDP | ❌ | ✅ | ✅ | 直播协议走 VLC |
| 无扩展名直链 | 先试 | 兜底 | ✅ | 系统核失败自动换 VLC 接着播 |

选核逻辑在 `App/MuseTwo.swift` 的 `SmartKernel`（格式/协议/直播/手动偏好，
含签名直链查询串里的格式识别）；失败处理在 `App/PlaybackEngine.swift`
（`KernelFallbackPlanner` / `ReconnectPolicy` / `StallEscalation`）。
自动路由：ASS 特效字幕、杜比视界片源走强核（libass 原生特效、
libplacebo 色调映射）；其余保持系统/VLC 双核省电；设置里可手动选强核。
失败换核链：系统核 → VLC 核 → 强核，试过的核不回头，防循环。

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

## 第三核（强核）选型复核与接入（2026-12-22）

用户要求「强核想办法装上」，复核此前结论后接入 **mpv（MPVKit LGPL 版）**。

### KSPlayer：此前评估属实，不用

- 官方 README 明示：默认 GPL-3.0（要求整个项目开源），LGPL 为付费授权；
  免费版核心模块 `KSPlayer` 是动态二进制、**仅 macOS / iOS 模拟器 / tvOS，
  iOS 真机不在覆盖内**——主力 iPhone 用不了。绕法只有买 LGPL 授权，
  或只在 tvOS 用（GPL 仍要求整仓开源）。本仓虽 Public，但品牌/分发
  未定，不为它把整个项目绑 GPL。结论：不用。

### MPVKit：此前风险已变化，可装

- 仓库 github.com/mpvkit/MPVKit 现提供双产品：`MPVKit`（**LGPL-3.0**）
  与 `MPVKit-GPL`（GPL，多 Samba 协议）。我们只链接 LGPL 产品，
  不含 GPL 组件（无 libsmbclient）；FFmpeg/mpv 均为 LGPL 构建。
- 平台 iOS 15+ / tvOS 15+ / macOS 12+ / visionOS，SPM 二进制
  xcframework（38 个 binaryTarget，带 checksum），锁定 exactVersion
  1.1.1（mpv 0.42 / FFmpeg n9.1 系），不跟浮动分支。
- 维护自述仍是「适合学习 libmpv、不会频繁维护」，Metal 靠未合并
  补丁（gpu-next + MoltenVK）——这是真实风险，故强核只接它明显
  更强的场景（ASS/杜比视界/终极兜底），不取代双核；已有生产
  App 以 LGPL 版上架/分发（如 AerioTV、Tivis 的公开许可证页），
  签名走 SPM 二进制正常嵌入流程，无需特殊处理。
- 代价：再塞一份 FFmpeg 级二进制，包体积预计增加数十 MB；
  TestFlight 阶段以 CI 编译 + 真机包体积实测为准。

### 接入面（App/MPVPlayer.swift）

- libmpv C API 直连：gpu-next + Vulkan/MoltenVK 出 CAMetalLayer，
  VideoToolbox 硬解，HDR target-colorspace-hint。
- 与 VLC 核同一回调面：进度（time-pos）、卡顿（paused-for-cache）、
  结束/错误（END_FILE reason）、音轨/字幕轨（track-list JSON，
  aid/sid 切换含关闭）、倍速（speed）、暂停/快进/回到开头、
  换核续播（file-loaded 后 seek）、请求头（user-agent/referrer/
  http-header-fields）、音频首选语言（alang/slang）、前后台黑屏修复。
- 链接范围 iOS + tvOS（与 VLC 核一致）；Mac 版未链接，手动选强核
  时如实回退自动选核。画中画/AirPlay 仍是系统核主场，强核不提供。

### 许可证义务（分发时）

- VLCKit LGPL-2.1-or-later、MPVKit/mpv/FFmpeg LGPL-3.0：
  设置「关于」已标注开源内核；公开分发前补完整许可证文本与
  对应源码获取方式（上游仓库链接），个人/TestFlight 内部测试
  风险低。本文不构成法律意见。

### 待真机验证（TestFlight 后）

1. MKV + ASS 特效字幕、杜比视界、多音轨三类样本强核实播；
2. 包体积增量与签名/隐私清单（SPM 二进制自带清单以 CI 为准）；
3. 长时间播放发热/耗电与 VLC 核对比，再决定是否扩大自动路由。
