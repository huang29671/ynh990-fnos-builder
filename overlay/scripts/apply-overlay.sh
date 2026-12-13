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
WIFI_FW_REPO="${WIFI_FW_REPO:-armbian/firmware}"
WIFI_FW_BRANCH="${WIFI_FW_BRANCH:-master}"
WIFI_FW_BIN="${WIFI_FW_BIN:-brcmfmac43430b0-sdio.bin}"
WIFI_FW_TXT="${WIFI_FW_TXT:-brcmfmac43430b0-sdio.txt}"
BACKUP_DIR_NAME="${BACKUP_DIR_NAME:-ynh990-lite-backup}"
BT_FIX="${BT_FIX:-1}"
BT_HCD_NAME="${BT_HCD_NAME:-BCM43430B0.hcd}"
BT_HCD_MD5="${BT_HCD_MD5:-a59a27a46335037e67c3ff26765f8c04}"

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
# 1.5 蓝牙修复：AP6236(BCM43430B0) HCD 补丁 + 板卡别名软链 + bluez 拉起
#     实机定案（2026-12-13）：正确 HCD、DTB 蓝牙节点、bluez 用户态，三层缺一不通
#     固件随仓库分发（overlay/rootfs/usr/lib/firmware/brcm/BCM43430B0.hcd），
#     不在构建期联网下载——CI 断网时联网方案会静默退化
# ------------------------------------------------------------
bt_resolve_fwdir() {
  local p parent
  for p in "$ROOT_MOUNT/usr/lib/firmware" "$ROOT_MOUNT/lib/firmware"; do
    parent="${p%%/firmware}"
    if [[ -d "$p" ]] && [[ ! -L "$parent" ]]; then
      echo "$p"; return 0
    fi
  done
  echo "$ROOT_MOUNT/usr/lib/firmware"
}

bt_bluez_provision() {
  local unit_usr="$ROOT_MOUNT/usr/lib/systemd/system/bluetooth.service"
  local unit_lib="$ROOT_MOUNT/lib/systemd/system/bluetooth.service"
  local have_unit=0 daemon=0 d
  [[ -f "$unit_usr" || -f "$unit_lib" ]] && have_unit=1
  for d in "$ROOT_MOUNT/usr/lib/bluetooth/bluetoothd" \
           "$ROOT_MOUNT/usr/sbin/bluetoothd" \
           "$ROOT_MOUNT/usr/libexec/bluetooth/bluetoothd"; do
    [[ -f "$d" ]] && daemon=1
  done
  say "  探测 bluez: bluetooth.service=${have_unit} bluetoothd=${daemon}"

  if [[ $have_unit -eq 1 ]]; then
    local wants="$ROOT_MOUNT/etc/systemd/system/multi-user.target.wants"
    local real="/usr/lib/systemd/system/bluetooth.service"
    [[ -f "$unit_usr" ]] || real="/lib/systemd/system/bluetooth.service"
    mkdir -p "$wants"
    ln -sfn "$real" "$wants/bluetooth.service"
    say "  ✅ 已 enable bluetooth.service（-> $real）"
    echo "bluez_service=enabled" >> "$BT_STAMP_TMP"
    return 0
  fi

  # 镜像没带 bluez：落一个只跑一次的首启补装单元（失败不影响开机）
  warn "镜像内没有 bluez，落首启补装单元（联网后自动安装）"
  local sd="$ROOT_MOUNT/etc/systemd/system"
  mkdir -p "$sd" "$ROOT_MOUNT/usr/local/sbin"
  cat > "$ROOT_MOUNT/usr/local/sbin/ynh990-bluetooth-provision.sh" <<'PROV'
#!/bin/bash
# YNH-990 蓝牙 bluez 首启补装（只跑一次；镜像里没带 bluez 时由 systemd 触发）
LOG=/var/log/ynh990-bluetooth-provision.log
MARK=/etc/ynh990-bluetooth-provisioned
[[ -f "$MARK" ]] && exit 0
echo "== $(date '+%F %T') 开始补装 bluez ==" >> "$LOG"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >> "$LOG" 2>&1
apt-get install -y -qq --no-install-recommends bluez >> "$LOG" 2>&1
if [[ -f /lib/systemd/system/bluetooth.service || -f /usr/lib/systemd/system/bluetooth.service ]]; then
  systemctl enable bluetooth >> "$LOG" 2>&1
  systemctl start  bluetooth >> "$LOG" 2>&1
  echo "== $(date '+%F %T') bluez 安装完成 ==" >> "$LOG"
  touch "$MARK"
else
  echo "== $(date '+%F %T') 安装失败，保留单元待下次开机重试 ==" >> "$LOG"
fi
exit 0
PROV
  chmod 755 "$ROOT_MOUNT/usr/local/sbin/ynh990-bluetooth-provision.sh"

  cat > "$sd/ynh990-bluetooth-provision.service" <<'UNIT'
[Unit]
Description=YNH-990 bluetooth bluez first-boot provision
ConditionPathExists=!/etc/ynh990-bluetooth-provisioned
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/ynh990-bluetooth-provision.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT
  chmod 644 "$sd/ynh990-bluetooth-provision.service"
  ln -sfn "/etc/systemd/system/ynh990-bluetooth-provision.service" \
          "$ROOT_MOUNT/etc/systemd/system/multi-user.target.wants/ynh990-bluetooth-provision.service"
  say "  ✅ 首启补装单元已 enable（日志 /var/log/ynh990-bluetooth-provision.log）"
  echo "bluez_service=firstboot-provision" >> "$BT_STAMP_TMP"
}

