# 开号后清单（刘杰照着做，Muse 陪跑）

1. Apple Developer app 注册付费（$99/年），等审核通过
2. 记下 Team ID（开发者网站 Membership 页）
3. App Store Connect 建应用：名称 Muse One，Bundle ID com.liujie.muse.player（iOS + tvOS）
3.5 开发者网站 → Certificates, Identifiers & Profiles → Identifiers → 选该 App ID → 开启 iCloud 能力（Key-value storage）并保存。工程已带 ubiquity-kvstore entitlement，不开这一步真机 iCloud 同步不会生效、签名也可能失败
4. App Store Connect → 用户和访问 → 集成 → 生成 API 密钥（Admin 权限），下载 .p8，记 Key ID 和 Issuer ID
5. GitHub 仓库 Settings → Secrets → Actions 填 4 个：ASC_KEY_ID / ASC_ISSUER_ID / ASC_PRIVATE_KEY（.p8 内容）/ TEAM_ID
6. GitHub 仓库新建 .github/workflows/release.yml，粘贴 ci/release-workflow.yml 内容
7. Actions 页点 Release to TestFlight → Run workflow
8. 上传成功后 App Store Connect → TestFlight → 内部测试加自己
9. iPhone / Apple TV 装 TestFlight，接受邀请安装 Muse One
