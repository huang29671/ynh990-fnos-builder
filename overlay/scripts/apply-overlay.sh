#!/bin/bash
# ============================================================
# YNH-990 Lite 定制层注入脚本（buildfnos.sh 挂载 root 分区后调用）
# 用法: apply-overlay.sh <ROOT_MOUNT> <DEVICE>
# 设计原则：
#   1) 只动 rootfs 内的固件与配置文件，不碰 boot/内核/分区表
#   2) 每个被覆盖的文件先备份到 /root/<备份目录>-<时间戳>/
#   3) 任一步失败不中断整包构建（记录 WARN，继续出包）
# ============================================================
set -uo pipefail

ROOT_MOUNT="${1:?need root mount}"
DEVICE_LC=$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OVERLAY_SRC="$HERE/rootfs"

# 读取构建开关
CONF="$(dirname "$HERE")/build.conf"
[[ -f "$CONF" ]] && source "$CONF"
WIFI_FIX="${WIFI_FIX:-1}"
SYS_TUNE="${SYS_TUNE:-1}"
WIFI_FW_REPO="${WIFI_FW_REPO:-armbian/firmware}"
WIFI_FW_BRANCH="${WIFI_FW_BRANCH:-master}"
WIFI_FW_BIN="${WIFI_FW_BIN:-brcmfmac43430b0-sdio.bin}"
WIFI_FW_TXT="${WIFI_FW_TXT:-brcmfmac43430b0-sdio.txt}"
BACKUP_DIR_NAME="${BACKUP_DIR_NAME:-ynh990-lite-backup}"

STAMP=$(date +%Y%m%d-%H%M)
BACKUP_DIR="$ROOT_MOUNT/root/${BACKUP_DIR_NAME}-${STAMP}"
LOG="$ROOT_MOUNT/root/${BACKUP_DIR_NAME}-${STAMP}.log"
mkdir -p "$BACKUP_DIR"

say() { echo "$*" | tee -a "$LOG"; }
warn() { echo "⚠️  $*" | tee -a "$LOG"; }

[[ -d "$ROOT_MOUNT/etc" ]] || { echo "❌ rootfs 结构异常: $ROOT_MOUNT"; exit 1; }

backup_if_exists() {
  local target="$1"
  [[ -e "$target" ]] || return 0
  local rel="${target#"$ROOT_MOUNT"/}"
  local dst="$BACKUP_DIR/$rel"
  mkdir -p "$(dirname "$dst")"
  cp -a "$target" "$dst" 2>/dev/null && say "  备份 $rel"
}

