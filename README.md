# HINLINK H29K (RK3528) — ImmortalWrt 设备移植

本仓库只包含把 HINLINK H29K 接入 ImmortalWrt 所需的最小内容，目录与上游源码树
**1:1 对齐**：叠加到 immortalwrt 之后，编译方式与任意官方设备完全相同。

| 路径 | 说明 |
| --- | --- |
| `apply.sh` | 将设备层叠加到 immortalwrt 源码树（并生成 `feeds.conf`） |
| `hinlink_h29k.config` | 设备选择 + 分区大小（其余全部来自设备 profile / 上游默认） |
| `patches/` | 设备注册 + U-Boot 注册补丁（改上游两个 Makefile） |
| `target/` | 板级 DTS、M.2 modem USB3 初始化脚本 |
| `docs/` | 全部文档 |
| `toys/` | 非本体的可选部分：qmodem 变体、自托管 ASU、构建包装脚本 |

## 快速开始

仓库可以放在 Windows 盘（`/mnt/d/...`），但**源码树必须 clone 到 WSL 的 `$HOME`**，
否则 `make defconfig` 会报 `OpenWrt can only be built on a case-sensitive filesystem`。

```sh
REPO=$(pwd)                      # 本仓库所在的 Linux 路径
git clone --depth 1 -b v25.12.2 https://github.com/immortalwrt/immortalwrt.git ~/immortalwrt
"$REPO"/apply.sh ~/immortalwrt
cd ~/immortalwrt
cp "$REPO"/hinlink_h29k.config .config
./scripts/feeds update -a && ./scripts/feeds install -a
make defconfig
PATH=$(echo "$PATH" | tr ':' '\n' | grep -v '^/mnt/' | paste -sd:)   # 见 docs/troubleshooting.md #1
make -j"$(nproc)"
```

镜像输出在 `~/immortalwrt/bin/targets/rockchip/armv8/`。

- 完整编译说明：[`docs/README.md`](docs/README.md)
- 排障记录：[`docs/troubleshooting.md`](docs/troubleshooting.md)
- qmodem 变体：[`docs/qmodem.md`](docs/qmodem.md)
- 自托管 ASU：[`docs/asu.md`](docs/asu.md)

## 许可

上游 ImmortalWrt 与官方包各自遵循其原始许可。`toys/qmodem/` 依赖的 QModem feed
是 MPL-2.0 且带非商业限制，其产物仅供本地使用，不要公开发布，也不要挂到 ASU。
