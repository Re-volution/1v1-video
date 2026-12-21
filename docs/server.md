# 服务器

服务器负责三件事：

- 把 `h5/` 网页发给浏览器
- 在同一个房间的两个人之间转发已经加密的信令
- 勾选「强制走中心服」时，转发音视频

服务器不接收私钥，也不解密画面和声音。房间号只用来配对，最多两个人。

## 目录

开发时这些文件在 `server/`：

| 文件 | 作用 |
| --- | --- |
| `app.py` | 信令、网页托管、HTTPS、手机说明页 |
| `requirements.txt` | Python 依赖 |
| `start.py` | 安装、启动、停止、开机自启 |
| `start.bat` | Windows 一键启动 |
| `start.sh` | Linux 一键启动 |

运行后还会生成这些本地文件，不要提交到 git：

- `server/.venv/` 或安装目录里的 `.venv/`
- `server/certs/`：自动生成的证书
- `server/.run/`：进程号和日志
- `turn.secret`：如果启用了中心转发

网页查找顺序：

1. 服务器目录下的 `static/`
2. 服务器目录下的 `h5/`
3. 仓库根目录的 `h5/`

所以本地直接运行 `server/app.py` 就能读到旁边的 `h5/`。部署到服务器时，把网页文件放到安装目录的 `static/`。

## 端口

| 端口 | 用途 |
| --- | --- |
| 7879 | HTTPS 页面和 `wss://地址:7879/ws` 信令 |
| 7880 | 手机说明页，HTTP |
| 3478 | 可选的 TURN 转发，UDP 和 TCP |

电脑浏览器打开 `https://地址:7879`。手机先打开 `http://地址:7880`，按说明信任证书，再进入通话页。

## 本地启动

需要 Python 3.10 或更高版本。

Windows：

```bat
start.bat
```

也可以：

```bat
cd server
py -m pip install -r requirements.txt
py app.py
```

Linux：

```sh
sh start.sh
```

`start.py` 支持这些命令：

```text
start.py
start.py start
start.py stop
start.py restart
start.py status
start.py install
```

直接运行 `start.py` 会安装环境、处理防火墙和开机自启，然后给出启动菜单。

只想临时看页面、不改防火墙时，用 `py app.py`。本机测试如果走 HTTP，必须带上端口，例如 `http://127.0.0.1:17879`。手机浏览器要用摄像头时必须走 HTTPS。

常用参数：

```text
py app.py --host 0.0.0.0 --port 7879 --help-port 7880
py app.py --name 公网地址
py app.py --http
```

`--name` 把额外域名或 IP 写进证书。`--http` 只开 HTTP，手机浏览器不能开摄像头。

## 部署

安装目录建议继续用原来的位置。把这些放进去：

```text
安装目录/
  app.py
  requirements.txt
  start.py
  start.sh
  static/
    index.html
    app.js
    style.css
    e2ee-worker.js
```

`static/` 里的四个文件来自仓库的 `h5/`。

然后：

```sh
python3 start.py install
python3 start.py start
```

Linux 上如果已经有 `1v1-video` 服务，更新文件后重启该服务。服务的工作目录必须是安装目录，这样 `app.py` 才能找到 `static/` 和 `certs/`。

健康检查：`https://地址:7879/health` 应返回 `{"ok":true}`。页面应加载 `/static/app.js`，加密脚本应是 `/static/e2ee-worker.js`。

## 证书

没有现成 HTTPS 时，服务器会在 `certs/` 里自己生成证书。浏览器会提示不安全，选继续访问即可。手机按 7880 说明页安装或信任证书。

证书和私钥不要放进 git。

## 中心转发

如果安装目录里有 `turn.secret`，加入房间时服务器会下发 TURN 账号。没有这个文件时，只能直连。直连失败时，两边至少有一边勾选「强制走中心服」。画面仍然加密，服务器只转运。
