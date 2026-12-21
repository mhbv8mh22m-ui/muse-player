# Muse One 上 TestFlight 清单（2026-12-22 凌晨更新）

## 已准备好（不用刘杰管）

- 版本 2.0，构建号由发布流程自动递增（100 + 运行次数），不会重复被拒。
- 桌面图标已换 ONE 版（1024 主图 + tvOS 1280×768），CI 自动生成全部尺寸。
- 出口合规已写进应用（只用 HTTPS 标准加密），上传后不用再答加密问卷。
- 隐私清单 PrivacyInfo 已加（主应用 + 小组件）：不追踪；声明了 UserDefaults 与文件时间戳两个必需理由 API。
- 权限文案齐：麦克风、语音识别、本地网络（Emby/Jellyfin/Plex）。
- 发布脚本 ci/release.sh：校验 4 个密钥、注入 Team ID、归档 iOS + tvOS、自动签名、上传 TestFlight；iCloud 与 App Group 权限已写进工程。
- 开场动画、头像情绪视频、Logo 等素材发布时自动还原，不会缺。

## 刘杰过审后要做的（按顺序，一次约 20 分钟）

1. 记下 **Team ID**：developer.apple.com → Account → Membership。
2. 注册 App ID 与能力：developer.apple.com → Certificates, Identifiers & Profiles → Identifiers：
   - 先建 App Group：Identifiers → App Groups → 新建 `group.com.liujie.muse`。
   - 建主应用 ID `com.liujie.muse.player`，勾选 **iCloud（Key-value storage）** 和 **App Groups**（选上一步的组），保存。
   - 建小组件 ID `com.liujie.muse.player.widget`，勾选 **App Groups**（同一个组），保存。
   - 不做这一步：iCloud 同步和小组件续播在真机不生效，签名也可能失败。
3. App Store Connect 建应用：appstoreconnect.apple.com → 我的 App → + → 新建 App：
   平台勾 **iOS 和 tvOS**，名称 **Muse One**（被占用就用 Muse One Player），主要语言简体中文，
   Bundle ID 选 `com.liujie.muse.player`，SKU 随便填如 `museone001`。
4. 生成 API 密钥：App Store Connect → 用户和访问 → 集成 → App Store Connect API → 生成密钥，
   权限选 **App 管理（App Manager）** 或管理员，下载 .p8（只能下一次，存好），记下 **Key ID** 和 **Issuer ID**。
   .p8 内容不要发到聊天里。
5. GitHub 填密钥：仓库 Settings → Secrets and variables → Actions → New repository secret，填 4 个：
   `ASC_KEY_ID` / `ASC_ISSUER_ID` / `ASC_PRIVATE_KEY`（.p8 文件全部内容）/ `TEAM_ID`。
6. GitHub 粘贴发布流程：仓库新建文件 `.github/workflows/release.yml`，
   内容粘贴本地 `ci/release-workflow.yml`（让 Muse 把内容发你复制）。
7. 触发打包：仓库 Actions 页 → Release to TestFlight → Run workflow。
   约 15–30 分钟后 App Store Connect → TestFlight 里出现 iOS 与 tvOS 两个构建（处理中→可用）。
8. 加内部测试：TestFlight → 内部测试 → 新建群组 → 添加自己（邮箱须是 App Store Connect 用户）。
   内部测试不用苹果审核，构建处理完就能装。
9. 安装：iPhone 和 Apple TV 都装 TestFlight（同一 Apple ID），接受邀请安装 Muse One。
   构建 90 天过期，过期前重新 Run workflow 发新构建即可。

## 真机验证清单（装上后按顺序过，问题截图发 Muse）

P0 先验这些，不过关就没法用：
- [ ] 开场动画 10 秒、只有脚步声、自动进主界面；首次引导 4 页可跳过
- [ ] 添加自己的订阅（单仓和多仓各试一个），分类浏览、出海报
- [ ] 点播播放、拖动进度、倍速、下一集、画中画、后台声音
- [ ] 直播列表播放、节目单显示
- [ ] 底栏助手：会动、搜片、继续看上次、按心情推荐
- [ ] 喊「Muse One」唤醒（设置→助手与更新先开唤醒、给麦克风权限）
- [ ] 设置 7 大板块、副页只留主字、字体够大、输入框不出屏幕
- [ ] Apple TV：遥控焦点、播放、开场全屏、图标

P1 再验：
- [ ] 网盘扫码登录（阿里云盘/夸克/115 各试一个，电视上显示二维码手机扫）
- [ ] Emby/Jellyfin/Plex 登录（有服务器才验）、本地文件导入播放
- [ ] iCloud：iPhone 收藏/历史，Apple TV 上能看到同步
- [ ] 主屏幕小组件显示最近观看
- [ ] 字幕在线搜索（需自备 OpenSubtitles Key）、音轨切换、弹幕地址
- [ ] 声音与视频六项（HDR 三档、SDR/HDR 转换、补帧）实际画面
- [ ] 儿童模式 PIN、清除缓存、仅 Wi-Fi 缓存
- [ ] 陪看情绪与退出、助手改名后喊新名字

## 以后上架/外部测试前再做（内部测试不用）

- 隐私政策网址、App 隐私标签（助手聊天会发到用户自填的大模型接口，需如实声明）、年龄分级、分类（娱乐）、截图与介绍。
- 任意 HTTP 加载已开启（部分用户源是 http），外部审核需准备说明或收紧。
- 品牌：外部公开分发前考虑换自有品牌（备选 MioPlay 已设计未采用）。
- VLCKit 目前跟 master 分支，发布可复现性一般；上架前建议锁定版本并回归 MKV 等格式。
