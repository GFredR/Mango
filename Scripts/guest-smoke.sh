#!/bin/bash
# guest-smoke.sh — Mango guest 一键体检（VM 运行时在宿主机执行）
#
# 用法:
#   Scripts/guest-smoke.sh            # 自动从 `adb devices` 找 Mango guest（127.0.0.1:*）
#   Scripts/guest-smoke.sh 5556       # 显式指定 adb 端口（看 Mango 日志里的「adb 转发端口」）
#
# 检查项对应真实踩过的坑：
#   1. 引导状态          —— guest 起没起来
#   2. 指针位置调试浮层  —— 顶部灰红条+轨迹线（应为 0）
#   3. Download 目录     —— 「下载了却找不到」第一现场
#   4. 浏览器私有目录    —— 下载去向第二现场
#   5. 磁盘空间          —— 下载失败的隐形原因
#   6. 分辨率/方向       —— wm size
#   7. 前台应用          —— 按应用映射自动切换的数据源
#   8. 第三方应用数      —— 安装链路是否通
#
# 退出码: 0 = 全部通过/仅警告; 1 = 有失败项; 2 = 环境问题（没 adb / 没找到 guest）
set -u

PASS=0; FAIL=0; WARN=0
say_pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
say_fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }
say_warn() { echo "  [WARN] $1"; WARN=$((WARN + 1)); }

# ── 定位 adb（与 AdbChannel.locateBinary 同款策略）──
ADB=""
for c in /opt/local/bin/adb /usr/local/bin/adb /opt/homebrew/bin/adb \
         "${HOME}/Library/Android/sdk/platform-tools/adb"; do
  if [ -x "$c" ]; then ADB="$c"; break; fi
done
if [ -z "$ADB" ]; then
  echo "未找到 adb。安装：brew install --cask android-platform-tools"
  exit 2
fi
echo "adb: ${ADB}"

# ── 定位 guest 端口 ──
PORT="${1:-}"
if [ -z "$PORT" ]; then
  PORT=$("${ADB}" devices | awk '/^127\.0\.0\.1:[0-9]+[[:space:]]+device$/ { sub(/.*:/, "", $1); print $1; exit }')
fi
if [ -z "$PORT" ]; then
  echo "未发现已连接的 Mango guest。先启动 VM，或显式传端口：Scripts/guest-smoke.sh 5555"
  exit 2
fi
SERIAL="127.0.0.1:${PORT}"
echo "guest: ${SERIAL}"
echo

adbsh() { "${ADB}" -s "${SERIAL}" shell "$@" 2>/dev/null; }

echo "== 1. guest 引导状态 =="
BOOT=$(adbsh getprop sys.boot_completed | tr -d '\r')
if [ "$BOOT" = "1" ]; then
  say_pass "引导完成（sys.boot_completed=1）"
else
  say_fail "未完成引导（got '${BOOT}'）——guest 还在启动或起不来，稍候重跑"
fi
echo "  Android 版本: $(adbsh getprop ro.build.version.release | tr -d '\r' || echo 未知)"
echo

echo "== 2. 指针位置调试浮层（顶部灰红条+轨迹线，应为 0）=="
PL=$(adbsh settings get secure pointer_location | tr -d '\r')
case "$PL" in
  0|null|"")
    say_pass "pointer_location=${PL:-0}——调试浮层已关"
    ;;
  1)
    say_fail "pointer_location=1——调试浮层仍在显示。等 VM 引导完成后再重启一次 Mango VM 即自动关闭；或手动执行："
    echo "         ${ADB} -s ${SERIAL} shell settings put secure pointer_location 0"
    ;;
  *)
    say_warn "pointer_location=非预期值 '${PL}'"
    ;;
esac
echo

echo "== 3. guest Download 目录（「下载了却找不到」第一现场）=="
DL=$(adbsh ls /sdcard/Download/)
DL_N=$(printf '%s' "$DL" | grep -c . || true)
if printf '%s' "$DL" | grep -qi "No such file"; then
  say_fail "/sdcard/Download 目录不存在"
elif [ "$DL_N" -eq 0 ]; then
  say_warn "Download 为空——若刚在 guest 浏览器点过下载：大概率仍在下载中/已失败/写进了浏览器私有目录（看下一项）"
else
  say_pass "Download 有 ${DL_N} 项："
  printf '%s\n' "$DL" | sed 's/^/    /'
fi
echo

echo "== 4. 浏览器/应用私有下载目录（下载去向第二现场）=="
PRIV=$(adbsh "ls -d /sdcard/Android/data/*/files/Download 2>/dev/null")
PRIV_N=$(printf '%s' "$PRIV" | grep -c . || true)
if [ "$PRIV_N" -eq 0 ]; then
  say_pass "没有应用把私有目录建在 Android/data/*/files/Download"
else
  say_warn "${PRIV_N} 个应用有私有 Download 目录（下载可能落在里面）："
  printf '%s\n' "$PRIV" | sed 's/^/    /'
  echo "    → 逐个查看：${ADB} -s ${SERIAL} shell ls /sdcard/Android/data/<包名>/files/Download"
fi
echo

echo "== 5. /sdcard 剩余空间（下载失败的隐形原因）=="
DF=$(adbsh df -h /sdcard | tail -1 | awk '{print $4}')
if [ -n "$DF" ]; then
  say_pass "/sdcard 剩余 ${DF}"
else
  say_warn "读不到 /sdcard 空间信息"
fi
echo

echo "== 6. 分辨率 / 方向 =="
echo "  $(adbsh wm size | tr -d '\r')"
echo "  $(adbsh settings get system user_rotation | tr -d '\r' | sed 's/^/user_rotation=/' )"
echo

echo "== 7. 前台应用（按应用映射自动切换的数据源）=="
FG=$(adbsh "dumpsys window 2>/dev/null" | grep -E "mCurrentFocus|mFocusedApp" | head -2 | tr -d '\r')
if [ -n "$FG" ]; then
  say_pass "已取到焦点窗口："
  printf '%s\n' "$FG" | sed 's/^/    /'
else
  say_warn "取不到焦点窗口（桌面/Launcher 或 dumpsys 字段变化）"
fi
echo

echo "== 8. 第三方应用（安装链路是否通）=="
N3=$(adbsh pm list packages -3 | grep -c . || true)
if [ "$N3" -gt 0 ]; then
  say_pass "已装 ${N3} 个第三方应用"
else
  say_warn "0 个第三方应用（还没装过 APK）"
fi
echo

echo "──────────────────────────────"
echo "结果: ${PASS} 通过 / ${FAIL} 失败 / ${WARN} 警告"
if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
exit 0