# ------------------------------------------------------------
# 1. WiFi 修复：AP6236(BCM43430b0) 固件 + NVRAM + 板卡专用文件名
#    说明：驱动按 /proc/device-tree/compatible 依次尝试
#    brcmfmac43430b0-sdio.<compatible>.bin，故按板卡名铺多份
# ------------------------------------------------------------
wifi_fix() {
  if [[ "$DEVICE_LC" != "ynh-990" ]]; then
    say "ℹ️ 当前设备 $DEVICE_LC 非 ynh-990，跳过 WiFi 修复"
    return 0
  fi

  say "📶 WiFi 修复开始（AP6236 / BCM43430b0）"

  local fw_dirs=()
  [[ -d "$ROOT_MOUNT/usr/lib/firmware/brcm" ]] && fw_dirs+=("$ROOT_MOUNT/usr/lib/firmware/brcm")
  if [[ -d "$ROOT_MOUNT/lib/firmware/brcm" && ! -L "$ROOT_MOUNT/lib/firmware" ]]; then
    fw_dirs+=("$ROOT_MOUNT/lib/firmware/brcm")
  fi
  if [[ ${#fw_dirs[@]} -eq 0 ]]; then
    mkdir -p "$ROOT_MOUNT/usr/lib/firmware/brcm"
    fw_dirs+=("$ROOT_MOUNT/usr/lib/firmware/brcm")
    say "  镜像无 brcm 固件目录，已创建"
  fi

  local work
  work=$(mktemp -d)
  local bin_urls=(
    "https://cdn.jsdelivr.net/gh/${WIFI_FW_REPO}@${WIFI_FW_BRANCH}/brcm/${WIFI_FW_BIN}"
    "https://raw.githubusercontent.com/${WIFI_FW_REPO}/${WIFI_FW_BRANCH}/brcm/${WIFI_FW_BIN}"
  )
  local txt_urls=(
    "https://cdn.jsdelivr.net/gh/${WIFI_FW_REPO}@${WIFI_FW_BRANCH}/brcm/${WIFI_FW_TXT}"
    "https://raw.githubusercontent.com/${WIFI_FW_REPO}/${WIFI_FW_BRANCH}/brcm/${WIFI_FW_TXT}"
  )

  fetch() {
    local out="$1"; shift
    local u
    for u in "$@"; do
      if curl -fsSL --retry 3 --connect-timeout 20 -o "$out" "$u"; then
        [[ -s "$out" ]] && { say "  下载成功 $(basename "$out") <- $u"; return 0; }
      fi
    done
    warn "下载失败: $(basename "$out")"
    return 1
  }

  local got_bin=0 got_txt=0
  fetch "$work/$WIFI_FW_BIN" "${bin_urls[@]}" && got_bin=1
  fetch "$work/$WIFI_FW_TXT" "${txt_urls[@]}" && got_txt=1

  if [[ $got_bin -eq 1 ]]; then
    local fwver
    fwver=$(strings "$work/$WIFI_FW_BIN" 2>/dev/null | grep -m1 'Version: 9' || true)
    say "  固件内部版本: ${fwver:-未知}"
  fi

  # YNH-990 板卡实际加载的是 RK3399 / Rock Pi 4B 系设备树，
  # compatible 名保持设备树原值不变（改了驱动就找不到固件）
  local compat_names=("radxa,rockpi4b" "rockchip,rk3399-rock-pi-4b" "radxa,rock-pi-4b")
  local dir name tgt
  for dir in "${fw_dirs[@]}"; do
    if [[ $got_bin -eq 1 ]]; then
      for name in "${compat_names[@]}"; do
        tgt="$dir/brcmfmac43430b0-sdio.${name}.bin"
        backup_if_exists "$tgt"
        cp -f "$work/$WIFI_FW_BIN" "$tgt" && say "  写入 $(basename "$tgt")"
      done
      for name in "brcmfmac43430b0-sdio.bin" "brcmfmac43430-sdio.bin"; do
        tgt="$dir/$name"
        if [[ ! -f "$tgt" ]]; then
          cp -f "$work/$WIFI_FW_BIN" "$tgt" && say "  补齐兜底 $name"
        else
          say "  已存在，保留原文件 $name"
        fi
      done
    fi
    if [[ $got_txt -eq 1 ]]; then
      for name in "${compat_names[@]}"; do
        tgt="$dir/brcmfmac43430b0-sdio.${name}.txt"
        backup_if_exists "$tgt"
        cp -f "$work/$WIFI_FW_TXT" "$tgt" && say "  写入 $(basename "$tgt")"
      done
      tgt="$dir/brcmfmac43430b0-sdio.txt"
      if [[ ! -f "$tgt" ]]; then
        cp -f "$work/$WIFI_FW_TXT" "$tgt" && say "  补齐兜底 brcmfmac43430b0-sdio.txt"
      fi
    fi
  done

  # 固化注入清单，刷机后便于核对
  {
    echo "# ynh990-lite wifi injection ${STAMP}"
    echo "device=${DEVICE_LC}"
    echo "firmware=${WIFI_FW_BIN}"
    echo "nvram=${WIFI_FW_TXT}"
    echo "dirs=${fw_dirs[*]}"
  } > "$ROOT_MOUNT/etc/ynh990-wifi.txt"

  rm -rf "$work"
  say "📶 WiFi 修复写入完成"
}

# ------------------------------------------------------------
# 2. 系统优化：把 overlay/rootfs 覆盖进镜像 + enable 首启单元
# ------------------------------------------------------------
system_tune() {
  say "🛠 系统优化层写入"
  if [[ ! -d "$OVERLAY_SRC" ]]; then
    warn "overlay/rootfs 不存在，跳过"
    return 0
  fi
  local f rel
  while IFS= read -r f; do
    rel="${f#"$OVERLAY_SRC"/}"
    backup_if_exists "$ROOT_MOUNT/$rel"
    mkdir -p "$ROOT_MOUNT/$(dirname "$rel")"
    cp -a "$f" "$ROOT_MOUNT/$rel" && say "  写入 /$rel"
  done < <(find "$OVERLAY_SRC" -type f)

  # 用符号链接 enable 单元，不需要 chroot
  local wants="$ROOT_MOUNT/etc/systemd/system/multi-user.target.wants"
  mkdir -p "$wants"
  local unit link
  for unit in ynh990-firstboot-tune.service ynh990-wifi-powersave-off.service; do
    if [[ -f "$ROOT_MOUNT/etc/systemd/system/$unit" ]]; then
      link="$wants/$unit"
      [[ -e "$link" ]] || ln -s "/etc/systemd/system/$unit" "$link"
      say "  已 enable $unit"
    fi
  done

  chmod +x "$ROOT_MOUNT/usr/local/sbin/ynh990-firstboot-tune.sh" 2>/dev/null || true
}

# ------------------------------------------------------------
# 2.5 扩容脚本探针（只读）：把镜像内 resize-rootfs.sh 的真实目标值打到日志
#     用途：确认 buildfnos.sh 的 sed 是否真的改到了值，刷机后不必盲猜
# ------------------------------------------------------------
partition_probe() {
  local f="$ROOT_MOUNT/usr/trim/bin/resize-rootfs.sh"
  say "🔍 扩容脚本探针"
  if [[ ! -f "$f" ]]; then
    warn "镜像内无 /usr/trim/bin/resize-rootfs.sh，首启不会自动扩容"
    return 0
  fi
  local n64
  n64=$(grep -c '64' "$f" 2>/dev/null || true)
  say "  resize-rootfs.sh 大小 $(wc -c < "$f") 字节，含 '64' 的行数: ${n64:-0}"
  local l
  while IFS= read -r l; do
    [[ -n "$l" ]] && say "    $l"
  done < <(grep -nE 'target_disk_size_gb=|target_partition_gb=|need_resize_to_full_disk|Not the last partition' "$f" 2>/dev/null || true)
  {
    echo "resize_probe=${STAMP}"
    grep -nE 'target_disk_size_gb=|target_partition_gb=' "$f" 2>/dev/null | sed 's/^/  /'
    echo "  lines_with_64=${n64:-0}"
  } >> "$ROOT_MOUNT/etc/ynh990-release"
  say "🔍 探针完成（结果已追加到 /etc/ynh990-release）"
}

# ------------------------------------------------------------
# 3. 镜像标识（刷机后可一眼确认这是哪个包）
# ------------------------------------------------------------
stamp_image() {
  {
    echo "YNH-990 fnOS Lite Image"
    echo "build_time=${STAMP}"
    echo "device=${DEVICE_LC}"
    echo "wifi_fix=${WIFI_FIX}"
    echo "sys_tune=${SYS_TUNE}"
  } > "$ROOT_MOUNT/etc/ynh990-release"
  say "🏷 已写入 /etc/ynh990-release"
}

[[ "$WIFI_FIX" == "1" ]] && wifi_fix
[[ "$SYS_TUNE" == "1" ]] && system_tune
stamp_image
partition_probe

say "✅ 定制层注入完成（备份目录: /root/${BACKUP_DIR_NAME}-${STAMP}）"
exit 0