# 蓝牙镜像级修复（AP6236 / BCM43430B0）与备份清单

本文对应镜像里的 `BT_FIX=1` 层。目的：刷完镜像，蓝牙**开箱可用**，不再登机手工补固件、改 DTB、装 bluez。

---

## 一、硬件与结论先行

| 项目 | 值 |
| --- | --- |
| 模组 | AP6236（Ampak），芯片 **BCM43430B0**（chip id 115） |
| 总线 | UART，设备树节点 `/serial@ff180000/bluetooth` → `serial0-0` → `hci0` |
| 驱动 | `hci_uart` + `btbcm` + bluez |
| 实机已验证状态 | `powered ssp br/edr le secure-conn`，可扫描到周边设备 |

修复必须**三层同时满足，缺一不通**：

1. **正确的 HCD 补丁固件**：`/usr/lib/firmware/brcm/BCM43430B0.hcd`，**46538 字节**，md5 `a59a27a46335037e67c3ff26765f8c04`；
2. **设备树字段**：`compatible = "brcm,bcm43438-bt"`、`max-speed = <0>`；
3. **bluez 用户态**：`bluetooth.service` 已 `enable` 且 `active`。

---

## 二、镜像里随包带入什么（构建期写入）

| 镜像内路径 | 来源 | 说明 |
| --- | --- | --- |
| `/usr/lib/firmware/brcm/BCM43430B0.hcd` | 仓库 `overlay/rootfs/usr/lib/firmware/brcm/BCM43430B0.hcd` | Armbian firmware master 版，46538 字节 |
| `/usr/lib/firmware/brcm/BCM43430B0.radxa,rockpi4b.hcd` | 构建期软链 | 板卡 `compatible` 别名，驱动按名字找固件时命中 |
| `/usr/lib/firmware/brcm/BCM43430B0.rockchip,rk3399-rock-pi-4b.hcd` | 构建期软链 | 同上 |
| `/usr/lib/firmware/brcm/BCM43430B0.radxa,rock-pi-4b.hcd` | 构建期软链 | 同上 |
| `/usr/lib/firmware/brcm/BCM43430B0.brcm,bcm43438-bt.hcd` | 构建期软链 | 按 DTB compatible 命名的兜底 |
| `/etc/ynh990-bluetooth.txt` | 构建期生成 | 注入清单（HCD 大小/md5、软链、bluez 状态） |
| `/usr/local/sbin/ynh990-bluetooth-provision.sh` + `/etc/systemd/system/ynh990-bluetooth-provision.service` | 构建期生成（仅当基础镜像无 bluez） | 首启联网补装 bluez 并拉起，装完自删单元 |
| `/root/<备份目录>-<时间戳>/BLUETOOTH-BACKUP-MANIFEST.txt` | 构建期生成 | 备份清单，见第四节 |

DTB 侧改动落在 boot 分区：`/dtb/rockchip/rk3399-rock-pi-4b.dtb` 的蓝牙节点，构建日志会打印
`✅ 蓝牙节点 compatible = brcm,bcm43438-bt`。

> 固件**必须随仓库分发**，不在构建期联网下载：CI 断网或上游换分支会让镜像静默退化（同 `docs/13 §13.6` 的 WiFi 结论）。
> HCD 体积仅 45 KB，入库成本可以忽略。

---

## 三、构建期做了什么（apply-overlay.sh 中 `bluetooth_fix`）

1. `bt_resolve_fwdir()`：只在镜像内找 `/usr/lib/firmware`，若该路径父级是软链（usrmerge）则改用 `/usr/lib/firmware` 真身，避免 `cp` 穿透到宿主机；
2. 备份已存在的同名 HCD，再从 overlay 写入 `BCM43430B0.hcd`，`stat` 比大小、`md5sum` 校验（不符只告警不中断，保证仍可出包）；
3. 铺 4 个板卡别名软链（相对软链，随目录移动不失效）；
4. `bt_bluez_provision()`：镜像自带 `bluetooth.service` 就 `enable`；没有则落首启补装单元；
5. 写 `/etc/ynh990-bluetooth.txt` 与备份清单；
6. 失败一律 `WARN` 不 `exit`，遵循"任一步失败不中断整包构建"的既有原则。

---

## 四、需要备份的文件清单（对照 WiFi 备份口径）

### 1. 刷机前（在现有系统上手工备份）

实机已经手工修过蓝牙的机器，刷回原版镜像前把这些先拷走，否则再调一遍很费时间：

