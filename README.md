# HE Manager App

## iOS

使用 Xcode 打开 [ios/HEManager.xcodeproj](ios/HEManager.xcodeproj)，选择 **HEManager** 和目标 iPhone 或 iPad 后运行。最低系统版本为 iOS 17，真机安装时在 Signing & Capabilities 中选择自己的开发团队。项目已包含运行所需的资源。

首次打开时填写服务器地址（当前局域网默认 `http://192.168.0.101:8010`），点「连接服务器」并使用现有 HE Manager 账号登录。空服务器会显示创建首个管理员的表单。登录会话保存在设备钥匙串。

客户端支持媒体库分页、关键词搜索、类型与进度筛选、收藏、评分、创作者作品、图片缩放、漫画翻页以及系统支持格式的视频和多音轨作品播放。阅读页码和播放秒数同步回服务器。扫描、去重和媒体库管家可从「设置 → 打开网页版管理工具」进入。

**模拟器集成测试**使用独立的临时媒体库。在已安装服务端 `backend/requirements.txt` 的 Python 3.12 环境中，从本仓库运行以下命令，并在 Xcode 中选择测试模拟器按 ⌘U。测试使用本机回环地址和合成账号，关闭脚本后临时库会被清理。

```sh
python ios/Tests/serve_fixture.py /path/to/HE_manager
```

## Android

This is a small native Android client for the HE Manager backend.

## What it does

- Connects to `http://YOUR_PC_LAN_IP:8010`
- Creates the first admin account or logs in
- Lists media from the local library
- Plays videos with Android `VideoView`
- Reads manga folders page by page
- Opens single images

## Build

Open this `android-app` folder in Android Studio, let it sync Gradle, then run the `app` configuration on a phone or emulator.

The current Codex environment does not have Java, Gradle, or Android SDK installed, so the project was scaffolded but not compiled here.

## Server

Start the backend service on the PC (backend only, no frontend):

```powershell
.\he-server.ps1
```

Find the PC LAN IP, then enter it in the app as:

```text
http://192.168.x.x:8010
```
