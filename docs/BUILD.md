# 构建与刷写细节（YNH-990）

## 一、构建环境要求

| 项 | 要求 |
| --- | --- |
| 系统 | Linux x86_64（GitHub Actions ubuntu-latest 已够用） |
| 权限 | `sudo`（`dd` / `losetup` / `mount`） |
| 依赖 | `bash curl xz-utils jq`，以及 `strings`（binutils） |
| 磁盘 | 至少「基础镜像解压后大小 + ROOT_SIZE」的空闲空间 |
| 网络 | 需要能访问 GitHub / jsdelivr（下载基础镜像与 WiFi 固件） |

## 二、构建流程（脚本实际做了什么）

```
1. 校验 uboot/ynh-990/ 下 idbloader.bin + uboot.img + trust.bin + *.dtb 齐全且非空
2. 复制基础镜像到 out/ynh-990_<日期>_lite.img
3. dd 注入引导（512B 扇区）
     idbloader.bin -> seek=64
     uboot.img     -> seek=16384
     trust.bin     -> seek=24576
4. losetup 挂载 p1（boot）
     - 就地修正 extlinux/extlinux.conf：devicetree -> /dtb/rockchip/rk3399-rock-pi-4b.dtb，earlycon 串口地址 0xfe660000 -> 0xff1a0000
       （kernel / root= / console 等行不动，原文件另存 .bak-ynh990）
     - 覆盖 dtb/rockchip/rk3399-rock-pi-4b.dtb
5. 挂载 p2（rootfs）
     - 改写 /usr/trim/bin/resize-rootfs.sh 中的目标大小
     - 调 overlay/scripts/apply-overlay.sh 注入 WiFi 修复与配套单元（不做系统调优）
6. 卸载、收尾、输出 out/*.img
```

## 三、开关说明

| 变量 | 默认 | 作用 |
| --- | --- | --- |
| `DEVICE` | `ynh-990` | 设备目录名，同时决定产物文件名前缀 |
| `ROOT_SIZE` | `48` | rootfs 目标大小（GiB） |
| `WIFI_FIX` | `1` | 是否执行 AP6236 固件修复 |
| `BT_FIX` | `1` | 是否执行 AP6236 蓝牙修复（HCD + 别名软链 + bluez 拉起） |
| `BT_HCD_NAME` | `BCM43430B0.hcd` | 蓝牙 HCD 固件文件名 |
| `BT_HCD_MD5` | `a59a27a46335037e67c3ff26765f8c04` | HCD 校验值，不符只告警不中断 |
| `IMAGE_SUFFIX` | `lite` | 产物后缀 |
| `BACKUP_DIR_NAME` | `ynh990-lite-backup` | 镜像内备份目录名前缀 |
| `WIFI_FW_REPO` / `WIFI_FW_BRANCH` | `armbian/firmware` / `master` | 固件来源，可换镜像源 |

所有变量均为「环境变量优先」，CI 传参与本地临时覆盖互不冲突。

## 四、常见问题

### 1. `❌ 未找到原始 .img 镜像`

基础镜像没有解压到 `fnnas-arm64/`，或文件名不是 `.img`。脚本只在该目录第一层查找 `*.img`。

```bash
mkdir -p fnnas-arm64
xz -dc base.img.xz > fnnas-arm64/fnnas-arm64.img
```

### 2. `❌ xxx 为空文件（下载不完整？）`

`uboot/ynh-990/` 下的二进制必须用 **raw 直链** 获取，用 GitHub Contents API 拉大于 1 MB 的文件会得到空内容
（`uboot.img` 正好 2 MiB）。正确方式：

```bash
curl -fL -o uboot/ynh-990/uboot.img \
  https://raw.githubusercontent.com/<owner>/<repo>/main/uboot/ynh-990/uboot.img
```

### 3. `❌ losetup 失败` / 挂载失败

CI 之外的环境常见原因：容器缺少 `--privileged`、loop 设备被占满、上一次异常退出残留挂载点。
脚本已 `trap` 自动清理，可手动检查 `losetup -a` 与 `mount | grep ynh990`。

### 4. 刷完不开机（无串口输出）

