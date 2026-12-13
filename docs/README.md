# 编译与移植说明

## 设备信息

| 项目 | 值 |
| --- | --- |
| target / subtarget | `rockchip` / `armv8` |
| profile | `hinlink_h29k` |
| 设备树 | `rk3528-h29k.dts` |
| compatible | `hinlink,h29k` |
| `SUPPORTED_DEVICES` | `hinlink,h29k hinlink,opc-h29k`（兼容旧固件升级） |
| U-Boot | `generic-rk3528`（`U-Boot/rk3528/Default`） |

## 目录布局

仓库路径就是上游路径，`apply.sh` 只做三件事：

| 本仓库 | 叠加到 immortalwrt |
| --- | --- |
| `patches/*.patch` | `git apply`，修改 `target/linux/rockchip/image/armv8.mk` 与 `package/boot/uboot-rockchip/Makefile` |
| `target/**` | 复制到同名路径（DTS、`base-files/etc/init.d/78-h29k-modem-usb3`） |
| `feeds.conf` | 由 `apply.sh` 从上游 `feeds.conf.default` 生成，保留 `^commit` 锁定，仅去掉 video |

`target/linux/rockchip/base-files/` 是 target 级共享目录，脚本内部用
`/proc/device-tree/compatible` 判断，只有 `hinlink,h29k` 才会执行。

## 编译环境

推荐 **WSL2 + Ubuntu 24.04**。构建目录必须在 Linux 文件系统内（如 `$HOME/...`），
不能放在 `/mnt/c`、`/mnt/d`。

`/mnt/*` 是 drvfs，大小写不敏感，`make defconfig` 会直接失败：

```text
Build dependency: OpenWrt can only be built on a case-sensitive filesystem
```

因为 `include/prereq-build.mk` 会执行 `touch test.fs && test ! -f test.FS`。
符号链接、执行位与编译速度在 `$HOME` 下也都正常。

```sh
# 可选：一键装依赖（toys/scripts/setup-wsl.sh）
sudo apt-get install -y build-essential gawk gettext libncurses-dev zlib1g-dev \
  libssl-dev libelf-dev python3 python3-pyelftools rsync unzip zstd file wget \
  curl git flex bison libtool-bin autoconf automake pkg-config time nodejs
```

`awk` 必须指向 `gawk`：

```sh
sudo update-alternatives --config awk
```

## 标准编译流程

仓库本身可以放在 Windows 盘（`/mnt/d/...`），但**源码树要 clone 到 `$HOME`**：

```sh
REPO=/path/to/ImmortalWrt-HinLink-H29K
git clone --depth 1 -b v25.12.2 https://github.com/immortalwrt/immortalwrt.git ~/immortalwrt
"$REPO"/apply.sh ~/immortalwrt
cd ~/immortalwrt

./scripts/feeds update -a
./scripts/feeds install -a
cp "$REPO"/hinlink_h29k.config .config
make defconfig

# WSL 会把 Windows 的 PATH 带进来，U-Boot 构建会因此报语法错误
PATH=$(echo "$PATH" | tr ':' '\n' | grep -v '^/mnt/' | paste -sd:)
make download -j"$(nproc)"
make -j"$(nproc)" V=s
```

产物：

```text
bin/targets/rockchip/armv8/
├── immortalwrt-rockchip-armv8-hinlink_h29k-squashfs-sysupgrade.img.gz
├── immortalwrt-rockchip-armv8-hinlink_h29k-ext4-sysupgrade.img.gz
├── immortalwrt-rockchip-armv8-hinlink_h29k.manifest
├── profiles.json
└── sha256sums
```

刷机前核对 `sha256sums`，并确认设备是 RK3528 / H29K。

之后要改选项时直接 `make menuconfig`、`make -jN` 即可，和官方设备没有区别。

## 镜像配置（seed）

`hinlink_h29k.config` 只有 5 行：设备选择 + 两个分区大小。

- **modem 相关 kmod 不在 seed 里**，而是在 `patches/0001` 的 `DEVICE_PACKAGES`：
  `kmod-aic8800-sdio wpad-openssl kmod-usb-net-rndis kmod-usb-serial-option
  kmod-usb-net-qmi-wwan kmod-usb-net-cdc-mbim umbim`。
  选中设备后 `make defconfig` 会自动把它们变成 `CONFIG_PACKAGE_*=y`，并随 `make` 编译进镜像
  （同样会出现在 `profiles.json` 和 `.manifest`）。这是上游给设备加权 kmod 的标准位置。
