# Usque iOS 移植

把 [usque-app](https://github.com/GeorgeXie2333/usque-app)（非官方 Cloudflare WARP MASQUE 客户端）移植到 iOS。
方案文档：https://claude.ai/artifact/JKB7mi61tatDDyyHiKj726

- Rust 网络核心与 Flutter 界面都直接使用上游源码，固定在 `upstream.env` 中的提交，不在本仓库复制。
- 需要的改动以 `patches/*.patch` 形式叠加，iOS 宿主代码放在 `ios/`（构建时覆盖到 Flutter 生成的 `ios/` 目录）。
- `.github/workflows/build-usque-ios.yml` 在 macOS 上交叉编译 Rust（`aarch64-apple-ios`）并构建未签名 IPA。

## 当前阶段

第 1 阶段：验证 Rust 数据面和 Flutter 界面都能为 iOS 编译。此阶段的 IPA 只能打开界面，还不能连接。
