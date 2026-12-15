# 排障记录

## 1. `make` 报 bash 语法错误 / `uboot-rockchip failed to build`

两种现象同一个原因：

```text
bash: -c: line 1: syntax error near unexpected token `('
    ERROR: package/boot/uboot-rockchip failed to build (build variant: generic-rk3528).
```

WSL 会把 Windows 的 `PATH` 注入进来（`/mnt/c/Program Files (x86)/...`），而
U-Boot 的构建命令把 `PATH=...` 原样拼进 shell，空格和括号就破坏了语法。
ImageBuilder 同理。

当前 shell 临时修复：

```sh
PATH=$(echo "$PATH" | tr ':' '\n' | grep -v '^/mnt/' | paste -sd:)
make -j"$(nproc)"
```

一次性修复（写进 `~/.bashrc`，保留 `code`、`explorer.exe` 等 interop 命令）：

```sh
echo 'PATH=$(echo "$PATH" | tr ":" "\n" | grep -v "^/mnt/" | paste -sd:)' >> ~/.bashrc
```

或者更彻底，在 `/etc/wsl.conf` 里关闭 Windows PATH 注入：

```ini
[interop]
appendWindowsPath = false
```

之后需要 `wsl --shutdown`（代价是 WSL 里不能再直接调用 Windows 程序）。

`toys/scripts/build.sh` 已自动剔除 `/mnt/*`，用它就不会碰到这个问题；也能用
`env -i HOME="$HOME" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin make -j"$(nproc)"`。

## 2. 缺少 `python3-pyelftools` / `awk` 指向 `mawk`

```sh
sudo apt-get install -y python3-pyelftools gawk
sudo update-alternatives --config awk   # 选择 gawk
```

## 3. `Build dependency: OpenWrt can only be built on a case-sensitive filesystem`

源码树在 `/mnt/c`、`/mnt/d` 这类 Windows 挂载点上。`include/prereq-build.mk` 的检查是：

```make
rm -f $(TMP_DIR)/test.*; touch $(TMP_DIR)/test.fs;
	test ! -f $(TMP_DIR)/test.FS
```

drvfs 大小写不敏感，`test.fs` 与 `test.FS` 被当成同一个文件，因此必然失败。
把源码树放到 Linux 文件系统：

```sh
REPO=/path/to/ImmortalWrt-HinLink-H29K
git clone --depth 1 -b v25.12.2 https://github.com/immortalwrt/immortalwrt.git ~/immortalwrt
"$REPO"/apply.sh ~/immortalwrt
cd ~/immortalwrt
```

`apply.sh` 检测到 `/mnt/*` 会直接拒绝执行。仓库目录本身（`docs/`、`patches/`）
留在 Windows 盘上没有影响，只有源码树必须在 `$HOME` 下。

如确实要在 NTFS 上构建，可以给该目录开启大小写敏感
（`fsutil.exe file setCaseSensitiveInfo D:\path enable`），但不推荐：编译速度、
符号链接与执行位仍然不可靠。

## 4. `profiles.json` 里找不到设备

确认 `./apply.sh` 已执行，且 profile 名是 `hinlink_h29k`（不是旧的
`hinlink_opc-h29k`）。也可以直接确认补丁生效：

```sh
grep -A8 'Device/hinlink_h29k' immortalwrt/target/linux/rockchip/image/armv8.mk
```

## 5. 镜像里 `distfeeds.list` 有一条 404 的 video 源

上游 `feeds.conf.default` 含 `src-git video`，但 ImmortalWrt 不发布
`packages/aarch64_generic/video`。泄漏路径：

1. `include/feeds.mk` 的 `FEEDS_AVAILABLE` 同时读取 `feeds.conf` 和 `package/feeds/*`；
2. 旧构建遗留的 `package/feeds/video`、`feeds/video`、`feeds/video.index` 让 video
   仍被视为可用 feed；
3. `FeedSourcesAppendAPK` 在 `CONFIG_FEED_video=y` 时把它写进
   `/etc/apk/repositories.d/distfeeds.list`。

所以仅删最终文件不够。`apply.sh` 生成 `feeds.conf` 时会去掉 video 行；若沿用旧构建目录，
还要清掉残留：

```sh
rm -rf immortalwrt/{feeds/video,feeds/video.index,package/feeds/video}
```

干净构建后 feed 只有 packages / luci / routing / telephony，与官方设备一致。

## 6. 官方 release 的 kmod 装不进本地固件

官方 kmods 仓库存在，但 apk 报内核 ABI 冲突：

```text
ERROR: unable to select packages:
  kernel-6.12.103~7b869452...:
    breaks: kmod-usb-net-cdc-ncm-6.12.103-r1[kernel=6.12.103~9695dbb0...]
```

官方 buildbot 用 `CONFIG_ALL_KMODS=y` 加 debug/BTF 构建，内核包 ABI 与本地最小化
构建不同。`--force-broken-world` 也不会真正安装，只会放弃 world 约束；手工解包
虽然 vermagic 一致，但包数据库不可维护，不建议。

可选方案：

1. 需要的 kmod 写进 `DEVICE_PACKAGES`（设备级，所有构建都带）或自己的 `.config`（个人），随固件编译；
2. 自建 target package feed：发布 `bin/targets/rockchip/armv8/packages/` 下的
   `packages.adb` 与 `.apk`，写入 `/etc/apk/repositories.d/customfeeds.list`；
3. 复刻 buildbot 完整内核配置以匹配 ABI，成本高，不推荐。

## 7. `make defconfig` 丢弃了 seed 里的配置

seed 中写错的符号会被静默丢弃。用 `--check-only` 复现：

```sh
toys/scripts/build.sh --variant official --check-only
```

输出 `FAIL(Gate A): CONFIG_...` 的那一行就是问题。常见原因是符号名写错（例如
qmodem 的 `INCLUDE_*` 前缀，见 [`qmodem.md`](qmodem.md)），或依赖未满足。

## 8. 官方固件没有 WWAN / USB 网络接口

`kmod-usb-serial-wwan` 只提供串口与 `wwan*` 字符设备，不创建网络接口。接口取决于
模块的 USB 模式：

- RNDIS：`kmod-usb-net-rndis`，通常是 `usb0`；
- MBIM：`kmod-usb-net-cdc-mbim` + `umbim`，通常是 `wwan0`；
- QMI：`kmod-usb-net-qmi-wwan`，通常是 `wwan0`。

FM150 / FM350 可能枚举成任意一种，因此 seed 里 `kmod-usb-net-qmi-wwan`、
`kmod-usb-net-cdc-mbim`、`umbim` 都选上了。仍然没接口时：

```sh
lsusb -t
ip link
dmesg | grep -Ei 'rndis|mbim|qmi|option|usb'
```

如果 AT 显示 `+CPIN: READY`、`+CSQ: 16,99` 但 `+CGATT: 0`，说明 SIM 已识别、
有信号但未注册到网络，与驱动/接口命名无关：检查 SIM 是否开通数据、APN、天线。

## 9. `git apply` 报 `patch does not apply`

- 先确认在正确的 tag 上：`git -C immortalwrt describe --tags`
- 目标文件被其他补丁改过：`git -C immortalwrt checkout -- target/linux/rockchip/image/armv8.mk package/boot/uboot-rockchip/Makefile` 后重试
- `patches/` 中只应有一个设备注册补丁，重复注册会冲突。

## 10. M.2 模块只跑 USB2（480M）

`78-h29k-modem-usb3` 会在开机时脉冲 `rfkill-modem`（GPIO4_B4）让模块重新枚举。
若仍停在 480M：

```sh
cat /sys/bus/usb/devices/2-*/speed          # 期望 5000
logread | grep h29k-usb3
cat /sys/class/rfkill/*/name
```

DTS 中 `usb_host0_xhci` 显式关联了 `usb2phy_otg` 与 `combphy`（RK3528 的
`rk3528.dtsi` 未连接 combo PHY），若只跑到 480M 先确认 DTS 已正确安装。

## 11. 多个 feed 包同时报 `include/rust-values.mk: No such file or directory`

典型输出（`staging_dir/.../stamp/.package_compile Error 2` 之前的真实原因藏在
`logs/package/feeds/packages/<pkg>/dump.txt`）：

```text
Makefile:39: .../include/rust-values.mk: No such file or directory
make[2]: *** No rule to make target '.../include/rust-values.mk'.  Stop.
```

原因是 `feeds.conf` 丢了 `^<commit>` 锁定，`feeds update` 拉到了 feed 的
master：那里的包假设主树是新版本（rust 支持已移进 `include/`），与固定的
release tag 不匹配。

修法：重新生成带锁定的 `feeds.conf`，再强制同步 feed：

```sh
cd ~/immortalwrt
grep -vE '^[[:space:]]*src-git[[:space:]]+video([[:space:]]|$)' feeds.conf.default > feeds.conf
./scripts/feeds update -a
./scripts/feeds install -a
cp /path/to/ImmortalWrt-HinLink-H29K/hinlink_h29k.config .config
make defconfig
```

## 12. 并行构建时随机某个包 `failed to build`

现象：`build.sh` 或 `make -j$(nproc)` 报 `ERROR: package/<path> failed to build`，
换个包重跑又可能失败；被点名的包单独 `make package/<path>/compile V=s` 却能成功。
日志里通常伴有：

```text
make[3]: Warning: File '.../tmp/info/.files-packageinfo-XXXX' has modification time 0.76 s in the future
make[3]: warning: Clock skew detected.  Your build may be incomplete.
```

原因：WSL 在宿主机休眠/恢复或快照后系统时钟会跳变（`dmesg` 里出现
`Time jumped backwards`）。文件 mtime 与"当前时间"不一致时，`make` 的时间戳依赖
判定失效，并行任务会被提前调度——例如 LuCI 应用的翻译在 `luci-base` 的 `po2lmo`
安装之前就开始执行，于是随机包失败。这与本仓库的补丁、seed 无关。

处理：

1. 确认时钟已同步：

```sh
timedatectl | grep -E 'synchronized|NTP'
```

2. 确认没有"未来时间"文件（输出应为 `0`）：

```sh
cd ~/immortalwrt-h29k-qmodem/immortalwrt
find build_dir staging_dir tmp -newermt "$(date -Iseconds)" | wc -l
```

3. 直接重跑构建即可（已完成的包不会重编）。仍反复出现时降低并行度，例如
   `JOBS=8 toys/scripts/build.sh --variant qmodem`；必要时在 Windows 侧执行
   `wsl --shutdown` 后重开终端再构建。

`apply.sh` 现在就是按这个方式生成 `feeds.conf` 的，不要手写不带 `^commit` 的版本。
