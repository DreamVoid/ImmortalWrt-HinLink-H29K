# qmodem 变体（本地自用）

该变体额外引入 `FUjr/QModem` feed 与 `luci-app-qmodem-next`，**不提交上游、不用于
ASU、不公开发布**。目录：

| 路径 | 说明 |
| --- | --- |
| `toys/qmodem/qmodem.config` | 镜像 seed |
| `toys/qmodem/feeds.qmodem.conf` | 追加到 `feeds.conf` 的 feed（固定 commit） |
| `toys/qmodem/patches/` | 针对 feed 的 3 个补丁 |

## 编译

```sh
git clone --depth 1 -b v25.12.2 https://github.com/immortalwrt/immortalwrt.git
./apply.sh immortalwrt
cd immortalwrt
cat ../toys/qmodem/feeds.qmodem.conf >> feeds.conf

./scripts/feeds update -a
./scripts/feeds install -a

for p in ../toys/qmodem/patches/*.patch; do git apply "$p"; done

cp ../toys/qmodem/qmodem.config .config
make defconfig && make -j"$(nproc)"
```

或直接：

```sh
toys/scripts/build.sh --variant qmodem
```

`make-upstream-patch.sh` 只处理官方补丁；不要把 qmodem 补丁混进 `patches/`。

CI 由 `.github/workflows/build-qmodem.yml` 负责：每次 push 到 `main` 或手动触发时构建，
产物仅作为 workflow artifact（7 天）上传，**不会生成 release**（QModem 许可限制）。

## 补丁说明

| 补丁 | 作用 |
| --- | --- |
| `0001-fix-luci-htdocs-path.patch` | `luci-app-qmodem-next` 安装时先建 `/www/luci-static`，修正静态资源 404 |
| `0002-modem-dial-fixes.patch` | `modem_dial.sh` 三处：接口名 `2_1`→`wwan`（IPv6 为 `wwan6`）；QMI 用 `proto none` 并把 dnsmasq 上游指向 `/tmp/resolv.conf`；拨号前把 `qmi/raw_ip` 置 `Y` |
| `0003-default-pdp-type-ipv4.patch` | LuCI 中 PDP 默认值 `ipv4v6` → `ip` |

`0002` 的三个 hunk 必须保持在一个文件里：拆开会因为行号漂移和反向检查互相嵌套而
在 `build.sh` 的「已应用」检测中失败。

## 关键配置符号

`INCLUDE_*` 选项定义在 `luci-app-qmodem` 包里，符号前缀是
`CONFIG_PACKAGE_luci-app-qmodem_INCLUDE_*`；`luci-app-qmodem-next` 只依赖
`qmodem`，不会自动带上这些符号，必须在 seed 里显式写：

```text
CONFIG_PACKAGE_luci-app-qmodem_INCLUDE_generic-qmi-wwan=y
# CONFIG_PACKAGE_luci-app-qmodem_INCLUDE_vendor-qmi-wwan is not set
```

例外：`PACKAGE_qmodem_INCLUDE_SEAL` 属于 `qmodem` 包本身。

## 常见问题

### 静态资源 404 `/luci-static/resources/view/qmodem/overview.js`

上游安装段把 `htdocs/*` 复制到 `$(1)/www/`；当 `$(1)/www` 不存在时 `cp` 会把
`htdocs/luci-static` 展开成 `www/resources`。`0001` 补丁改为：

```make
$(INSTALL_DIR) $(1)/www/luci-static
$(CP) ./htdocs/luci-static/* $(1)/www/luci-static/
```

改完必须重建镜像，`--check-only` 不会重新安装包。

### 默认接口名是 `2_1` / `2_1v6`

QModem 用 USB 槽位名作 UCI 接口名。`0002` 把 `2_1` 映射为 `wwan`，IPv6 从
`wwanv6` 改为 `wwan6`。若在页面里手动设过 Modem Alias，别名优先。

### QMI 拨号成功但无法上网

`set_if()` 默认 `proto dhcp` / `dhcpv6`，而 QMI 由 `quectel-CM` 拨号：地址、
默认路由、DNS 都来自 QMI WDS 应答，链路上没有 DHCP 服务器。于是：

1. `quectel-CM` 执行 `ip -4 address add` 与 `ip -4 route add default ... metric 11`；
2. netifd 看到 link up，`proto dhcp` 启动 `udhcpc` 广播 discover；
3. 无人应答，超时后 netifd 把 `wwan0` 置 down 并清掉默认路由；
4. `quectel-CM` 重新拨号，回到第 1 步。

现场表现：

```text
route -n            # 只有 10.x/30 直连路由，没有 default
ubus call network.interface.wwan status
        "up": false, "pending": true, "proto": "dhcp"
dmesg | grep qmi_wwan
qmi_wwan 2-1:1.4 wwan0: NETDEV WATCHDOG: CPU: 2: transmit queue 0 timed out
```

`0002` 对 `driver=qmi` 强制 `proto/protov6 = none`，并设置
`dhcp.@dnsmasq[0].resolvfile='/tmp/resolv.conf'`（`proto none` 后 netifd 不再生成
`resolv.conf.auto`，dnsmasq 会返回 REFUSED）。验证：

```sh
route -n                              # default via <对端> dev wwan0
ping -c 3 223.5.5.5                   # 3 received
nslookup www.baidu.com 127.0.0.1
cat /sys/class/net/wwan0/qmi/raw_ip   # Y
```

> 若 `+CGACT: 1,1`、`AT+CGPADDR=1` 已返回地址，说明运营商侧数据通道已建立，
> 问题一定在 Linux 侧配置，不要再怀疑 SIM 或天线。

### 默认路由正常但 ping 不通

通常是 `raw_ip` 不是 `Y`（`qmi_wwan` 默认 802.3，而高通模块用 raw-ip/RMNET），
表现为只有广播噪声、`NETDEV WATCHDOG` 超时。`0002` 已在 `quectel-CM` 启动前写入
`Y`；手动验证：

```sh
ifconfig wwan0 down
echo Y > /sys/class/net/wwan0/qmi/raw_ip
```

### `pdp_type='ipv4v6'` 拨号死循环

电信 CGNAT 上 `-4 -6` 会失败：

```text
requestSetupDataCall QMUXResult = 0x1, QMUXError = 0xe
call_end_reason is 1009, type 6, verbose 38
```

改成 `-4` 立刻成功。`0003` 把默认值改为 `ip`；已配置过的设备需要手动改一次：

```sh
uci set qmodem.wwan.pdp_type='ip'
uci commit qmodem
```

代价是 WAN 侧没有公网 IPv6（只有 link-local，局域网仍有 ULA 前缀）。需要 IPv6 时
可单独试 `ipv6`，但那样没有 IPv4；当前取舍是优先保证 IPv4 稳定。

## 许可

QModem feed 为 MPL-2.0 且带非商业限制。qmodem 固件仅供本地使用，不要公开发布，
也不要挂到 ASU 服务上。