| 备份对象 | 为什么 |
| --- | --- |
| `/usr/lib/firmware/brcm/BCM43430B0.hcd` 及 `*.hcd` 别名软链 | 唯一正确的 HCD，找错版本会白折腾一轮 |
| `/boot/dtb/rockchip/rk3399-rock-pi-4b.dtb` | 改过蓝牙节点的 DTB，刷机后被覆盖 |
| `/boot/extlinux/extlinux.conf` | `devicetree` / 串口基址的就地修正记录 |
| 整个 `/usr/lib/firmware/brcm/` | WiFi + 蓝牙固件全家，含 `brcmfmac43430b0-sdio*`、`clm_blob`、`nvram` |
| `/etc/bluetooth/main.conf` | 名称（`huangsfn`）、Class、Discoverable 等自定义项 |
| `/var/lib/bluetooth/` | 已配对设备与链路密钥，丢了要全部重新配对 |
| `/etc/modprobe.d/*.conf` | `ynh990-brcmfmac.conf` 等驱动参数 |
| `bluetoothctl show` / `btmgmt info` / `dmesg` 蓝牙段输出 | 作为"修好时长什么样"的基线，便于回退比对 |

建议命令（U 盘挂 `/vol2/1000/文件/` 之类的持久路径）：

```bash
STAMP=$(date +%Y%m%d_%H%M)
DST=/vol2/1000/文件/bt-backup-${STAMP}
mkdir -p "$DST/firmware-brcm" "$DST/dtb" "$DST/bluetooth-state"
cp -a /usr/lib/firmware/brcm/. "$DST/firmware-brcm/"
cp -a /boot/dtb/rockchip/rk3399-rock-pi-4b.dtb "$DST/dtb/"
cp -a /boot/extlinux/extlinux.conf "$DST/extlinux.conf"
cp -a /etc/bluetooth/main.conf "$DST/bluetooth-state/" 2>/dev/null
cp -a /var/lib/bluetooth "$DST/bluetooth-state/" 2>/dev/null
cp -a /etc/modprobe.d "$DST/modprobe.d" 2>/dev/null
{ btmgmt info; bluetoothctl show; dmesg | grep -iE 'bluetooth|hci|bcm'; } > "$DST/bluetooth-state/state.txt" 2>&1
md5sum "$DST"/firmware-brcm/*.hcd > "$DST/hcd-md5.txt"
```

### 2. 镜像内构建期自动备份

每次构建都会把这些先备份再覆盖，路径 `/root/<BACKUP_DIR_NAME>-<时间戳>/`：

- `usr/lib/firmware/brcm/BCM43430B0.hcd`（若基础镜像已有）
- 各别名 `.hcd`（若已存在）
- `etc/bluetooth/main.conf`（若需改动时）
- 同时生成 `BLUETOOTH-BACKUP-MANIFEST.txt`，逐条说明"该备份什么、为什么备份"

### 3. 不需要备份的

- `/sys/class/bluetooth/*`、`/proc/device-tree/*`：内核运行时视图，读即可，不是文件备份对象；
- `/var/lib/bluetooth` 在全新刷机后为空是正常的，配对信息按需从上面第 1 节恢复。

---

## 五、刷后验证（30 秒判活）

```bash
cat /etc/ynh990-bluetooth.txt                     # 注入清单
ls -l /lib/firmware/brcm | grep -i 43430          # HCD + 4 个别名软链
md5sum /lib/firmware/brcm/BCM43430B0.hcd          # a59a27a46335037e67c3ff26765f8c04
systemctl is-enabled bluetooth; systemctl is-active bluetooth   # enabled / active
btmgmt info                                       # powered ssp br/edr le secure-conn
bluetoothctl --timeout 8 scan on                  # 能列出周边设备即通
dmesg | grep -iE 'bcm|hci' | tail -20             # 应见 BCM43436 26MHz Class 1.5 Ampak AP6236
```

---

## 六、已知坑（都踩过）

| 坑 | 现象 | 结论 |
| --- | --- | --- |
| HCD 用了 RPi-Distro/Debian 版（44376 字节） | `Frame reassembly failed`、反复 tx timeout，`build` 停在早期版本 | 必须 Armbian firmware master 版 46538 字节 |
| DTB `compatible` 还是 `brcm,bcm4345c5` | `hci0` 不注册 | 改 `brcm,bcm43438-bt` |
| `max-speed` 保留原值（`0x16e360`） | 握手超时、控制器初始化失败 | 置 `<0>`，走模组默认速率 |
| `fdtget` 把节点写成 `/soc/serial@ff180000/bluetooth` | `FDT_ERR_NOTFOUND` | 正确是 `/serial@ff180000/bluetooth` |
| 用 `/sys/class/bluetooth/hci0/address` 判活 | 文件不存在，误判"蓝牙没起来" | 本内核无此文件，用 `btmgmt info` / `bluetoothctl show` |
| 把 LPO 频率当根因 | 实测 `32768Hz` 正常 | 伪线索，别在这上面耗时间 |
| UART `fe/brk` 计数上涨当故障 | 是累计值 | 不能作增量判据 |
| 构建期从网络拉 HCD | CI 断网后镜像静默退化 | 固件入库随包分发 |

---

## 七、与 WiFi 层的关系

两层互不依赖，可单独开关（`WIFI_FIX` / `BT_FIX`）。共用同一挂载窗口与备份目录，
固件同放 `/usr/lib/firmware/brcm/`，因此排查时先看这个目录是否被 usrmerge 软链带偏（见 `docs/13 §13.6`）。