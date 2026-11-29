#!/usr/bin/env bash
# ============================================================
# YNH-990 fnOS Lite 镜像收尾补齐（apply-polish.sh）
# 调用位置：buildfnos.sh 中 apply-overlay.sh 之后、umount 之前
# 只动 rootfs 内的固件与配置文件，不碰 boot / 内核 / 分区表
#
# 根治的四个小瑕疵：
#   P1 clm_blob 缺失      → brcmfmac43430b0-sdio*.clm_blob（补不上的话 2.4G 只剩 1-11 信道）
#   P2 /home/huang 不存在 → 预建用户家目录（uid/gid 与 /etc/passwd 对齐）
#   P3 mmcblk*boot* 告警  → udev 规则忽略 eMMC/SD 的 boot0/boot1/rpmb 硬件分区
#   P4 管制域未固化       → /etc/default/crda + cfg80211 ieee80211_regdom=CN
#
# 幂等：可重复执行；被覆盖的文件先备份到 /root/<备份目录>-<STAMP>-polish/
# ============================================================
set -uo pipefail

ROOT_MOUNT="${1:-}"
if [[ -z "$ROOT_MOUNT" || ! -d "$ROOT_MOUNT/etc" ]]; then
  echo "❌ 用法: apply-polish.sh <ROOT_MOUNT>"
  exit 1
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF="$HERE/../../build.conf"
[[ -f "$CONF" ]] && source "$CONF"

POLISH_FIX="${POLISH_FIX:-1}"
BACKUP_DIR_NAME="${BACKUP_DIR_NAME:-ynh990-lite-backup}"
STAMP="$(date +%Y%m%d-%H%M)"
BACKUP_DIR="$ROOT_MOUNT/root/${BACKUP_DIR_NAME}-${STAMP}-polish"
LOG="$ROOT_MOUNT/root/${BACKUP_DIR_NAME}-${STAMP}-polish.log"
mkdir -p "$BACKUP_DIR" 2>/dev/null || true

say()  { echo "$*" | tee -a "$LOG"; }
warn() { echo "⚠️  $*" | tee -a "$LOG"; }

backup_if_exists() {
  local rel="$1" src="$ROOT_MOUNT/$1"
  [[ -e "$src" || -L "$src" ]] || return 0
  mkdir -p "$BACKUP_DIR/$(dirname "$rel")" 2>/dev/null || true
  cp -a "$src" "$BACKUP_DIR/$rel" 2>/dev/null && say "  💾 备份 $rel"
}

# 固件目录解析：必须落在镜像内的真实目录
# （fnOS 是 usrmerge，/lib 是指向 /usr/lib 的绝对软链；直接 -d 判断会被宿主机的
#  /usr/lib/firmware 误导，导致误判"镜像里没有固件"甚至写坏宿主）
resolve_fwdir() {
  local p parent
  for p in "$ROOT_MOUNT/usr/lib/firmware" "$ROOT_MOUNT/lib/firmware"; do
    parent="${p%%/firmware}"
    if [[ -d "$p" ]] && [[ ! -L "$parent" ]]; then
      echo "$p"; return 0
    fi
  done
  echo "$ROOT_MOUNT/usr/lib/firmware"
}
FW_DIR="$(resolve_fwdir)"
FW_BRCM="$FW_DIR/brcm"

# ---------- P1: clm_blob 补齐 ----------
polish_clm_blob() {
  say "🔧 P1 clm_blob 补齐（AP6236 / BCM43430b0）"
  say "  ℹ️ 固件目录：$FW_BRCM"
  if [[ ! -d "$FW_BRCM" ]]; then
    warn "未找到 brcm 固件目录，跳过 P1"
    return 0
  fi

  local src="" c
  for c in brcmfmac43436-sdio.clm_blob \
           brcmfmac43430-sdio.clm_blob \
           brcmfmac43430b0-sdio.clm_blob; do
    if [[ -s "$FW_BRCM/$c" ]]; then src="$FW_BRCM/$c"; break; fi
  done
  if [[ -z "$src" ]]; then
    warn "镜像内没有可用的 clm_blob 源文件，跳过 P1（2.4G 可能仍限 1-11 信道）"
    warn "现有 43430b0 文件：$(ls "$FW_BRCM" 2>/dev/null | grep -c 43430b0) 个"
    return 0
  fi
  say "  ℹ️ clm_blob 源：$(basename "$src")（$(stat -c%s "$src") 字节）"

  local t
  for t in brcmfmac43430b0-sdio.clm_blob \
           "brcmfmac43430b0-sdio.rockchip,rk3399-rock-pi-4b.clm_blob" \
           "brcmfmac43430b0-sdio.radxa,rockpi4b.clm_blob"; do
    if [[ -s "$FW_BRCM/$t" ]]; then
      say "  ✅ 已存在 $t"
      continue
    fi
    if [[ -L "$FW_BRCM/$t" ]]; then rm -f "$FW_BRCM/$t"; fi
    if cp -f "$src" "$FW_BRCM/$t"; then
      chmod 644 "$FW_BRCM/$t" 2>/dev/null || true
      chown 0:0  "$FW_BRCM/$t" 2>/dev/null || true
      say "  ✅ 写入 $t"
    else
      warn "写入 $t 失败"
    fi
  done
}

