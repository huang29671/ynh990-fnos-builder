#!/bin/bash
# ============================================================
# YNH-990 飞牛 fnOS 定制镜像打包脚本
#   基础镜像：ophub/fnnas (arm64)
#   目标板卡：YNH-990（RK3399 商显板，与 Rock Pi 4B 生态兼容）
#   定制层：仅 AP6236 WiFi 修复（开关集中在 build.conf；系统优化层已于 2026-11-29 移除）
# 用法：
#   DEVICE=ynh-990 [ROOT_SIZE=48] ./buildfnos.sh
# 需要 sudo 权限（dd / mount / losetup）
# ============================================================

set -euo pipefail

DEVICE="${DEVICE:-ynh-990}"
DEVICE_LC=$(printf '%s' "$DEVICE" | tr '[:upper:]' '[:lower:]')

echo "========================================"
echo " YNH-990 fnOS 定制镜像打包脚本"
echo " 设备: $DEVICE"
echo "========================================"
echo

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMG_DIR="fnnas-arm64"
OUT_DIR="$(pwd)/out"
UBOOT_PATH="$SCRIPT_DIR/uboot/$DEVICE_LC"

ROOT_SIZE="${ROOT_SIZE:-48}"   # GiB

ROOT_MOUNT="/mnt/ynh990_root"
BOOT_MOUNT="/mnt/ynh990_boot"

# ==================== 定制开关 ====================
if [[ -f "$SCRIPT_DIR/build.conf" ]]; then
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/build.conf"
  echo "✅ 已加载 build.conf"
fi
WIFI_FIX="${WIFI_FIX:-1}"
IMAGE_SUFFIX="${IMAGE_SUFFIX:-lite}"
BACKUP_DIR_NAME="${BACKUP_DIR_NAME:-ynh990-lite-backup}"
echo "   开关: WIFI_FIX=$WIFI_FIX 后缀=$IMAGE_SUFFIX ROOT_SIZE=${ROOT_SIZE}G"
echo

mkdir -p "$OUT_DIR" || { echo "❌ 创建输出目录失败"; exit 1; }

# ==================== 设备目录校验 ====================
if [[ ! -d "$UBOOT_PATH" ]]; then
  echo "❌ 未找到设备目录: $UBOOT_PATH"
  echo "   本仓库只维护 $DEVICE 一个目标板卡，请确认目录名与 DEVICE 一致"
  exit 1
fi
echo "✅ 使用设备目录: ${UBOOT_PATH#$SCRIPT_DIR/}"

ORIGINAL_IMG=$(find "$IMG_DIR" -maxdepth 1 -name "*.img" 2>/dev/null | head -n 1)
[[ -n "$ORIGINAL_IMG" ]] || { echo "❌ 未找到原始 .img 镜像（请先解压基础镜像到 $IMG_DIR/）"; exit 1; }
echo "✅ 找到原始镜像: $ORIGINAL_IMG"

TIMESTAMP=$(date +%Y%m%d)
SUFFIX_PART=""
[[ -n "$IMAGE_SUFFIX" ]] && SUFFIX_PART="_${IMAGE_SUFFIX}"
MODIFIED_IMG="$OUT_DIR/${DEVICE_LC}_${TIMESTAMP}${SUFFIX_PART}.img"

echo "📋 创建镜像副本: $MODIFIED_IMG"
cp "$ORIGINAL_IMG" "$MODIFIED_IMG" || { echo "❌ 复制镜像失败"; exit 1; }

echo
echo "1️⃣ 校验启动文件（Group B / RK3399 固定格式）"
shopt -s nullglob

for f in idbloader.bin uboot.img trust.bin; do
  [[ -f "$UBOOT_PATH/$f" ]] || { echo "❌ 缺少 $UBOOT_PATH/$f"; exit 1; }
  [[ -s "$UBOOT_PATH/$f" ]] || { echo "❌ $f 为空文件（下载不完整？）"; exit 1; }
done

