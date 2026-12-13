# HE Manager App

## iOS

使用 Xcode 打开 [ios/HEManager.xcodeproj](ios/HEManager.xcodeproj)，选择 **HEManager** 和目标 iPhone 或 iPad 后运行。最低系统版本为 iOS 17，真机安装时在 Signing & Capabilities 中选择自己的开发团队。项目已包含运行所需的资源。

首次打开时填写服务器地址（当前局域网默认 `http://192.168.0.101:8011`，即同时提供 Web 与 API 的入口），点「连接服务器」并使用现有 HE Manager 账号登录。空服务器会显示创建首个管理员的表单。登录会话保存在设备钥匙串。

在「媒体库」和「收藏」点按作品即可直接播放、阅读或查看原图，关闭后回到原列表。长按作品卡片，选择「作品详情」即可收藏、评分或编辑标题和标签。也可以从「更多 → 我的媒体库 → 作品详情」按媒体类型筛选、搜索并查看详情。三个列表各自保留筛选条件，支持海报和紧凑列表、随机排序，以及来源、最低评分、包含与排除标签组合。

漫画支持单页和长条阅读，视频与图片可在同类型的已载入作品间切换。音频提供选轨、定位、倍速及服务器已有的字幕。进度和收藏写回 HE Manager。

管理员可在「发现」浏览已同步的漫画与音频收藏，进入 WNACG、X、ASMR 和 Pawchive。创作者、数据看板、外观与管理工具位于「更多」。需要完整服务流程的页面在 App 内使用服务器部署的手机 Web 界面。使用同一 Web/API 地址时，内嵌页面可以沿用当前账号。如果通过独立 API 端口 8010 登录，工具页面连接同主机的 8011，并使用自己的登录表单。

碧蓝航线图鉴使用 Cubism 和 Metal 在设备上播放 Live2D。原生播放需要 iOS 26.2 或更新版本，以及在构建时接入 Cubism SDK。配置方式见 [iOS 原生 Live2D](ios/CubismBuild/README.md)。

**模拟器集成测试**使用独立的临时媒体库。在已安装服务端 `backend/requirements.txt` 的 Python 3.12 环境中，从本仓库运行以下命令，并在 Xcode 中选择测试模拟器按 ⌘U。测试使用本机回环地址和合成账号，关闭脚本后临时库会被清理。

```sh
python ios/Tests/serve_fixture.py /path/to/HE_manager
```

如需验收内嵌页面，可把同一服务端版本的 `frontend/dist` 路径作为脚本第二个参数，并在运行 xcodebuild 的环境中设置 `TEST_RUNNER_HE_WEB_FIXTURE=1`。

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
