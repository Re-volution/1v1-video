@echo off
setlocal
chcp 65001 >nul
cd /d "%~dp0"

net session >nul 2>&1
if errorlevel 1 (
  echo 需要管理员权限，以便关闭防火墙并设置开机启动。
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
  exit /b
)

set "PY="
where py >nul 2>&1 && py -3 -c "import sys; raise SystemExit(0 if sys.version_info>=(3,10) else 1)" >nul 2>&1 && set "PY=py -3"
if not defined PY where python >nul 2>&1 && python -c "import sys; raise SystemExit(0 if sys.version_info>=(3,10) else 1)" >nul 2>&1 && set "PY=python"
if not defined PY (
  echo 未找到 Python 3.10 或更高版本，正在用 winget 安装...
  winget install -e --id Python.Python.3.12 --scope user --accept-package-agreements --accept-source-agreements
  if errorlevel 1 (
    echo 自动安装失败。请先安装 Python 3.10 或更高版本，再重新运行本脚本。
    pause
    exit /b 1
  )
  set "PY=py -3"
)

%PY% "%~dp0start.py" %*
echo.
pause
endlocal