- **分区大小** `32 / 1024` 是按本板 eMMC 定的，上游 rockchip 默认是 `16 / 160`，所以留在 seed。
- **LuCI 不需要写**：`CONFIG_PACKAGE_luci=y` 是 ImmortalWrt 自己的默认值。
- **ASU 客户端是可选增补**（上游镜像不带），需要时：

  ```sh
  cat "$REPO"/toys/seed/extras.config >> .config
  make defconfig
  ```

## 一键脚本（可选）

`toys/scripts/build.sh` 只是把上面的流程串起来，并额外做两件事：清理 WSL 的
`/mnt/*` PATH、校验 seed 是否被 `make defconfig` 丢弃（Gate A）。

```sh
toys/scripts/build.sh --variant official
toys/scripts/build.sh --variant official --check-only   # 只跑补丁+feeds+Gate A
```

并行度默认取 `$(nproc)`，需要限制时用 `--jobs N` 或 `JOBS=N` 环境变量。

默认工作目录 `$HOME/immortalwrt-h29k-official`，产物收集到 `artifacts/official/`。

## 切换 ImmortalWrt 版本

`toys/scripts/upstream.env` 是唯一版本来源：

```sh
toys/scripts/set-version.sh 25.12.3
toys/scripts/set-version.sh latest
```

脚本解析 tag（优先 `^{}`）并原子更新 `IMMORTALWRT_REF` / `IMMORTALWRT_VERSION` /
`IMMORTALWRT_COMMIT`。手动编译时按同样方式改这三行即可。

换版本后补丁需要重新校验：

```sh
git -C immortalwrt apply --check ../patches/0001-rockchip-register-hinlink-h29k.patch
```

## 验证产物

```sh
toys/scripts/verify.sh --workdir $HOME/immortalwrt-h29k-official --variant official
```

检查项：sysupgrade 镜像与 manifest 存在；设备包（`kmod-aic8800-sdio`、
`aic8800-sdio-firmware`、`wpad-openssl`、`kmod-usb-net-rndis`、
`kmod-usb-serial-option`、`kmod-usb-net-qmi-wwan`、`kmod-usb-net-cdc-mbim`、
`umbim`）存在；不含 qmodem / quartz 包；`profiles.json` 含 `hinlink_h29k`。
ASU 客户端（`luci-app-attendedsysupgrade`、`owut`）是可选增补，缺失时只提示不报错。

## 生成上游 PR

```sh
toys/scripts/make-upstream-patch.sh
```

脚本在临时干净 clone 中安装 DTS、应用补丁、以 `Signed-off-by` 提交，输出
`artifacts/0001-rockchip-add-hinlink-h29k.patch`。提交上游前把脚本里的占位作者
`QuartzWrt Builder <builder@quartzwrt.invalid>` 改成你自己的 Git 身份。

## 与官方的一致性

本仓库刻意不做以下事情，以保持与官方设备一致：

- 不引入任何自定义 feed；`feeds.conf` 由上游 `feeds.conf.default` 生成，保留其
  `^commit` 锁定，仅去掉 `openwrt/video`
  （官方不发布 `packages/aarch64_generic/video`，见排障文档）；
- 不注入 ASU 默认配置、不做镜像后处理，产物与官方 buildbot 结构相同；
- seed 只选设备，modem kmod 走 `DEVICE_PACKAGES`，与上游给设备加依赖的方式一致；
- 不携带预置的额外软件包；ASU 客户端这类个人偏好放在 `toys/seed/extras.config`，
  需要时手动追加。

## GitHub Actions

| 工作流 | 触发 | 产物 |
| --- | --- | --- |
| `build-official.yml` | push（跳过纯文档）/ PR（仅 check）/ 手动 | `official-<run_id>` artifact（14 天），不发布 release |
| `build-qmodem.yml` | push（跳过纯文档）/ 手动 | `qmodem-<run_id>` artifact（7 天），按许可不发布 release |
| `bump-upstream.yml` | 每周一 03:00 / 手动 | ImmortalWrt 版本 bump PR |
| `toys/workflows/asu-build.yml` | 需手动移入 `.github/workflows/` | ASU 按需构建（见 [`asu.md`](asu.md)） |