bluetooth_fix() {
  if [[ "$DEVICE_LC" != "ynh-990" ]]; then
    say "ℹ️ 当前设备 $DEVICE_LC 非 ynh-990，跳过蓝牙修复"
    return 0
  fi

  say "🔵 蓝牙修复开始（AP6236 / BCM43430B0）"
  local fw brcm
  fw="$(bt_resolve_fwdir)"
  brcm="$fw/brcm"
  mkdir -p "$brcm" || { warn "创建 $brcm 失败"; return 0; }
  say "  固件目录: $brcm"

  BT_STAMP_TMP=$(mktemp)
  echo "# ynh990-lite bluetooth injection ${STAMP}" >> "$BT_STAMP_TMP"
  echo "device=${DEVICE_LC}"      >> "$BT_STAMP_TMP"
  echo "chip=BCM43430B0"          >> "$BT_STAMP_TMP"

  # (1) HCD 补丁固件
  local src="$OVERLAY_SRC/usr/lib/firmware/brcm/${BT_HCD_NAME}"
  local tgt="$brcm/${BT_HCD_NAME}"
  if [[ -s "$src" ]]; then
    local ssize ssum
    ssize=$(stat -c%s "$src" 2>/dev/null || echo 0)
    ssum=$(md5sum "$src" 2>/dev/null | cut -d' ' -f1)
    say "  ℹ️ 源 HCD: ${BT_HCD_NAME} ${ssize} 字节 md5=${ssum}"
    if [[ -L "$tgt" ]]; then rm -f "$tgt"; fi
    backup_if_exists "$tgt"
    if cp -f "$src" "$tgt"; then
      chmod 644 "$tgt" 2>/dev/null || true
      chown 0:0  "$tgt" 2>/dev/null || true
      local got
      got=$(md5sum "$tgt" 2>/dev/null | cut -d' ' -f1)
      if [[ "$got" == "$BT_HCD_MD5" ]]; then
        say "  ✅ 写入 ${BT_HCD_NAME}（md5 校验通过）"
      else
        warn "写入 ${BT_HCD_NAME} 后 md5 不符（期望 $BT_HCD_MD5，实际 ${got:-空}）"
      fi
      echo "hcd=/usr/lib/firmware/brcm/${BT_HCD_NAME}" >> "$BT_STAMP_TMP"
      echo "hcd_md5=${got:-unknown}"                 >> "$BT_STAMP_TMP"
      echo "hcd_size=${ssize}"                       >> "$BT_STAMP_TMP"
    else
      warn "复制 ${BT_HCD_NAME} 失败"
    fi
  else
    warn "overlay 内缺 ${BT_HCD_NAME}，跳过蓝牙固件写入（蓝牙不会工作）"
  fi

  # (2) 板卡别名软链：hci_bcm 按 <芯片名>.<compatible>.hcd 查找
  local alias
  for alias in "BCM43430B0.radxa,rockpi4b.hcd" \
               "BCM43430B0.rockchip,rk3399-rock-pi-4b.hcd" \
               "BCM43430B0.radxa,rock-pi-4b.hcd" \
               "BCM43430B0.brcm,bcm43438-bt.hcd"; do
    ( cd "$brcm" && ln -sfn "$(basename "$tgt")" "$alias" ) && say "  ✅ 软链 $alias"
  done

  # (3) bluez 用户态
  bt_bluez_provision

  # (4) 常见误用固件提示：RPi/Debian 版 44376 字节会 0xfc18 tx timeout
  local bad="$brcm/BCM4345C5.hcd"
  if [[ -e "$bad" ]]; then
    say "  ℹ️ 镜像内另有 BCM4345C5.hcd（$(stat -c%s "$bad" 2>/dev/null || echo ?) 字节），本卡不要用"
  fi

  # (5) 固化清单
  echo "dtb=/boot/dtb/rockchip/rk3399-rock-pi-4b.dtb"   >> "$BT_STAMP_TMP"
  echo "dtb_compatible=brcm,bcm43438-bt"                >> "$BT_STAMP_TMP"
  echo "dtb_max_speed=0"                                >> "$BT_STAMP_TMP"
  echo "backup_dir=/root/${BACKUP_DIR_NAME}-${STAMP}"   >> "$BT_STAMP_TMP"
  {
    echo "YNH-990 蓝牙相关建议备份文件（改机前在实机上跑一遍）"
    echo "  /boot/dtb/rockchip/rk3399-rock-pi-4b.dtb        （设备树，改 compatible / max-speed 前必备份）"
    echo "  /boot/fnEnv.txt 与 /boot/extlinux/extlinux.conf  （确认 fdtfile 指向哪份 dtb）"
    echo "  /usr/lib/firmware/brcm/                         （整个 brcm 目录，含 BCM43430B0.hcd / BCM4345C5.hcd）"
    echo "  /var/lib/bluetooth/                             （配对信息，重装 bluez 会丢配对）"
    echo "  /etc/bluetooth/main.conf                        （本机名、AutoEnable 等）"
    echo "  systemctl status bluetooth / btmgmt info / dmesg | grep -iE 'Bluetooth|hci'  （取证快照）"
  } >> "$BT_STAMP_TMP"

  cp -f "$BT_STAMP_TMP" "$ROOT_MOUNT/etc/ynh990-bluetooth.txt" 2>/dev/null \
    && chmod 644 "$ROOT_MOUNT/etc/ynh990-bluetooth.txt" \
    && say "  🏷 已写入 /etc/ynh990-bluetooth.txt"
  cp -f "$BT_STAMP_TMP" "$BACKUP_DIR/BLUETOOTH-BACKUP-MANIFEST.txt" 2>/dev/null || true
  rm -f "$BT_STAMP_TMP"
  say "🔵 蓝牙修复写入完成"
}

