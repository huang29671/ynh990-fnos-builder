# YNH-990 fnOS 定制镜像构建器

面向 **YNH-990（RK3399 商显板）** 的飞牛 fnOS 定制镜像一键构建仓库。
以 [ophub/fnnas](https://github.com/ophub/fnnas) 官方 arm64 基础镜像为底，注入板卡专用 U-Boot / DTB 引导三件套，
并叠加 **AP6236 WiFi 修复** 与 **系统调优** 两层定制，最终产出可直接刷写的 `ynh-990_<日期>_lite.img.xz`。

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
- **`fnEnv.txt`**：覆盖 boot 分区同名文件，锁定 `root=LABEL=ROOTFS` 与控制台参数。
- **`extlinux/extlinux.conf`**：启动项与设备树路径以仓库内版本为准。
- **DTB 强制覆盖**：`/dtb/rockchip/rk3399-rock-pi-4b.dtb`。飞牛原版自带的 RK3399 DTB 与 YNH-990 板卡不匹配，不覆盖会出现 WiFi 起不来、网口异常。

### 2. 无线修复层（`WIFI_FIX=1`）

AP6236 的固件与 NVRAM 在飞牛原版镜像中缺失或命名不匹配，驱动会加载失败。构建时：

- 从 `armbian/firmware` 下载 `brcmfmac43430b0-sdio.bin` / `.txt`（jsdelivr 优先，raw 兜底）；
- 按设备树 `compatible` 名铺放板卡专用文件（`brcmfmac43430b0-sdio.<compatible>.bin/.txt`），
  覆盖 `radxa,rockpi4b`、`rockchip,rk3399-rock-pi-4b`、`radxa,rock-pi-4b` 三种命名；
- 补齐通用名兜底 `brcmfmac43430b0-sdio.bin` 与 `brcmfmac43430-sdio.bin`（已存在则保留原文件）；
- 写入 `/etc/modprobe.d/ynh990-brcmfmac.conf`：`roamoff=1 feature_disable=0x82000`（关驱动侧漫游与商显板不需要的特性，避免单 AP 环境反复扫描掉线）；
- 注入清单固化为 `/etc/ynh990-wifi.txt`，刷机后可逐项核对。

### 3. 系统优化层（`SYS_TUNE=1`）

| 文件 | 作用 |
| --- | --- |
| `/etc/sysctl.d/99-ynh990.conf` | 内存/文件句柄/网络并发调优，`kernel.panic=10` 过热宕机自恢复 |
| `/etc/docker/daemon.json` | 容器日志轮转（10m × 3）+ `live-restore`，防止 eMMC 被日志写爆 |
| `/etc/systemd/system/ynh990-firstboot-tune.service` | 首次开机一次性调优（BBR、WiFi 省电关闭、基线记录） |
| `/usr/local/sbin/ynh990-firstboot-tune.sh` | 上述单元的执行体，失败不阻塞开机 |
| `/etc/systemd/system/ynh990-wifi-powersave-off.service` | 每次开机都关掉无线省电，避免 NAS 断流抖动 |
| `/etc/ynh990-release` | 镜像标识（构建时间、设备、开关状态） |

所有被覆盖的镜像内文件都会先备份到 `/root/ynh990-lite-backup-<时间戳>/`，并留下同名 `.log` 构建日志。

### 4. rootfs 扩容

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

关闭某一层定制：

```bash
WIFI_FIX=0 DEVICE=ynh-990 sudo -E bash buildfnos.sh
SYS_TUNE=0 DEVICE=ynh-990 sudo -E bash buildfnos.sh
```

---

## 四、目录结构

```
.
├── .github/workflows/build.yml   # Actions：下载基础镜像 → 构建 → 发布 Release
├── build.conf                    # 构建开关（环境变量优先，可被 CI 覆盖）
├── buildfnos.sh                  # 主构建脚本：注入引导 + 替换配置 + 定制层
├── docs/BUILD.md                 # 构建与刷写细节、排障
├── overlay/
│   ├── rootfs/                   # 直接覆盖进镜像 rootfs 的文件
│   └── scripts/apply-overlay.sh  # 定制层注入脚本（WiFi 修复 + 系统优化）
├── uboot/ynh-990/                # 本板卡唯一的引导文件目录
│   ├── extlinux.conf
│   ├── fnEnv.txt
│   ├── idbloader.bin
│   ├── uboot.img
│   ├── trust.bin
│   └── rk3399-rock-pi-4b.dtb
├── CREDITS.md                    # 致谢与来源声明
└── LICENSE
```

`uboot/ynh-990/rk3399-rock-pi-4b.dtb` 的文件名与 `extlinux.conf` 里的 `devicetree` 路径必须保持一致；
它来自 Rock Pi 4B 的内核设备树，改名会导致内核找不到设备树（`compatible` 名同理，属于设备树内部标识，脚本中保留原值是有意为之）。

---

## 五、刷机

1. 解压得到 `.img`；
2. 用 balenaEtcher / Rufus / `dd` 写入 eMMC 或 TF 卡（写 TF 卡时把板卡设为 TF 启动）；
3. 首次开机自动扩容并执行首启调优，约 1~2 分钟；
4. 验证：
   ```bash
   cat /etc/ynh990-release        # 镜像标识
   cat /etc/ynh990-wifi.txt       # WiFi 固件注入清单
   iw dev                         # 无线接口是否就绪
   ls /root/ynh990-lite-backup-*  # 被覆盖文件的原件
   ```

---

## 六、致谢

本仓库的构建思路、U-Boot 目录组织方式与镜像改造流程，源自开源项目：

- **原作者：[mingxiaoyu](https://github.com/mingxiaoyu)**
- **原项目：[mingxiaoyu/rockchip-fnos](https://github.com/mingxiaoyu/rockchip-fnos)（FnOS Custom Image Builder）**

感谢原作者把 ARM 板卡刷飞牛这条路走通并开源，本仓库只是在此基础上按 YNH-990 单板需求做了删减、改名与定制层强化。

同时感谢：

- [ophub/fnnas](https://github.com/ophub/fnnas)：提供官方 arm64 基础镜像
- [armbian/firmware](https://github.com/armbian/firmware)：提供 AP6236（BCM43430b0）固件与 NVRAM

详细来源与许可见 [CREDITS.md](CREDITS.md)。

---

## 七、许可

[MIT License](LICENSE)。原项目同为 MIT 许可，二次分发请保留原作者版权声明。