push 时两个构建并行执行：official 走 `--variant official`，qmodem 走 `--variant qmodem`。
PR 只跑 `--check-only`（补丁、feeds、seed 三项检查，约 5 分钟），不做全量编译。

## 构建速度

我们的 CI 是**源码全量编译**：工具链、内核、两百多个包都从源码构建。4 vCPU 的
`ubuntu-latest` 一次要 35–50 分钟，这是正常水平；官方的“按需构建”（ASU）之所以
2–5 分钟，是因为它用 **ImageBuilder**：内核/工具链/包都是预编译二进制，只做 rootfs
组装，不编译任何东西。两者不是同一类构建。

已启用的加速手段：

| 手段 | 效果 | 状态 |
| --- | --- | --- |
| `dl/` 下载缓存 | 省 2–4 分钟 | 两个工作流均启用 |
| ccache（`--ccache`） | 工具链/内核未变时省 30–50% | 已启用，上限 2 GB |
| 跳过纯文档提交 | 不做无意义构建 | `paths-ignore` |
| `nproc` 并行 | 跟随 runner 核数 | 默认行为 |
| 更大规格 runner | 近似线性 | 需付费计划，改 `runs-on` 即可 |

ccache 的实现细节：`actions/cache` 以 `upstream.env` 哈希为 key，每个基线版本只保存
第一次；后续运行恢复即可。想强制重建时，在仓库 Settings → Actions → Caches 删除
`iwrt-ccache-*` 即可。

**真正快的路径**（与官方按需构建同理）：先用 `toys/asu/build-imagebuilder.sh` 生成一次
带 target 包的 ImageBuilder，之后只想换软件包时：

```sh
tar --zstd -xf artifacts/official/immortalwrt-imagebuilder-*.tar.zst
cd immortalwrt-imagebuilder-*
make image PROFILE=hinlink_h29k PACKAGES="luci-app-attendedsysupgrade owut"
```

只要改动涉及 DTS、内核或驱动，仍然必须走全量源码构建。

### 能不能把设备支持做成包、直接用官方预编译包？

不能。原因是这套移植里有三类东西，只有一类能做成包：

| 改动 | 能否做成安装包 | 原因 |
| --- | --- | --- |
| `rk3528-h29k.dts` | ❌ | `KERNEL = kernel-bin \| lzma \| fit lzma $(KDIR)/image-rk3528-h29k.dtb`，DTB 在**构建期**被塞进内核 FIT，不是 rootfs 里可替换的文件 |
| `U-Boot/generic-rk3528` | ❌ | 是引导器二进制（idbloader + u-boot），写在存储起始扇区，且与 DRAM/PMIC 时序相关 |
| `armv8.mk` 里的 `Device/hinlink_h29k` | ❌ | 只是构建期元数据（profile、`DEVICE_PACKAGES`、`SUPPORTED_DEVICES`），不进 rootfs |
| `78-h29k-modem-usb3` | ✅ | 普通 rootfs 文件，可以打成包 |
| qmodem 的三个补丁 | ⚠️ | 是 feed 源码补丁，必须先编译成包；编好后可以进自己的包仓库 |

官方预编译包也用不上：官方仓库里没有 H29K 的 profile / 内核 FIT / U-Boot，且官方 kmod 的
ABI 绑在 `kernel=<ver>~<sha>` 上，与本地内核不匹配（见
[`troubleshooting.md`](troubleshooting.md) 第 6 条）。

能做到的“装包”模式只有一个：**自己产一次 ImageBuilder**（见上），之后就是二进制组装；
编译产出的 `bin/targets/rockchip/armv8/packages/` 本身也能当 apk 仓库，
挂到已刷设备上装包：

```sh
# 设备上
echo "src/gz h29k-local https://<your-host>/packages" >> /etc/apk/repositories.d/customfeeds.list
apk update && apk add <pkg>
```

要真正复用官方产物，只有一条路：H29K 合入上游后，官方 buildbot 会产出它的 profile 和
ImageBuilder（`toys/scripts/make-upstream-patch.sh` 就是为此准备的）。
