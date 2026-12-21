# Windows

Windows 客户端和安卓共用 `lib/`。`windows/` 只放 Windows 工程壳，生成的程序名是 `onev1desk.exe`，窗口标题是「视频通话」。

## 环境

- Flutter
- Visual Studio 2022，安装「使用 C++ 的桌面开发」
- Windows 开发人员模式

国内网络可先设置：

```bat
set FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
set PUB_HOSTED_URL=https://pub.flutter-io.cn
```

## 运行和打包

在仓库根目录：

```bat
flutter pub get
flutter run -d windows
flutter build windows --debug
flutter build windows --release
```

调试程序：

```text
build\windows\x64\runner\Debug\onev1desk.exe
```

正式程序：

```text
build\windows\x64\runner\Release\onev1desk.exe
```

发布时要带上同目录的 dll 和 `data` 文件夹，不能只拷贝 exe。

## 使用

1. 打开程序。
2. 填写服务器、房间号和私钥。
3. 允许摄像头和麦克风。
4. 和网页或安卓使用同一个房间号、同一串私钥即可互通。

服务器地址规则和安卓相同。只写主机名时，按 `https://主机:7879` 连接。本机 HTTP 测试必须写上端口。

自签证书如果导致客户端连不上，先用浏览器打开同一地址并继续访问，或改用已经信任的证书。

## 代码位置

| 路径 | 作用 |
| --- | --- |
| `lib/` | 和安卓相同的界面与通话逻辑 |
| `windows/runner/` | 窗口、图标和程序入口 |
| `windows/CMakeLists.txt` | Windows 构建 |

Windows 上如果接听后提示信令状态不对，或收不到对方画面，先确认运行的是包含接听路径修复的新构建，再重新打开程序。
