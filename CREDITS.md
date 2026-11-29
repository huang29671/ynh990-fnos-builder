# 致谢与来源声明

## 一、原始项目

本仓库（YNH-990 fnOS 定制镜像构建器）在方法论与工程结构上直接受益于下面这个开源项目：

| 项目 | 地址 | 作者 |
| --- | --- | --- |
| FnOS Custom Image Builder | https://github.com/mingxiaoyu/rockchip-fnos | [mingxiaoyu](https://github.com/mingxiaoyu) |

**特别感谢原作者 mingxiaoyu**：把"下载官方 fnOS 基础镜像 → 注入板卡 U-Boot / DTB → 重打包发布"这条完整链路跑通并开源，
包括 U-Boot 目录的组织方式、启动格式分组的处理、以及适配原理的公开记录。
没有原项目，本仓库不会存在。

- 原项目适配原理记录：https://github.com/mingxiaoyu/rockchip-fnos/issues/2

## 二、本仓库与原项目的关系

本仓库是**针对单一板卡（YNH-990）的重新组织版本**，并非原项目的完整分支：

**保留并沿用**
- 镜像构建主流程：挂载 boot/root 分区 → 注入引导文件 → 替换 `fnEnv.txt` / `extlinux.conf` → 覆盖 DTB → 重新打包
- RK3399 Group B 引导三件套的写入偏移与文件组合
- `overlay` 定制层注入的设计思路

**删除**
- 原项目面向多 SoC、多板卡的全部适配目录（rk3328 / rk3566 / rk3568 / rk3576 / rk3588 / rk3588s，以及 RK3399 下的其它板卡）
- 多设备矩阵构建、设备自动探测、Group A 启动格式支持等本板卡用不到的逻辑分支
- 与本板卡无关的文档与发布矩阵

**改名**
- 项目名、仓库结构、脚本变量、设备目录（`uboot/ynh-990/`）、产物文件名、镜像内定制文件（`ynh990-*`）全部归入 YNH-990 体系
- 仅设备树文件名 `rk3399-rock-pi-4b.dtb` 与 `compatible` 字符串保留原值——它们由内核设备树决定，改动会导致启动与 WiFi 加载失败

**新增**
- AP6236（BCM43430b0）WiFi 固件与 NVRAM 的板卡名铺放逻辑、下载源兜底、注入清单固化
- `brcmfmac` 别名与无线省电关闭思路（仓库现仅保留 WiFi 修复，系统优化层已于 2026-11-29 移除）
- 镜像内被覆盖文件的自动备份与构建日志

## 三、其它依赖

| 项目 | 用途 | 地址 |
| --- | --- | --- |
| ophub/fnnas | 官方 arm64 飞牛基础镜像 | https://github.com/ophub/fnnas |
| armbian/firmware | AP6236 固件与 NVRAM 来源 | https://github.com/armbian/firmware |

## 四、许可

本仓库沿用原项目的 **MIT License**（见 [LICENSE](LICENSE)）。
再分发本仓库或其产物时，请保留原作者版权声明与本节致谢链接。