DTB_FILES=("$UBOOT_PATH"/*.dtb)
if [[ ${#DTB_FILES[@]} -eq 0 ]]; then
  echo "❌ 未在 $UBOOT_PATH 中找到 DTB 文件"
  exit 1
fi

# 说明：YNH-990 板载 PMIC 初始化依赖 RK3399 Group B 三件套，
#      Group A（idbloader.img + u-boot.itb）在本板卡会导致上电失败与 WiFi 供电异常，
#      故本仓库只提供 Group B，不提供 BOOT_GROUP 切换参数。
echo "✅ 启动文件齐全（idbloader.bin / uboot.img / trust.bin + $(basename "${DTB_FILES[0]}")）"

echo
echo "2️⃣ 注入 Rockchip Bootloader"
sudo dd if="$UBOOT_PATH/idbloader.bin" of="$MODIFIED_IMG" bs=512 seek=64    conv=notrunc,fsync status=none || { echo "❌ 写入 idbloader.bin 失败"; exit 1; }
sudo dd if="$UBOOT_PATH/uboot.img"     of="$MODIFIED_IMG" bs=512 seek=16384 conv=notrunc,fsync status=none || { echo "❌ 写入 uboot.img 失败"; exit 1; }
sudo dd if="$UBOOT_PATH/trust.bin"     of="$MODIFIED_IMG" bs=512 seek=24576 conv=notrunc,fsync status=none || { echo "❌ 写入 trust.bin 失败"; exit 1; }
sync
echo "✅ Bootloader 注入完成"

echo
echo "3️⃣ 挂载镜像并替换引导配置"

sudo mkdir -p "$BOOT_MOUNT" "$ROOT_MOUNT" || { echo "❌ 创建挂载目录失败"; exit 1; }

cleanup() {
  sudo umount "$BOOT_MOUNT" 2>/dev/null || true
  sudo umount "$ROOT_MOUNT" 2>/dev/null || true
  [[ -n "${LOOP_DEVICE:-}" ]] && sudo losetup -d "$LOOP_DEVICE" 2>/dev/null || true
}
trap cleanup EXIT

LOOP_DEVICE=$(sudo losetup -fP --show "$MODIFIED_IMG") || { echo "❌ losetup 失败"; exit 1; }
echo "🔗 Loop 设备: $LOOP_DEVICE"
sleep 2

BOOT_PART="${LOOP_DEVICE}p1"
[[ -e "$BOOT_PART" ]] || BOOT_PART="${LOOP_DEVICE}1"
[[ -e "$BOOT_PART" ]] || { echo "❌ boot 分区不存在"; exit 1; }

# 官方镜像的分区常带“脏位”（未正常卸载），直接写会报 "Structure needs cleaning"，
# 挂载前先按文件系统类型跑一次 fsck 清理；类型未知时两个 fsck 各自会拒绝不匹配的分区，安全
fix_partition_fs() {
  local part="$1" fs
  fs=$(sudo blkid -o value -s TYPE "$part" 2>/dev/null || true)
  echo "🧹 清理分区 $part（文件系统: ${fs:-未知}）"
  case "$fs" in
    vfat|fat|msdos) sudo fsck.vfat -a -w "$part" || true ;;
    ext2|ext3|ext4) sudo e2fsck -fy "$part" || true ;;
    *)
      sudo e2fsck -fy "$part" || true
      sudo fsck.vfat -a -w "$part" || true
      ;;
  esac
}
fix_partition_fs "$BOOT_PART"
sudo mount -o rw "$BOOT_PART" "$BOOT_MOUNT" || { echo "❌ 挂载 boot 分区失败"; exit 1; }

# 仅就地修正引导参数：devicetree 指向本板卡 DTB，串口地址换 RK3399 的 uart2(0xff1a0000)
# kernel / root= / console 等行保持基础镜像原值，不再整份覆盖 extlinux.conf
EXTLINUX_CONF_PATH="$BOOT_MOUNT/extlinux/extlinux.conf"
if [[ -f "$EXTLINUX_CONF_PATH" ]]; then
  echo "✏️  修正 extlinux.conf: devicetree -> /dtb/rockchip/rk3399-rock-pi-4b.dtb"
  sudo cp -f "$EXTLINUX_CONF_PATH" "$EXTLINUX_CONF_PATH.bak-ynh990" 2>/dev/null || true
  sudo sed -i -E 's#^([[:space:]]*)(fdt|devicetree)([[:space:]]+).*#\1\2\3/dtb/rockchip/rk3399-rock-pi-4b.dtb#' "$EXTLINUX_CONF_PATH"
  if ! sudo grep -qE '^[[:space:]]*(fdt|devicetree)[[:space:]]' "$EXTLINUX_CONF_PATH"; then
    echo "   ⚠️  原文无 devicetree 行，在 kernel 行前插入"
    sudo sed -i -E 's#^([[:space:]]*)kernel([[:space:]]+)#\1fdt /dtb/rockchip/rk3399-rock-pi-4b.dtb\n\1kernel\2#' "$EXTLINUX_CONF_PATH"
  fi
  sudo sed -i -E 's#0xfe660000#0xff1a0000#g' "$EXTLINUX_CONF_PATH"
  sudo sed -i -E 's#console=ttyS0#console=ttyS2,1500000#g' "$EXTLINUX_CONF_PATH"
  echo "   修正后 extlinux.conf:"
  sudo sed -n '1,40p' "$EXTLINUX_CONF_PATH" | sed 's/^/     /'
else
  echo "⚠️  boot 分区无 extlinux/extlinux.conf，跳过引导参数修正"
fi

# 强制覆盖 DTB：飞牛原版自带的 RK3399 DTB 与 YNH-990 板卡不匹配，会导致 WiFi 与网口异常
DTB_TARGET_DIR="$BOOT_MOUNT/dtb/rockchip"
sudo mkdir -p "$DTB_TARGET_DIR"
for dtb_file in "${DTB_FILES[@]}"; do
  dtb_filename=$(basename "$dtb_file")
  echo "✏️ 强制覆盖 DTB: $dtb_filename"
  sudo cp "$dtb_file" "$DTB_TARGET_DIR/$dtb_filename" || { echo "❌ 复制 $dtb_filename 失败"; exit 1; }
  # 蓝牙前置校验：板载 AP6236 = BCM43430B0，蓝牙节点 compatible 必须是 brcm,bcm43438-bt，
  # 且 max-speed 必须为 0（否则 1500000 波特率会让 HCD 下载 patch 超时）
  if sudo grep -aq 'brcm,bcm43438-bt' "$DTB_TARGET_DIR/$dtb_filename"; then
    echo "   ✅ 蓝牙节点 compatible = brcm,bcm43438-bt"
  else
    echo "   ⚠️ DTB 内未找到 brcm,bcm43438-bt，蓝牙很可能不可用"
  fi
done

sudo umount "$BOOT_MOUNT" || { echo "❌ 卸载 boot 分区失败"; exit 1; }

ROOT_PART="${LOOP_DEVICE}p2"
[[ -e "$ROOT_PART" ]] || ROOT_PART="${LOOP_DEVICE}2"
[[ -e "$ROOT_PART" ]] || { echo "❌ root 分区不存在"; exit 1; }

sudo mount -o rw "$ROOT_PART" "$ROOT_MOUNT" || {
  echo "🧹 root 分区挂载失败，fsck 后重试"
  fix_partition_fs "$ROOT_PART"
  sudo mount -o rw "$ROOT_PART" "$ROOT_MOUNT" || { echo "❌ 挂载 root 分区失败"; exit 1; }
}

RESIZE_ROOTFS_PATH="$ROOT_MOUNT/usr/trim/bin/resize-rootfs.sh"
if [[ -f "$RESIZE_ROOTFS_PATH" ]]; then
  echo "✏️ 修改 resize-rootfs.sh (目标大小: ${ROOT_SIZE}GiB)"
  # 只替换第一处独立出现的 64（原始大小），避免误伤其它含 64 的数值（如 65536）
  sudo sed -i -E "0,/\b64\b/s/\b64\b/${ROOT_SIZE}/" "$RESIZE_ROOTFS_PATH" || { echo "❌ 修改 resize-rootfs.sh 失败"; exit 1; }
else
  echo "⚠️ 未找到 resize-rootfs.sh，rootfs 保持原大小"
fi

echo
echo "4️⃣ 定制层注入（WiFi 修复 + 蓝牙修复 + 板卡 DTB）"
if [[ -f "$SCRIPT_DIR/overlay/scripts/apply-overlay.sh" ]]; then
  # 备份目录名通过环境变量下发，脚本内不再写死
  if sudo -E BACKUP_DIR_NAME="$BACKUP_DIR_NAME" WIFI_FIX="${WIFI_FIX:-1}" BT_FIX="${BT_FIX:-1}" \
       bash "$SCRIPT_DIR/overlay/scripts/apply-overlay.sh" "$ROOT_MOUNT" "$DEVICE"; then
    echo "✅ 定制层注入成功"
  else
    echo "⚠️ 定制层注入失败，继续生成基础包（请查看上面日志）"
  fi
else
  echo "⚠️ 未找到 overlay/scripts/apply-overlay.sh，跳过定制层"
fi

echo
echo "5️⃣ 收尾补齐（clm_blob / 家目录 / boot 分区告警 / 管制域）"
if [[ -f "$SCRIPT_DIR/overlay/scripts/apply-polish.sh" ]]; then
  if sudo -E POLISH_FIX="${POLISH_FIX:-1}" BACKUP_DIR_NAME="$BACKUP_DIR_NAME" \
       bash "$SCRIPT_DIR/overlay/scripts/apply-polish.sh" "$ROOT_MOUNT"; then
    echo "✅ 收尾补齐成功"
  else
    echo "⚠️ 收尾补齐失败，继续生成基础包（请查看上面日志）"
  fi
else
  echo "⚠️ 未找到 overlay/scripts/apply-polish.sh，跳过收尾补齐"
fi

sudo umount "$ROOT_MOUNT" || { echo "❌ 卸载 root 分区失败"; exit 1; }

cleanup
echo "✅ 分区处理完成"

echo
echo "========================================"
echo "🎉 处理完成"
echo "📦 设备: $DEVICE"
echo "📦 镜像文件: $(basename "$MODIFIED_IMG")"
echo "🧩 定制: WiFi=$WIFI_FIX 蓝牙=${BT_FIX:-1}"
echo "========================================"
exit 0