# ------------------------------------------------------------
# 2. 覆盖层写入：仅 WiFi 相关文件（modprobe 配置 + 省电关闭单元）
# ------------------------------------------------------------
overlay_copy() {
  if [[ ! -d "$OVERLAY_SRC" ]]; then
    warn "overlay/rootfs 不存在，跳过"
    return 0
  fi
  say "📦 写入 overlay/rootfs（WiFi + 蓝牙固件）"
  local f rel tgt top
  while IFS= read -r f; do
    rel="${f#"$OVERLAY_SRC"/}"
    # fnOS 是 usrmerge：/lib /bin /sbin 是指向 /usr 的绝对软链。
    # 直接 cp 到 $ROOT_MOUNT/lib/... 会沿软链穿透，写到构建机宿主 /usr/lib，
    # 镜像里反而没有这个文件。这里统一映射到 usr/ 前缀，落进镜像真实目录。
    top="${rel%%/*}"
    if [[ ( "$top" == "lib" || "$top" == "bin" || "$top" == "sbin" ) && -L "$ROOT_MOUNT/$top" ]]; then
      rel="usr/$rel"
      say "  ↪ usrmerge 重定向 -> /$rel"
    fi
    tgt="$ROOT_MOUNT/$rel"
    backup_if_exists "$tgt"
    mkdir -p "$(dirname "$tgt")"
    cp -a "$f" "$tgt" && say "  写入 /$rel"
  done < <(find "$OVERLAY_SRC" -type f)

  local wants="$ROOT_MOUNT/etc/systemd/system/multi-user.target.wants"
  mkdir -p "$wants"
  local unit link
  for unit in ynh990-wifi-powersave-off.service; do
    if [[ -f "$ROOT_MOUNT/etc/systemd/system/$unit" ]]; then
      link="$wants/$unit"
      [[ -e "$link" ]] || ln -s "/etc/systemd/system/$unit" "$link"
      say "  已 enable $unit"
    fi
  done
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
    echo "bt_fix=${BT_FIX}"
  } > "$ROOT_MOUNT/etc/ynh990-release"
  say "🏷 已写入 /etc/ynh990-release"
}

[[ "$WIFI_FIX" == "1" ]] && wifi_fix
# overlay/rootfs 现在同时含 WiFi 固件与蓝牙 HCD，任一层开启都要铺
if [[ "$WIFI_FIX" == "1" || "$BT_FIX" == "1" ]]; then
  overlay_copy
fi
[[ "$BT_FIX" == "1" ]] && bluetooth_fix
stamp_image

say "✅ 定制层注入完成（备份目录: /root/${BACKUP_DIR_NAME}-${STAMP}）"
exit 0