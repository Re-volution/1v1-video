# 安卓

安卓客户端和 Windows 共用 `lib/`。`android/` 只放安卓工程、权限和打包配置。应用名是「视频通话」，包名是 `com.onev1.onev1desk`。

## 环境

- Flutter，当前工程按 stable 3.50 准备
- Android SDK
- JDK 17

国内网络可先设置：

```bat
set FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
set PUB_HOSTED_URL=https://pub.flutter-io.cn
```

`android/settings.gradle.kts` 和 `android/build.gradle.kts` 已经优先使用阿里云 Maven 镜像。`flutter_webrtc` 自己的仓库仍可能访问 Google。如果打包停在依赖下载，先确认网络，或在依赖已经缓存后离线重试：

```bat
cd android
gradlew.bat assembleDebug --offline
```

这时需要 `JAVA_HOME` 指向 JDK 17。

## 运行和打包

在仓库根目录：

```bat
flutter pub get
flutter run -d android
flutter build apk --debug
flutter build apk --release
```

调试包位置：

```text
build\app\outputs\flutter-apk\app-debug.apk
```

正式包位置：

```text
build\app\outputs\flutter-apk\app-release.apk
```

当前 release 仍使用 debug 签名，只适合自己安装测试。

## 权限

应用会申请网络、摄像头和麦克风。第一次进入房间时系统会弹出授权。

明文 HTTP 已打开，方便连本地测试地址。正式使用请填 `https://地址:7879`。

## 使用

1. 安装 APK。
2. 填写服务器、房间号和私钥。
3. 允许摄像头和麦克风。
4. 和网页或 Windows 使用同一个房间号、同一串私钥即可互通。

服务器地址可以省略协议和端口。只写主机名时，按 `https://主机:7879` 连接。

客户端会记住服务器、名字、分辨率和麦克风。房间号和私钥每次重新输入。自己的小窗每次进入都是正方形。

## 代码位置

| 路径 | 作用 |
| --- | --- |
| `lib/main.dart` | 入口 |
| `lib/lobby_page.dart` | 大厅 |
| `lib/call_page.dart` | 通话界面 |
| `lib/session.dart` | 进房、WebRTC、帧加密 |
| `lib/e2ee.dart` | 信令加密 |
| `lib/server_url.dart` | 服务器地址和房间号 |
| `android/app/src/main/AndroidManifest.xml` | 权限和应用名 |

改通话逻辑时改 `lib/`，安卓和 Windows 会一起更新。改完后要重新打 APK，手机上的旧包不会自己更新。
