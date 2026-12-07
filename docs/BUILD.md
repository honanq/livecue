# 构建与安装

## 在 Mac 上构建

需要 Xcode 16+、命令行工具及 XcodeGen。

```sh
brew install xcodegen
swift test
xcodegen generate
open LiveCue.xcodeproj
```

在 Xcode 选择 `LiveCue` scheme，选择自己的开发团队和唯一 Bundle ID，连接 iOS 17+ 设备运行。首次运行需在设备上允许麦克风与语音识别。模拟器不适合作为音频跟读验收设备。

## GitHub 自动打包

打开仓库 **Actions → Build unsigned IPA → Run workflow**，或推送 `main`。流程执行核心单元测试、生成工程、使用真实 iOS SDK 编译归档，然后上传：

- **LiveCue-unsigned-ipa**：IPA 和 SHA256 校验值。
- **LiveCue-Xcode-source**：源码及已经生成的 `.xcodeproj`。
- **LiveCue-build-log**：构建日志。

Actions 产物有保存时限，下载后请自行保管。工作流不包含签名证书，不上传话术或录音，不发布商店版本。

## 安装边界

未签名 IPA 不是点击就能安装的通用安装包。普通 iPhone 需要有效签名与匹配的描述文件；可在 Mac/Xcode 中使用自己的开发者账号构建安装，或使用你已经配置好的合法签名与安装工具。免费开发者签名可能有有效期及设备数量限制。

如果使用特殊安装环境，请自行确认设备、系统和安装工具兼容性。本项目不内置越狱组件，也不要求越狱。不要在公开仓库上传证书、密码、个人话术或业务资料。
