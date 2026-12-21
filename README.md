# 一对一视频通话

同一个房间号、同一串私钥，最多两个人。网页、安卓和 Windows 可以互通。私钥只留在通话两端，服务器看不到，也不会写进邀请链接。

## 四部分

| 部分 | 目录 | 作用 |
| --- | --- | --- |
| 服务器 | `server/` | 托管网页，转发加密信令，必要时转发音视频 |
| H5 网页 | `h5/` | 浏览器打开就能通话 |
| 安卓 | `android/`，共用 `lib/` | 安卓客户端 |
| Windows | `windows/`，共用 `lib/` | Windows 客户端 |

安卓和 Windows 是同一个 Flutter 工程，界面、信令和加密都在 `lib/`。`android/` 和 `windows/` 只放各自的工程壳。

## 文档

- [服务器](docs/server.md)
- [H5 网页](docs/h5.md)
- [安卓](docs/android.md)
- [Windows](docs/windows.md)
- [互通和加密](docs/protocol.md)

## 先跑起来

1. 启动服务器。Windows 运行根目录的 `start.bat`，Linux 运行 `start.sh`。
2. 浏览器打开 `https://127.0.0.1:7879`。证书提示不安全时，选继续访问。
3. 两个人输入同一个房间号和同一串私钥。

客户端要先填服务器地址，例如 `https://地址:7879`。没写端口时按 7879，没写协议时按 https。

## 仓库结构

```text
1v1_video/
  server/          服务器代码和启动脚本
  h5/              网页
  lib/             安卓和 Windows 共用的客户端代码
  android/         安卓工程
  windows/         Windows 工程
  test/            客户端测试
  docs/            说明文档
  start.bat        转到 server/start.bat
  start.sh         转到 server/start.sh
```

服务器安装目录可以继续用扁平结构：把 `server/` 里的文件放到安装目录，再把 `h5/` 里的文件放到安装目录的 `static/`。