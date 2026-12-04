# iOS 原生 Live2D

从 [Live2D 官网](https://www.live2d.com/en/sdk/download/native/) 下载 Cubism SDK for Native 5-r.5。安装 Xcode 的 Metal Toolchain 和 CMake 后，在仓库根目录执行：

```sh
ios/CubismBuild/prepare.sh "$HOME/Downloads/CubismSdkForNative-5-r.5.zip"
xcodebuild -project ios/HEManager.xcodeproj -scheme HEManager -destination 'generic/platform=iOS Simulator' build
```

碧蓝航线图鉴默认打开 Metal 播放器。模型文件通过当前账号和现有 API 下载，点击、拖拽、双指缩放和平移由 iOS 接收。互动规则在本地用 JavaScriptCore 执行。播放器菜单可以显示帧耗时或打开网页对照版。

SDK、编译产物和测试模型存放在 Git 忽略的 `ios/.cubism/`。Cubism 5-r.5 Core 的构建目标为 iOS 26.2，原生入口在 iOS 26.2 或更新版本可用。未配置 SDK 的构建，以及较早的 iOS 版本，使用网页版。

渲染接入参考 [Cubism Native Samples 的 Metal 示例](https://github.com/Live2D/CubismNativeSamples/tree/5-r.5/Samples/Metal) 和 [Cubism Native Framework](https://github.com/Live2D/CubismNativeFramework/tree/5-r.5)。点击分区、动作门控和拖拽参数机沿用 HE Manager 的 [SIREN](https://github.com/Takamiya-reborn/SIREN) 衍生实现，MIT 许可保留在互动规则源文件中。

## Release 模拟器验收

启动 `ios/Tests/serve_fixture.py` 时，把 `HE_FIXTURE_LIVE2D_MODELS` 指向含 `tiancheng/tiancheng_3` 和 `lafeiii/lafeiii_3` 的模型目录。设置 `TEST_RUNNER_HE_TEST_LIVE2D_NATIVE=1`，然后运行 `HEManagerUITests/LibraryJourneyTests/testLive2DNativeModels`。配置 `HE_FIXTURE_LIVE2D_WEB` 为已构建的网页目录，并设置 `TEST_RUNNER_HE_TEST_LIVE2D_WEB=1`，即可在同一次测试中记录网页版数据。

模拟器中的 Metal 样本按 GPU 命令完成时间统计，真机按屏幕呈现时间统计，网页版按 Pixi 绘制回调统计。两种渲染器的触控延迟使用各自的采样终点。
