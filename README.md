# Muse 播放器（第二版：插件源支持）

一款为 iPhone、iPad、Mac 和 Apple TV 打造的原生 TVBox 播放器，思路参考
映匣（Yingxia）的 Apple 版：SwiftUI 界面 + AVKit 原生播放、无账号、
内容完全来自用户自己导入的订阅。

> 本项目为原创实现，没有复制映匣的代码、名称或图标。映匣原项目以
> GPL-3.0 发布；如果你更想直接在其源码上改（fork），需要遵守 GPL-3.0。
> Muse 本身不提供、不托管任何影视内容，请只导入你有权访问的来源。

## 已实现

- **导入 TVBox 订阅**：粘贴订阅 JSON 地址，解析其中的来源（sites）与
  直播（lives）；刷新失败时保留上一份可用订阅，不会被清空。
- **来源浏览**：每个来源一个货架，分类筛选 + 分页加载（JSON / MacCMS
  接口源，`type: 1`）。
- **跨源搜索**：一次搜索并发查询所有可搜索来源，结果陆续出现。
- **详情与剧集**：海报、简介、演职员、多线路剧集列表（解析
  `vod_play_from` / `vod_play_url`）。
- **直播**：导入 M3U / TXT 直播列表，按分组浏览、搜索频道；也可一键
  拉取订阅里带的直播列表。
- **原生播放**：AVPlayer 播放 HLS，支持 AirPlay、0.5×–4× 倍速、
  后台音频；画中画由系统播放器控件提供（iPhone / iPad / Mac）。
- **收藏与续播**：收藏影片与频道；观看进度每 5 秒保存，下次从断点
  继续；「现在观看」汇总继续观看、收藏和全部来源。
- **无账号、无追踪**：数据只存在本机（UserDefaults）。
- **JS 插件源（第二版）**：`type: 3` 且 `api` 为 `.js` 的蜘蛛在本机
  JavaScriptCore 里运行，支持 `export default` / `__jsEvalReturn()` /
  全局函数三种导出形态，`init/home/homeVod/category/detail/search/play`
  全链路打通，剧集点击时走蜘蛛的 `play()` 解析并带上它返回的请求头。
  宿主桥与 CatVod 环境对齐：同步 `req`（含 POST/请求头/cookie）、
  `local` 存储、`pdfh/pdfa/pd` HTML 选择器、`md5X`、base64、`aesX`、
  `joinUrl`、定时器、`fetch`、`TextEncoder/Decoder`。
  每个来源一个独立 JSContext（最多缓存 6 个），跨源搜索可并行。
- **drpy 规则源**：`api` 为 drpy 引擎脚本、`ext` 为规则文件时，先尝试
  直接运行引擎（http 导入会递归内联，cheerio/crypto-js 的
  `assets://` 导入映射到内置垫片）；引擎跑不起来时自动降级为内置
  规则解释器，覆盖常见的 host/url/searchUrl 模板、class_name 分类、
  一级/推荐/搜索选择器规格、二级 tabs/lists 与 lazy 播放片段。
- **相对路径**：订阅里的 `./js/rule.js` 等相对 api/ext 会按订阅地址
  解析；来源列表会标注每个来源的类型（JSON / JS 插件 / JAR / Python）。
- **内置示例插件**：设置里可添加「示例 JS 插件」，不访问任何影视站，
  只播 Apple 官方示例流，用来验证插件管线。

## 还没做

- JAR 插件（`csp_`，Android DEX 字节码）：iOS 上需要 DEX/JVM 运行时，
  这是映匣最重的部分，目前这类来源会被列出并标注「暂不支持」。
- Python 插件（`.py` 蜘蛛）：需要内嵌 CPython，暂不支持。
- XML 接口源（`type: 0`）。
- 网页嗅探：插件 `play()` 返回 `parse: 1` 的页面地址时暂不做嗅探。
- 云盘（夸克 / UC / AList / OpenList）浏览与播放。
- 离线下载、跨设备接力播放（Play On）、iCloud 同步订阅与收藏。
- 弹幕、Trakt 同步、多语言界面、应用图标与上架素材。

## 如何运行（需要一台 Mac）

Apple 平台应用只能在 macOS + Xcode 上编译和签名，我的运行环境是
Linux，所以这份代码还没有经过编译验证，第一次打开时可能需要修一两个
小问题——把 Xcode 的报错发给我，我来改。

```bash
brew install xcodegen        # 只需装一次
cd muse-player
xcodegen generate            # 生成 Muse.xcodeproj
open Muse.xcodeproj
```

然后在 Xcode 里：

1. 选择目标：`Muse-iOS` / `Muse-macOS` / `Muse-tvOS`；
2. 在 Signing & Capabilities 里选你的 Apple ID 团队
   （免费账号也能装到自己的 iPhone / Apple TV，签名 7 天有效）；
3. 连接设备或选模拟器，点运行。

系统要求：iOS / tvOS 17+、macOS 14+。

## 使用

1. 打开「设置」，粘贴你的 TVBox 订阅地址，点「导入订阅」；
2. 回到「现在观看」进入某个来源浏览，或到「搜索」跨源找片；
3. 直播：在「设置」导入 M3U / TXT 列表，或点「从订阅拉取直播列表」；
4. 没订阅也可以先在「设置 → 试播」里播放 Apple 官方 HLS 示例，
   验证播放器本身工作正常。

注意：部分订阅源使用 http 明文地址，工程里已开启
`NSAllowsArbitraryLoads`；如果将来上架 App Store，需要为此向审核说明
或改为仅允许 https。

## 目录结构

```
App/
  MuseApp.swift    应用入口与标签页
  Models.swift     订阅 / 来源 / 影片 / 频道等模型与剧集解析
  APIClient.swift  订阅拉取、JSON CMS 接口、M3U / TXT 解析
  Store.swift      本地存储：订阅、收藏、历史与续播进度
  Views.swift      现在观看 / 来源 / 详情 / 搜索 / 直播 / 收藏 / 设置
  PlayerView.swift AVKit 播放器（倍速、续播、AirPlay、插件请求头）
  PluginEngine.swift JS 蜘蛛运行时（JavaScriptCore + CatVod 宿主桥）
  DrpyRule.swift   drpy 规则解释器（引擎不可用时的降级路径）
  HTMLSelector.swift pdfh/pdfa/pd 背后的 HTML 解析与选择器
project.yml        XcodeGen 工程定义（iOS / macOS / tvOS 三个目标）
```
