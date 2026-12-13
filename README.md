# YNH-990 fnOS 定制镜像构建器

面向 **YNH-990（RK3399 商显板）** 的飞牛 fnOS 定制镜像一键构建仓库。
以 [ophub/fnnas](https://github.com/ophub/fnnas) 官方 arm64 基础镜像为底，注入板卡专用 U-Boot / DTB 引导三件套，
并叠加 **AP6236 WiFi 修复** 与 **AP6236 蓝牙修复** 两层定制（其余保持基础镜像原样，与上游项目一致），最终产出可直接刷写的 `ynh-990_<日期>_lite.img.xz`。
刷完即 WiFi、蓝牙都可用，不必再登机手工补固件。

> 本仓库只服务一块板子：YNH-990。不追求通用性，也不保留其它设备的适配目录。

---

## 一、板卡实况

| 项目 | 参数 |
| --- | --- |
| 板卡型号 | YNH-990（音诺恒商显控制板） |
| SoC | RK3399（双核 A72 + 四核 A53） |
| 内核设备树 | 与 Rock Pi 4B 生态兼容（沿用其 DTB） |
| 无线模组 | AP6236（BCM43430b0，SDIO 2.4G） |
| 存储 | eMMC + TF 卡（无 SPI / M.2 / SATA） |
| 内存 | 约 3.85 GiB |
| 散热 | 无风扇被动贴片散热 |

---

## 二、镜像里做了什么

### 1. 引导层（boot 分区）

- **引导文件**：采用 RK3399 **Group B** 三件套 `idbloader.bin` / `uboot.img` / `trust.bin`，按扇区偏移写入镜像。
  - 偏移：idbloader `seek=64`、uboot `seek=16384`、trust `seek=24576`（单位 512B）。
  - Group A（`idbloader.img` + `u-boot.itb`）在本板卡会导致 PMIC 初始化异常与 WiFi 供电失效，故**只提供 Group B**，脚本也不提供切换开关。
- **`extlinux/extlinux.conf` 就地修正**：仓库不再提供整份配置文件，只对镜像自带的那份做两处改动——`devicetree` 指向 `/dtb/rockchip/rk3399-rock-pi-4b.dtb`、`earlycon` 串口基址 `0xfe660000` 改为 RK3399 的 `0xff1a0000`；`kernel` / `root=` / `console` 等行一律保持基础镜像原值（避免换内核版本线后写死路径导致不开机）。
- **DTB 强制覆盖**：`/dtb/rockchip/rk3399-rock-pi-4b.dtb`。飞牛原版自带的 RK3399 DTB 与 YNH-990 板卡不匹配，不覆盖会出现 WiFi 起不来、网口异常。

### 2. 无线修复层（`WIFI_FIX=1`）

AP6236 的固件与 NVRAM 在飞牛原版镜像中缺失或命名不匹配，驱动会加载失败。构建时：

- 从 `armbian/firmware` 下载 `brcmfmac43430b0-sdio.bin` / `.txt`（jsdelivr 优先，raw 兜底）；
- 按设备树 `compatible` 名铺放板卡专用文件（`brcmfmac43430b0-sdio.<compatible>.bin/.txt`），
  覆盖 `radxa,rockpi4b`、`rockchip,rk3399-rock-pi-4b`、`radxa,rock-pi-4b` 三种命名；
- 补齐通用名兜底 `brcmfmac43430b0-sdio.bin` 与 `brcmfmac43430-sdio.bin`（已存在则保留原文件）；
- 写入 `/etc/modprobe.d/ynh990-brcmfmac.conf`：`roamoff=1 feature_disable=0x82000`（关驱动侧漫游与商显板不需要的特性，避免单 AP 环境反复扫描掉线）；
- 注入清单固化为 `/etc/ynh990-wifi.txt`，刷机后可逐项核对。

### 3. 蓝牙修复层（`BT_FIX=1`）

板载 AP6236 = **BCM43430B0**，飞牛原版镜像里既没有正确的 HCD 补丁固件，设备树蓝牙节点也对不上，`hci0` 起不来。镜像级修复必须**三层同时满足，缺一不通**：

| 层 | 镜像里做了什么 |
| --- | --- |
| 固件 | 仓库内置 `BCM43430B0.hcd`（46538 字节，md5 `a59a27a46335037e67c3ff26765f8c04`，来源 Armbian firmware master），构建期写入 `/usr/lib/firmware/brcm/`，并铺板卡别名软链 `BCM43430B0.radxa,rockpi4b.hcd` 等 4 个名字 |
| 设备树 | `rk3399-rock-pi-4b.dtb` 的 `/serial@ff180000/bluetooth` 节点：`compatible="brcm,bcm43438-bt"`、`max-speed=<0>`（未改会握手超时） |
| 用户态 | 基础镜像若自带 `bluetooth.service` 直接 `enable`；若缺 bluez，则落 `ynh990-bluetooth-provision.service` 首启联网补装并拉起 |

- HCD 大小是硬指标：RPi-Distro / Debian 那版 **44376 字节**刷进去只会 `Frame reassembly failed` 然后 tx timeout，必须用 46538 字节那版；
- 注入清单固化为 `/etc/ynh990-bluetooth.txt`，备份清单固化为 `/root/ynh990-lite-backup-<时间戳>/BLUETOOTH-BACKUP-MANIFEST.txt`；
- 构建期会在 boot 分区直接 grep DTB 里的 `brcm,bcm43438-bt` 做校验，缺失即打警告。

### 4. WiFi 相关配套（不碰系统调优）

| 文件 | 作用 |
| --- | --- |
| `/etc/modprobe.d/ynh990-brcmfmac.conf` | 驱动参数：`roamoff=1 feature_disable=0x82000` |
| `/etc/systemd/system/ynh990-wifi-powersave-off.service` | 每次开机都关掉无线省电，避免 NAS 断流抖动 |
| `/etc/ynh990-release` | 镜像标识（构建时间、设备、WiFi 开关状态） |

`sysctl` / `docker daemon.json` / 首启调优单元等系统层改动已全部移除，不做与本板卡 WiFi 无关的注入。

所有被覆盖的镜像内文件都会先备份到 `/root/ynh990-lite-backup-<时间戳>/`，并留下同名 `.log` 构建日志。

### 5. rootfs 扩容

`ROOT_SIZE`（默认 48 GiB）会写入 `/usr/trim/bin/resize-rootfs.sh`，首次开机自动把根分区扩到该大小；实际可用大小受存储介质容量限制。

---

## 三、构建方式

### 方式一：GitHub Actions（推荐）

1. 进入 `Actions` → `Build YNH-990 fnOS Image` → `Run workflow`；
2. 填写 `root_size`（默认 48）；
3. 构建完成后自动发布 Release，标签格式 `fnos_YYYYMMDD`，产物 `ynh-990_<日期>_lite.img.xz`。

### 方式二：本地 Linux 构建

```bash
# 1) 准备基础镜像
mkdir -p fnnas-arm64
xz -dc fnnas-base.img.xz > fnnas-arm64/fnnas-arm64.img

# 2) 构建（需要 sudo：dd / losetup / mount）
DEVICE=ynh-990 ROOT_SIZE=48 sudo -E bash buildfnos.sh

# 3) 产物
ls -lh out/ynh-990_<日期>_lite.img
```

关闭 WiFi 修复层（纯净包，只换引导）：

```bash
WIFI_FIX=0 DEVICE=ynh-990 sudo -E bash buildfnos.sh
```

关闭蓝牙修复层（例如要自己指定别的 HCD 版本）：

```bash
BT_FIX=0 DEVICE=ynh-990 sudo -E bash buildfnos.sh
```

两个开关都在 `build.conf` 里，环境变量优先。

---

## 四、目录结构

```
.
├── .github/workflows/build.yml   # Actions：下载基础镜像 → 构建 → 发布 Release
├── build.conf                    # 构建开关（环境变量优先，可被 CI 覆盖）
├── buildfnos.sh                  # 主构建脚本：注入引导 + 替换配置 + 定制层
├── docs/BUILD.md                 # 构建与刷写细节、排障
├── docs/BLUETOOTH.md             # 蓝牙镜像级修复细节与备份清单
├── overlay/
│   ├── rootfs/                   # 直接覆盖进镜像 rootfs 的文件（含 BCM43430B0.hcd）
│   └── scripts/apply-overlay.sh  # 定制层注入脚本（WiFi 修复 + 蓝牙修复）
├── uboot/ynh-990/                # 本板卡唯一的引导文件目录
│   ├── idbloader.bin
│   ├── uboot.img
│   ├── trust.bin
│   └── rk3399-rock-pi-4b.dtb
├── CREDITS.md                    # 致谢与来源声明
└── LICENSE
```

`uboot/ynh-990/rk3399-rock-pi-4b.dtb` 会覆盖到镜像的 `/dtb/rockchip/`，脚本就地修正 `extlinux.conf` 时正是指向这个路径；
它来自 Rock Pi 4B 的内核设备树，改名会导致内核找不到设备树（`compatible` 名同理，属于设备树内部标识，脚本中保留原值是有意为之）。

---

## 五、刷机

1. 解压得到 `.img`；
2. 用 balenaEtcher / Rufus / `dd` 写入 eMMC 或 TF 卡（写 TF 卡时把板卡设为 TF 启动）；
3. 首次开机自动扩容，约 1~2 分钟；
4. 验证：
   ```bash
   cat /etc/ynh990-release          # 镜像标识（含 wifi_fix / bt_fix 开关状态）
   cat /etc/ynh990-wifi.txt         # WiFi 固件注入清单
   iw dev                           # 无线接口是否就绪
   cat /etc/ynh990-bluetooth.txt    # 蓝牙注入清单
   systemctl is-enabled bluetooth; systemctl is-active bluetooth
   btmgmt info                      # 适配器状态（本内核没有 /sys/class/bluetooth/hci0/address，别用它判活）
   bluetoothctl --timeout 8 scan on # 能扫到设备即通
   ls /root/ynh990-lite-backup-*    # 被覆盖文件的原件 + BLUETOOTH-BACKUP-MANIFEST.txt
   ```

---

## 六、致谢

本仓库的构建思路、U-Boot 目录组织方式与镜像改造流程，源自开源项目：

- **原作者：[mingxiaoyu](https://github.com/mingxiaoyu)**
- **原项目：[mingxiaoyu/rockchip-fnos](https://github.com/mingxiaoyu/rockchip-fnos)（FnOS Custom Image Builder）**

感谢原作者把 ARM 板卡刷飞牛这条路走通并开源，本仓库只是在此基础上按 YNH-990 单板需求换了引导三件套与 WiFi 固件，其余一律跟随上游。

同时感谢：

- [ophub/fnnas](https://github.com/ophub/fnnas)：提供官方 arm64 基础镜像
- [armbian/firmware](https://github.com/armbian/firmware)：提供 AP6236（BCM43430b0）固件与 NVRAM

详细来源与许可见 [CREDITS.md](CREDITS.md)。

---

## 七、许可

[MIT License](LICENSE)。原项目同为 MIT 许可，二次分发请保留原作者版权声明。