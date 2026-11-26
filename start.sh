#!/bin/sh
set -e
cd "$(dirname "$0")"

if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo "$0" "$@"
  fi
  echo "没有 root 权限，无法关闭防火墙或设置开机启动"
fi

as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    echo "需要 root 权限来安装 Python"
    exit 1
  fi
}

install_python() {
  if command -v apt-get >/dev/null 2>&1; then
    as_root apt-get update
    as_root apt-get install -y python3 python3-venv python3-pip
    return
  fi
  if command -v dnf >/dev/null 2>&1; then
    as_root dnf install -y python3 python3-pip
    return
  fi
  if command -v yum >/dev/null 2>&1; then
    as_root yum install -y python3 python3-pip
    return
  fi
  echo "无法识别包管理器。请先安装 Python 3.10 或更高版本。"
  exit 1
}

pick=""
for candidate in python3.12 python3.11 python3.10 python3; do
  if command -v "$candidate" >/dev/null 2>&1; then
    if "$candidate" -c 'import sys; raise SystemExit(0 if sys.version_info>=(3,10) else 1)' >/dev/null 2>&1; then
      pick="$candidate"
      break
    fi
  fi
done

if [ -z "$pick" ]; then
  echo "未找到 Python 3.10 或更高版本，正在安装..."
  install_python
  for candidate in python3.12 python3.11 python3.10 python3; do
    if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys; raise SystemExit(0 if sys.version_info>=(3,10) else 1)' >/dev/null 2>&1; then
      pick="$candidate"
      break
    fi
  done
fi

if [ -z "$pick" ]; then
  echo "系统源里的 Python 低于 3.10。Ubuntu/Debian 可安装 python3.11 或 python3.12 后再运行。"
  exit 1
fi

if ! "$pick" -c "import venv" >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then
    as_root apt-get install -y python3-venv
  fi
fi

exec "$pick" "$PWD/start.py" "$@"