- 确认写的是 **Group B** 三件套，偏移未改；
- 确认镜像内 `extlinux/extlinux.conf` 的 `devicetree` 已指向 `/dtb/rockchip/rk3399-rock-pi-4b.dtb`（构建日志会打印修正后的配置），且 `kernel` 行未被改动；
- 确认基础镜像是 `ophub/fnnas` 的 **arm64** 资产。

### 5. 能开机但 WiFi 不出现

```bash
cat /etc/ynh990-wifi.txt                  # 确认注入发生过
ls /lib/firmware/brcm | grep 43430        # 确认固件文件存在
cat /proc/device-tree/compatible | tr '\0' '\n'   # 确认 compatible 名，对照是否已铺对应后缀
dmesg | grep -i brcmfmac                  # 看驱动报错
```

若 `compatible` 名不在仓库铺放的三种之内，`apply-overlay.sh` 的 `compat_names` 数组需补一项。

### 6. 能开机但蓝牙 `hci0` 不出现

```bash
cat /etc/ynh990-bluetooth.txt                    # 确认注入发生过（含 HCD 大小与 md5）
ls -l /lib/firmware/brcm | grep -i 43430         # BCM43430B0.hcd 与别名软链是否都在
md5sum /lib/firmware/brcm/BCM43430B0.hcd         # 必须是 a59a27a46335037e67c3ff26765f8c04（46538 字节）
dmesg | grep -iE 'bluetooth|hci|bcm'             # 看是否有 Frame reassembly failed / tx timeout
systemctl is-enabled bluetooth; systemctl is-active bluetooth
btmgmt info
```

三种典型成因，逐项对照：

| 现象 | 成因 | 处理 |
| --- | --- | --- |
| `Frame reassembly failed` / 反复 timeout | HCD 版本错（用了 RPi-Distro/Debian 的 44376 字节版） | 换 46538 字节 Armbian 版，`BT_FIX=1` 重新构建 |
| `hci0` 完全不注册 | DTB 蓝牙节点 `compatible` 不是 `brcm,bcm43438-bt` 或 `max-speed` 未置 0 | 用构建产物里的 `uboot/ynh-990/rk3399-rock-pi-4b.dtb`，构建日志应有 `✅ 蓝牙节点 compatible = brcm,bcm43438-bt` |
| 固件 OK 但没有 `bluetooth.service` | 基础镜像未预装 bluez | 等首启 `ynh990-bluetooth-provision.service` 联网补装，或 `apt install bluez` 后 `systemctl enable --now bluetooth` |

排查用 `fdtget /boot/dtb/rockchip/rk3399-rock-pi-4b.dtb /serial@ff180000/bluetooth compatible`，
节点路径**不要**写成 `/soc/serial@ff180000/bluetooth`，会 `FDT_ERR_NOTFOUND`。
另外本内核没有 `/sys/class/bluetooth/hci0/address`，别拿它判活，用 `btmgmt info` / `bluetoothctl show`。

### 7. `resize-rootfs.sh` 未找到

基础镜像版本变化导致路径不同（`/usr/trim/bin/resize-rootfs.sh`）。
此时 rootfs 保持原大小，镜像仍可启动，只是不再自动扩容。

## 五、刷写与验证

```bash
# 刷 TF 卡（示例，/dev/sdX 换成实际设备，务必核对）
xz -dc out/ynh-990_<日期>_lite.img.xz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

首次开机验证清单：

1. `cat /etc/ynh990-release` —— 能看到设备与构建时间；
2. `df -h /` —— 根分区已扩到 `ROOT_SIZE`；
3. `iw dev` / 飞牛网络设置 —— 无线接口出现并可连接；
4. `ls /root/ynh990-lite-backup-*` —— 被覆盖的原件与 `.log` 构建日志仍在。

## 六、注意

- 本板卡**无风扇**，长时间高负载会触发降频；`kernel.panic=10` 可让过热宕机后自动恢复，但别把它当散热方案。
- eMMC 寿命敏感：Docker 日志已限制为 `10m × 3`，青龙/容器类应用建议把日志目录外挂到 TF 卡。
- 只维护 `ynh-990` 一个设备目录，新增板卡请另建仓库，不要在此堆目录。