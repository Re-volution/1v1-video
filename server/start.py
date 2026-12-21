"""一键安装并管理视频通话服务。Windows、Ubuntu、Debian、CentOS 共用。"""

import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
VENV = ROOT / ".venv"
RUN = ROOT / ".run"
PID_FILE = RUN / "app.pid"
LOG_FILE = RUN / "app.log"
REQUIREMENTS = ROOT / "requirements.txt"
PORT = 7879
HELP_PORT = 7880
MIRROR = "https://mirrors.aliyun.com/pypi/simple"
SERVICE = "1v1-video"


def venv_python() -> Path:
    if os.name == "nt":
        return VENV / "Scripts" / "python.exe"
    return VENV / "bin" / "python"


def say(text: str) -> None:
    print(text, flush=True)


def run(cmd: list[str], **kwargs) -> int:
    return subprocess.call(cmd, cwd=ROOT, **kwargs)


def installed() -> bool:
    python = venv_python()
    if not python.exists():
        return False
    code = run([str(python), "-c", "import fastapi, uvicorn, cryptography"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return code == 0


def pip_install(python: Path) -> None:
    base = [str(python), "-m", "pip", "install", "-U", "pip"]
    req = [str(python), "-m", "pip", "install", "-r", str(REQUIREMENTS)]
    if run(base) != 0 or run(req) != 0:
        say("默认源安装失败，改用镜像再试一次")
        host = "mirrors.aliyun.com"
        if run(base + ["-i", MIRROR, "--trusted-host", host]) != 0:
            raise SystemExit("pip 升级失败")
        if run(req + ["-i", MIRROR, "--trusted-host", host]) != 0:
            raise SystemExit("依赖安装失败")


def install() -> None:
    if sys.version_info < (3, 10):
        raise SystemExit("需要 Python 3.10 或更高版本")
    say("正在安装运行环境")
    if not REQUIREMENTS.exists():
        raise SystemExit("缺少 requirements.txt")
    python = venv_python()
    if not python.exists():
        if run([sys.executable, "-m", "venv", str(VENV)]) != 0:
            raise SystemExit("创建虚拟环境失败。Debian/Ubuntu 请先安装 python3-venv")
    pip_install(python)
    if not installed():
        raise SystemExit("安装后仍无法导入依赖")
    say("环境已就绪")


def read_pid() -> int:
    try:
        return int(PID_FILE.read_text(encoding="utf-8").strip())
    except (OSError, ValueError):
        return 0


def alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    return True


def root_call(cmd: list[str]) -> int:
    if os.name != "nt" and hasattr(os, "geteuid") and os.geteuid() != 0:
        cmd = ["sudo", *cmd]
    return run(cmd)


def quiet(cmd: list[str]) -> int:
    return subprocess.call(cmd, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def have(name: str) -> bool:
    return shutil.which(name) is not None


def quiet_root(cmd: list[str]) -> int:
    if os.name != "nt" and hasattr(os, "geteuid") and os.geteuid() != 0:
        cmd = ["sudo", *cmd]
    return quiet(cmd)


def disable_firewall() -> None:
    if os.name == "nt":
        if run(["netsh", "advfirewall", "set", "allprofiles", "state", "off"]) != 0:
            say("关闭防火墙失败，请用管理员身份重新运行")
            return
        say("已关闭 Windows 防火墙，重启后也不会再打开")
        return

    changed = False
    if have("ufw") and quiet_root(["ufw", "disable"]) == 0:
        changed = True
    if have("systemctl"):
        for unit in ("firewalld", "ufw", "nftables", "iptables", "ip6tables", "netfilter-persistent"):
            if quiet_root(["systemctl", "disable", "--now", unit]) == 0:
                changed = True
    if have("iptables"):
        ok = True
        for args in (
            ["iptables", "-P", "INPUT", "ACCEPT"],
            ["iptables", "-P", "FORWARD", "ACCEPT"],
            ["iptables", "-P", "OUTPUT", "ACCEPT"],
            ["iptables", "-F"],
        ):
            ok = quiet_root(args) == 0 and ok
        changed = changed or ok
    if have("ip6tables"):
        for args in (
            ["ip6tables", "-P", "INPUT", "ACCEPT"],
            ["ip6tables", "-P", "FORWARD", "ACCEPT"],
            ["ip6tables", "-P", "OUTPUT", "ACCEPT"],
            ["ip6tables", "-F"],
        ):
            quiet_root(args)
    if changed:
        say("已关闭防火墙，重启后也不会再打开")
    else:
        say("没有关掉防火墙，请用 root 重新运行")


def autostart_enabled() -> bool:
    if os.name == "nt":
        return quiet(["schtasks", "/Query", "/TN", SERVICE]) == 0
    if not have("systemctl"):
        return False
    return quiet(["systemctl", "is-enabled", SERVICE]) == 0


def use_systemd() -> bool:
    return os.name != "nt" and have("systemctl") and Path(f"/etc/systemd/system/{SERVICE}.service").exists()


def service_active() -> bool:
    if os.name == "nt" or not have("systemctl"):
        return False
    return quiet(["systemctl", "is-active", SERVICE]) == 0


def enable_autostart() -> None:
    if not installed():
        return
    python = venv_python()
    app = ROOT / "app.py"
    if os.name == "nt":
        launcher = VENV / "Scripts" / "pythonw.exe"
        if not launcher.exists():
            launcher = python
        command = f'"{launcher}" "{ROOT / "start.py"}" start'
        create = [
            "schtasks", "/Create", "/F", "/TN", SERVICE, "/SC", "ONSTART",
            "/DELAY", "0000:20", "/RU", "SYSTEM", "/RL", "HIGHEST", "/TR", command,
        ]
        if run(create) != 0:
            create.remove("/DELAY")
            create.remove("0000:20")
            if run(create) != 0:
                say("设置开机自动运行失败，请用管理员身份重新运行")
                return
        say("已设置开机自动运行")
        return

    if not have("systemctl"):
        say("没有 systemd，无法设置开机自动运行")
        return
    unit = f"""[Unit]
Description=1v1 video call
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory={ROOT}
ExecStart={python} {app} --host 0.0.0.0 --port {PORT} --help-port {HELP_PORT}
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
"""
    RUN.mkdir(exist_ok=True)
    local_unit = RUN / f"{SERVICE}.service"
    local_unit.write_text(unit, encoding="utf-8")
    if root_call(["cp", str(local_unit), f"/etc/systemd/system/{SERVICE}.service"]) != 0:
        say("设置开机自动运行失败，请用 root 重新运行")
        return
    root_call(["systemctl", "daemon-reload"])
    if root_call(["systemctl", "enable", SERVICE]) != 0:
        say("设置开机自动运行失败")
        return
    say("已设置开机自动运行")


def prepare() -> None:
    if not installed():
        install()
    disable_firewall()
    enable_autostart()


def running() -> bool:
    pid = read_pid()
    if alive(pid):
        return True
    if PID_FILE.exists():
        PID_FILE.unlink(missing_ok=True)
    return False


def start() -> None:
    prepare()
    if use_systemd():
        if service_active():
            say(f"已经在运行  https://127.0.0.1:{PORT}")
            return
        if root_call(["systemctl", "start", SERVICE]) != 0:
            say("启动失败，可执行 systemctl status 1v1-video 查看原因")
            return
        say(f"已启动  https://127.0.0.1:{PORT}")
        say(f"手机说明页  http://127.0.0.1:{HELP_PORT}")
        return
    if running():
        say(f"已经在运行  https://127.0.0.1:{PORT}")
        return
    RUN.mkdir(exist_ok=True)
    log = open(LOG_FILE, "a", encoding="utf-8")
    kwargs: dict = {}
    if os.name == "nt":
        kwargs["creationflags"] = subprocess.CREATE_NEW_PROCESS_GROUP | subprocess.DETACHED_PROCESS
    else:
        kwargs["start_new_session"] = True
    proc = subprocess.Popen(
        [str(venv_python()), "app.py", "--host", "0.0.0.0", "--port", str(PORT), "--help-port", str(HELP_PORT)],
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        stdout=log,
        stderr=subprocess.STDOUT,
        **kwargs,
    )
    PID_FILE.write_text(str(proc.pid), encoding="utf-8")
    log.close()
    time.sleep(1.2)
    if not alive(proc.pid):
        say(f"启动失败，请查看 {LOG_FILE.name}")
        return
    say(f"已启动  https://127.0.0.1:{PORT}")
    say(f"手机说明页  http://127.0.0.1:{HELP_PORT}")


def stop() -> None:
    if use_systemd():
        if not service_active():
            say("当前没有运行")
            return
        root_call(["systemctl", "stop", SERVICE])
        say("已关闭")
        return
    pid = read_pid()
    if not alive(pid):
        PID_FILE.unlink(missing_ok=True)
        say("当前没有运行")
        return
    if os.name == "nt":
        subprocess.call(["taskkill", "/PID", str(pid), "/T", "/F"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
        for _ in range(20):
            if not alive(pid):
                break
            time.sleep(0.1)
        if alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
    PID_FILE.unlink(missing_ok=True)
    say("已关闭")


def restart() -> None:
    if use_systemd() and installed():
        prepare()
        if root_call(["systemctl", "restart", SERVICE]) != 0:
            say("重启失败，可执行 systemctl status 1v1-video 查看原因")
            return
        say(f"已重启  https://127.0.0.1:{PORT}")
        return
    stop()
    start()


def status() -> None:
    if not installed():
        say("尚未安装")
        return
    active = service_active() if use_systemd() else running()
    if active:
        say(f"运行中  https://127.0.0.1:{PORT}")
    else:
        say("已安装，当前没有运行")
    say("开机自启已开启" if autostart_enabled() else "开机自启未开启")


def menu() -> None:
    actions = {"1": start, "2": restart, "3": stop, "4": None}
    while True:
        say("")
        status()
        say("1) 启动")
        say("2) 重启")
        say("3) 关闭")
        say("4) 退出")
        try:
            choice = input("请选择: ").strip()
        except (EOFError, KeyboardInterrupt):
            say("")
            return
        if choice == "4":
            return
        action = actions.get(choice)
        if action is None:
            say("请输入 1 到 4")
            continue
        action()


def main() -> None:
    command = sys.argv[1].lower() if len(sys.argv) > 1 else ""
    commands = {"start": start, "stop": stop, "restart": restart, "status": status, "install": install}
    if command == "install":
        prepare()
        return
    if command in commands:
        commands[command]()
        return
    if command:
        raise SystemExit("用法: start.py [start|stop|restart|status|install]")
    if not installed():
        start()
        if sys.stdin.isatty():
            menu()
        return
    prepare()
    if sys.stdin.isatty():
        menu()
    elif not (service_active() if use_systemd() else running()):
        start()


if __name__ == "__main__":
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass
    main()
