# -*- coding: utf-8 -*-
"""一对一视频通话。浏览器负责 WebRTC，Python 只托管页面并交换信令。

在 server 目录运行后自动开启 HTTPS，不用另外申请证书:
    py -m pip install -r requirements.txt
    py app.py --name 公网IP

网页文件优先读取同目录的 static/，没有时读取仓库里的 ../h5。
手机先打开提示页 http://IP:7880 ，再进入 https://IP:7879 。
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import html
import json
import re
import socket
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from ipaddress import ip_address
from pathlib import Path

from fastapi import FastAPI, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

ROOT = Path(__file__).resolve().parent
CERT_DIR = ROOT / "certs"


def find_static() -> Path:
    for candidate in (ROOT / "static", ROOT / "h5", ROOT.parent / "h5"):
        if (candidate / "index.html").is_file():
            return candidate
    raise SystemExit("找不到网页文件。仓库里应有 h5 目录，服务器上应有 static 目录。")


STATIC = find_static()
ROOM_RE = re.compile(r"[a-z0-9]{3,12}")
MAX_MESSAGE = 200_000

# join {room, name} -> waiting | matched | full | error
# cipher 是两端用私钥加密后的信令，服务器只原样转发给另一个人
# 房间最多 2 人。leave 或连接断开 -> 对端收到 peer-left
ROOM_LIMIT = 2

app = FastAPI(title="视频通话", docs_url=None, redoc_url=None)


@dataclass
class Peer:
    ws: WebSocket
    name: str
    peer_id: str
    room: str
    relay: bool = False


rooms: dict[str, list[Peer]] = {}


def log(message: str) -> None:
    print(message, flush=True)


async def send(ws: WebSocket, payload: dict) -> None:
    try:
        await ws.send_json(payload)
    except Exception:
        log("信令发送失败，对端可能已经离开")


def clean_room(value: object) -> str | None:
    if not isinstance(value, str):
        return None
    room = re.sub(r"\s+", "", value.strip().lower())
    if ROOM_RE.fullmatch(room) is None:
        return None
    return room


def clean_name(value: object) -> str:
    if not isinstance(value, str):
        return "访客"
    name = "".join(ch for ch in value.strip() if ch.isprintable())[:20]
    return name or "访客"


def turn_secret() -> str:
    try:
        return (ROOT / "turn.secret").read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def request_host(ws: WebSocket) -> str:
    host = ws.headers.get("host") or ws.url.hostname or "127.0.0.1"
    if host.startswith("["):
        return host.split("]", 1)[0][1:]
    return host.split(":", 1)[0]


def turn_ice_servers(host: str) -> list[dict[str, object]] | None:
    secret = turn_secret()
    if not secret:
        return None
    username = f"{int(time.time()) + 3600}:1v1"
    credential = base64.b64encode(hmac.new(secret.encode(), username.encode(), hashlib.sha1).digest()).decode()
    return [
        {
            "urls": [
                f"turn:{host}:3478?transport=udp",
                f"turn:{host}:3478?transport=tcp",
            ],
            "username": username,
            "credential": credential,
        }
    ]


def other_of(peer: Peer) -> Peer | None:
    for item in rooms.get(peer.room, []):
        if item.peer_id != peer.peer_id:
            return item
    return None


async def leave(peer: Peer) -> None:
    occupants = rooms.get(peer.room, [])
    if not any(item.peer_id == peer.peer_id for item in occupants):
        return
    remaining = [item for item in occupants if item.peer_id != peer.peer_id]
    if remaining:
        rooms[peer.room] = remaining
        await send(remaining[0].ws, {"type": "peer-left"})
    else:
        rooms.pop(peer.room, None)
    log(f"[房间 {peer.room}] {peer.name} 离开（{len(remaining)}/2）")


async def join_room(ws: WebSocket, message: dict) -> Peer | None:
    room = clean_room(message.get("room"))
    if room is None:
        await send(ws, {"type": "error", "message": "房间号需要 3 到 12 位字母或数字"})
        return None

    name = clean_name(message.get("name"))
    occupants = rooms.setdefault(room, [])
    if len(occupants) >= ROOM_LIMIT:
        await send(ws, {"type": "full"})
        await ws.close(code=4000)
        return None

    peer = Peer(
        ws=ws,
        name=name,
        peer_id=uuid.uuid4().hex[:8],
        room=room,
        relay=message.get("relay") is True,
    )
    occupants.append(peer)
    log(f"[房间 {room}] {name} 进入（{len(occupants)}/2）")

    if len(occupants) == 1:
        await send(ws, {"type": "waiting", "room": room})
        return peer

    first, second = occupants[0], occupants[1]
    relay = first.relay or second.relay
    host = request_host(ws)
    if relay and not turn_secret():
        log(f"[房间 {room}] 需要中心服转发，但服务器还没有 turn.secret")
        relay = False
    log(f"[房间 {room}] 两人都到了，开始握手" + ("，经中心服转发" if relay else ""))
    await send(first.ws, matched_message(False, second.name, room, relay, turn_ice_servers(host) if relay else None))
    await send(second.ws, matched_message(True, first.name, room, relay, turn_ice_servers(host) if relay else None))
    return peer


def matched_message(initiator: bool, peer_name: str, room: str, relay: bool, ice: list[dict[str, object]] | None) -> dict:
    payload: dict[str, object] = {
        "type": "matched",
        "initiator": initiator,
        "peerName": peer_name,
        "room": room,
        "relay": relay,
    }
    if relay and ice:
        payload["iceServers"] = ice
    return payload


async def relay(peer: Peer, message: dict) -> None:
    target = other_of(peer)
    if target is None:
        return
    kind = message.get("type")
    if kind == "cipher":
        payload = message.get("payload")
        if not isinstance(payload, str) or not payload:
            return
        log(f"[房间 {peer.room}] 转发加密信令")
        await send(target.ws, {"type": "cipher", "payload": payload})
        return
    if kind == "key-mismatch":
        log(f"[房间 {peer.room}] 私钥不一致")
        await send(target.ws, {"type": "key-mismatch"})


async def handle_message(ws: WebSocket, peer: Peer | None, message: object) -> Peer | None:
    if not isinstance(message, dict):
        return peer
    kind = message.get("type")
    if kind == "ping":
        await send(ws, {"type": "pong"})
        return peer
    if kind == "join":
        if peer is not None:
            return peer
        return await join_room(ws, message)
    if peer is None:
        await send(ws, {"type": "error", "message": "请先加入房间"})
        return None
    if kind == "leave":
        await leave(peer)
        return None
    if kind in {"cipher", "key-mismatch"}:
        await relay(peer, message)
    return peer


@app.get("/")
async def index() -> FileResponse:
    return FileResponse(STATIC / "index.html", headers={"Cache-Control": "no-cache"})


@app.get("/health")
async def health() -> dict[str, bool]:
    return {"ok": True}


@app.websocket("/ws")
async def signaling(websocket: WebSocket) -> None:
    await websocket.accept()
    peer: Peer | None = None
    try:
        while True:
            frame = await websocket.receive()
            if frame["type"] == "websocket.disconnect":
                break
            raw = frame.get("text")
            if not isinstance(raw, str):
                continue
            if len(raw) > MAX_MESSAGE:
                await websocket.close(code=1009)
                break
            try:
                message = json.loads(raw)
            except json.JSONDecodeError:
                await send(websocket, {"type": "error", "message": "无效消息"})
                continue
            peer = await handle_message(websocket, peer, message)
    except WebSocketDisconnect:
        pass
    finally:
        if peer is not None:
            await leave(peer)


class FreshStatic(StaticFiles):
    async def get_response(self, path: str, scope):  # type: ignore[no-untyped-def]
        response = await super().get_response(path, scope)
        response.headers["Cache-Control"] = "no-cache"
        return response


app.mount("/static", FreshStatic(directory=STATIC), name="static")


def lan_ip() -> str:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        return sock.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        sock.close()


def cert_names(extra: list[str] | None = None) -> list[str]:
    names = ["localhost", "127.0.0.1"]
    ip = lan_ip()
    if ip not in names:
        names.append(ip)
    for item in extra or []:
        item = item.strip()
        if item and item not in names:
            names.append(item)
    return names


def _alt_names(names: list[str]):
    from cryptography import x509

    alt_names: list[x509.GeneralName] = []
    for name in names:
        try:
            alt_names.append(x509.IPAddress(ip_address(name)))
        except ValueError:
            alt_names.append(x509.DNSName(name))
    return alt_names


def ensure_cert(extra: list[str] | None = None) -> tuple[Path, Path, Path]:
    try:
        from cryptography import x509
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import rsa
        from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID
    except ImportError as exc:
        raise SystemExit("缺少 cryptography，请先执行: py -m pip install -r requirements.txt") from exc

    CERT_DIR.mkdir(exist_ok=True)
    cert_path = CERT_DIR / "cert.pem"
    key_path = CERT_DIR / "key.pem"
    ca_path = CERT_DIR / "ca.pem"
    ca_key_path = CERT_DIR / "ca-key.pem"
    stamp_path = CERT_DIR / "hosts.txt"
    names = cert_names(extra)
    stamp = ["ca-v2", *names]
    if cert_path.exists() and key_path.exists() and ca_path.exists() and stamp_path.exists():
        if stamp_path.read_text(encoding="utf-8").splitlines() == stamp:
            return cert_path, key_path, ca_path

    now = datetime.now(timezone.utc)
    ca_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    ca_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "1v1 video local CA")])
    ca_cert = (
        x509.CertificateBuilder()
        .subject_name(ca_name)
        .issuer_name(ca_name)
        .public_key(ca_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now)
        .not_valid_after(now + timedelta(days=3650))
        .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
        .add_extension(
            x509.KeyUsage(
                digital_signature=True,
                content_commitment=False,
                key_encipherment=False,
                data_encipherment=False,
                key_agreement=False,
                key_cert_sign=True,
                crl_sign=True,
                encipher_only=False,
                decipher_only=False,
            ),
            critical=True,
        )
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(ca_key.public_key()), critical=False)
        .sign(ca_key, hashes.SHA256())
    )

    server_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    server_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, names[0])])
    server_cert = (
        x509.CertificateBuilder()
        .subject_name(server_name)
        .issuer_name(ca_name)
        .public_key(server_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now)
        .not_valid_after(now + timedelta(days=825))
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(x509.SubjectAlternativeName(_alt_names(names)), critical=False)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .add_extension(
            x509.KeyUsage(
                digital_signature=True,
                content_commitment=False,
                key_encipherment=True,
                data_encipherment=False,
                key_agreement=False,
                key_cert_sign=False,
                crl_sign=False,
                encipher_only=False,
                decipher_only=False,
            ),
            critical=True,
        )
        .add_extension(
            x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()),
            critical=False,
        )
        .sign(ca_key, hashes.SHA256())
    )

    def pem_key(private_key) -> bytes:
        return private_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.TraditionalOpenSSL,
            encryption_algorithm=serialization.NoEncryption(),
        )

    ca_pem = ca_cert.public_bytes(serialization.Encoding.PEM)
    ca_key_path.write_bytes(pem_key(ca_key))
    ca_path.write_bytes(ca_pem)
    key_path.write_bytes(pem_key(server_key))
    cert_path.write_bytes(server_cert.public_bytes(serialization.Encoding.PEM) + ca_pem)
    stamp_path.write_text("\n".join(stamp), encoding="utf-8")
    log(f"已生成本地证书，包含: {', '.join(names)}")
    return cert_path, key_path, ca_path


def mobileconfig(ca_pem_path: Path) -> bytes:
    from cryptography import x509
    from cryptography.hazmat.primitives import serialization

    ca_cert = x509.load_pem_x509_certificate(ca_pem_path.read_bytes())
    der = base64.b64encode(ca_cert.public_bytes(serialization.Encoding.DER)).decode("ascii")
    profile_id = str(uuid.uuid5(uuid.NAMESPACE_DNS, "1v1-video-ca"))
    cert_id = str(uuid.uuid5(uuid.NAMESPACE_DNS, "1v1-video-ca-cert"))
    xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>PayloadContent</key>
  <array>
    <dict>
      <key>PayloadCertificateFileName</key>
      <string>1v1-video-ca.cer</string>
      <key>PayloadContent</key>
      <data>{der}</data>
      <key>PayloadDescription</key>
      <string>用于在手机浏览器里打开摄像头</string>
      <key>PayloadDisplayName</key>
      <string>视频通话本地证书</string>
      <key>PayloadIdentifier</key>
      <string>com.1v1video.ca.cert</string>
      <key>PayloadType</key>
      <string>com.apple.security.root</string>
      <key>PayloadUUID</key>
      <string>{cert_id}</string>
      <key>PayloadVersion</key>
      <integer>1</integer>
    </dict>
  </array>
  <key>PayloadDisplayName</key>
  <string>视频通话证书</string>
  <key>PayloadIdentifier</key>
  <string>com.1v1video.ca</string>
  <key>PayloadType</key>
  <string>Configuration</string>
  <key>PayloadUUID</key>
  <string>{profile_id}</string>
  <key>PayloadVersion</key>
  <integer>1</integer>
</dict>
</plist>
"""
    return xml.encode("utf-8")