# ---------- P2: 用户家目录预建 ----------
polish_home() {
  say "🔧 P2 用户家目录预建"
  local pw="$ROOT_MOUNT/etc/passwd"
  local uid=1000 gid=1001 home="/home/huang" line=""

  if [[ -f "$pw" ]]; then
    line="$(awk -F: '$1=="huang"{print; exit}' "$pw")"
  fi
  if [[ -n "$line" ]]; then
    uid="$(echo "$line" | cut -d: -f3)"
    gid="$(echo "$line" | cut -d: -f4)"
    home="$(echo "$line" | cut -d: -f6)"
  fi

  if [[ "$home" != /home/* ]]; then
    warn "/etc/passwd 中 huang 的家目录异常（$home），跳过 P2"
    return 0
  fi

  mkdir -p "$ROOT_MOUNT$home" || { warn "创建 $home 失败"; return 0; }
  chown "$uid:$gid" "$ROOT_MOUNT$home" 2>/dev/null || true
  chmod 700 "$ROOT_MOUNT$home" 2>/dev/null || true
  say "  ✅ $home 就绪（$uid:$gid / 700）"
}

# ---------- P3: mmcblk boot 分区告警抑制 ----------
polish_udev_bootparts() {
  say "🔧 P3 mmcblk boot 分区探测告警抑制"
  local d="$ROOT_MOUNT/etc/udev/rules.d"
  local f="$d/99-ynh990-ignore-mmc-bootparts.rules"
  mkdir -p "$d" || { warn "创建 udev/rules.d 失败"; return 0; }

  cat > "$f" <<'EOF'
# YNH-990: eMMC / SD 的 boot0/boot1/rpmb 是硬件分区，本身没有文件系统，
# 被当普通块设备探测时只会刷 "unknown partition table"、"failed to read boot sector"、
# "F2FS-fs ... Magic Mismatch" 之类的噪声日志。这里直接标记忽略。
SUBSYSTEM=="block", KERNEL=="mmcblk*boot*", ENV{SYSTEMD_IGNORE}="1", ENV{UDISKS_IGNORE}="1", ENV{ID_IGNORE}="1", OPTIONS+="link_priority=-100"
SUBSYSTEM=="block", KERNEL=="mmcblk*rpmb",  ENV{SYSTEMD_IGNORE}="1", ENV{UDISKS_IGNORE}="1", ENV{ID_IGNORE}="1"
EOF
  chmod 644 "$f" 2>/dev/null || true
  chown 0:0  "$f" 2>/dev/null || true
  say "  ✅ 写入 99-ynh990-ignore-mmc-bootparts.rules"
}

# ---------- P4: 无线管制域固化 ----------
polish_regdom() {
  say "🔧 P4 无线管制域固化 CN"
  local crda="$ROOT_MOUNT/etc/default/crda"
  mkdir -p "$ROOT_MOUNT/etc/default" 2>/dev/null || true
  if [[ -f "$crda" ]]; then
    backup_if_exists "etc/default/crda"
    sed -i '/^[[:space:]]*REGDOMAIN=/d' "$crda" 2>/dev/null || true
  fi
  echo 'REGDOMAIN=CN' >> "$crda"
  chmod 644 "$crda" 2>/dev/null || true
  say "  ✅ /etc/default/crda → REGDOMAIN=CN"

  local md="$ROOT_MOUNT/etc/modprobe.d/ynh990-regdom.conf"
  mkdir -p "$ROOT_MOUNT/etc/modprobe.d" 2>/dev/null || true
  cat > "$md" <<'EOF'
# YNH-990: 强制 CN 管制域，2.4G 才能用到 12/13 信道
# （不写这行时 cfg80211 走 world domain，只有 1-11 信道）
options cfg80211 ieee80211_regdom=CN
EOF
  chmod 644 "$md" 2>/dev/null || true
  chown 0:0  "$md" 2>/dev/null || true
  say "  ✅ /etc/modprobe.d/ynh990-regdom.conf"

  # regulatory.db 若是指向 /etc/alternatives 的软链而 alternatives 未建立，会变成断链，
  # 此时用镜像自带的 upstream 实体文件补上。
  local db="$FW_DIR/regulatory.db" up="$FW_DIR/regulatory.db-upstream"
  if [[ -s "$up" ]]; then
    if [[ ! -s "$db" ]]; then
      rm -f "$db"
      cp -f "$up" "$db" && chmod 644 "$db" 2>/dev/null || true
      chown 0:0 "$db" 2>/dev/null || true
      say "  ✅ regulatory.db 用 regulatory.db-upstream 实体文件补齐"
    else
      say "  ✅ regulatory.db 可用，保持不动"
    fi
  else
    warn "未找到 regulatory.db-upstream，跳过该步（crda 仍可兜底）"
  fi
}

if [[ "$POLISH_FIX" != "1" ]]; then
  echo "ℹ️  POLISH_FIX=0，跳过收尾补齐"
  exit 0
fi

say "==== YNH-990 收尾补齐开始（rootfs: $ROOT_MOUNT）===="
polish_clm_blob
polish_home
polish_udev_bootparts
polish_regdom
say "✅ 收尾补齐完成（备份: /root/$(basename "$BACKUP_DIR")）"
exit 0