def help_page(https_port: int, hostname: str) -> bytes:
    host = html.escape(hostname or "127.0.0.1")
    secure = html.escape(f"https://{hostname}:{https_port}/")
    body = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>打开手机摄像头</title>
  <style>
    body {{ margin: 0; font-family: "PingFang SC", "Microsoft YaHei", sans-serif; background: #101114; color: #f4f1ea; }}
    main {{ max-width: 520px; margin: 0 auto; padding: 28px 18px 48px; }}
    h1 {{ font-size: 28px; letter-spacing: -0.04em; }}
    p, li {{ line-height: 1.6; color: #d9d3c7; }}
    a.button {{ display: block; margin: 18px 0; padding: 14px 16px; border-radius: 14px; background: #e8ff47; color: #17180d; text-align: center; font-weight: 700; text-decoration: none; }}
    a.link {{ color: #e8ff47; }}
    code {{ color: #fff; }}
  </style>
</head>
<body>
  <main>
    <h1>不用自己申请 HTTPS</h1>
    <p>手机浏览器只有在加密地址下才允许使用摄像头。这个程序已经自动生成证书，不需要域名，也不需要去购买证书。</p>
    <a class="button" href="{secure}">打开视频通话</a>
    <h2>安卓 Chrome</h2>
    <ol>
      <li>点上面的按钮。</li>
      <li>看到「您的连接不是私密连接」时，点「高级」。</li>
      <li>再点「继续前往 {host}」。</li>
      <li>允许摄像头和麦克风。</li>
    </ol>
    <h2>iPhone Safari</h2>
    <ol>
      <li>先点 <a class="link" href="/ca.mobileconfig">安装描述文件</a>。</li>
      <li>到「设置 → 通用 → VPN 与设备管理」里安装它。</li>
      <li>再到「设置 → 通用 → 关于本机 → 证书信任设置」，打开对「视频通话本地证书」的完全信任。</li>
      <li>回到这里，点「打开视频通话」，允许摄像头。</li>
    </ol>
    <p>电脑浏览器打开 <code>{secure}</code> 后，同样点继续访问即可。</p>
  </main>
</body>
</html>
"""
    return body.encode("utf-8")


def start_help_server(bind_host: str, help_port: int, https_port: int, ca_path: Path) -> None:
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:  # noqa: N802
            host = (self.headers.get("Host") or "127.0.0.1").split(":")[0]
            if self.path.startswith("/ca.mobileconfig"):
                body = mobileconfig(ca_path)
                content_type = "application/x-apple-aspen-config"
            elif self.path.startswith("/ca.pem"):
                body = ca_path.read_bytes()
                content_type = "application/x-pem-file"
            else:
                body = help_page(https_port, host)
                content_type = "text/html; charset=utf-8"
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt: str, *args) -> None:
            return

    try:
        server = ThreadingHTTPServer((bind_host, help_port), Handler)
    except OSError as exc:
        log(f"提示页端口 {help_port} 无法打开: {exc}")
        return
    threading.Thread(target=server.serve_forever, name="https-help", daemon=True).start()


def print_banner(host: str, port: int, https: bool, help_port: int, names: list[str]) -> None:
    print()
    print("  视频通话已启动")
    if https:
        print(f"  电脑打开    https://127.0.0.1:{port}")
        print("  证书提示不安全时，点「高级」再点「继续访问」，即可使用摄像头")
        if help_port:
            print(f"  手机先打开  http://{lan_ip()}:{help_port}")
            for name in names:
                if name not in {"localhost", "127.0.0.1"}:
                    print(f"              http://{name}:{help_port}")
            print(f"  然后再进    https://地址:{port}")
        print("  不需要自己申请 HTTPS 证书")
    else:
        print(f"  本机打开    http://127.0.0.1:{port}")
        print("  当前是 HTTP，手机浏览器不能打开摄像头。去掉 --http 后会自动启用加密地址")
    print("  两个人输入同一个房间号和同一串私钥就会接通")
    print()


def main() -> None:
    import argparse

    import uvicorn

    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass

    parser = argparse.ArgumentParser(description="一对一视频通话")
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=7879)
    parser.add_argument("--http", action="store_true", help="只用 HTTP。手机浏览器将无法打开摄像头")
    parser.add_argument("--help-port", type=int, default=7880, help="手机说明页端口，设为 0 则关闭")
    parser.add_argument("--name", action="append", default=[], help="写进证书的额外域名或 IP，可重复")
    args = parser.parse_args()

    ssl_kwargs: dict[str, str] = {}
    names = cert_names(args.name)
    if args.http:
        print_banner(args.host, args.port, False, 0, names)
    else:
        cert, key, ca_path = ensure_cert(args.name)
        ssl_kwargs = {"ssl_certfile": str(cert), "ssl_keyfile": str(key)}
        if args.help_port:
            start_help_server(args.host, args.help_port, args.port, ca_path)
        print_banner(args.host, args.port, True, args.help_port, names)
    uvicorn.run(app, host=args.host, port=args.port, log_level="warning", **ssl_kwargs)


if __name__ == "__main__":
    main()
