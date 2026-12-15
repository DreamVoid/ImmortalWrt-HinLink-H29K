# qmodem 变体（本地自用）

该变体额外引入 `FUjr/QModem` feed 与 `luci-app-qmodem-next`，**不提交上游、不用于
ASU、不公开发布**。目录：

| 路径 | 说明 |
| --- | --- |
| `toys/qmodem/qmodem.config` | 镜像 seed |
| `toys/qmodem/feeds.qmodem.conf` | 追加到 `feeds.conf` 的 feed（固定 commit） |
| `toys/qmodem/patches/` | 针对 feed 的补丁（3 个：打包修复 + 2 个 uqmi 协议修正） |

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
| `0002-uqmi-tolerate-unknown-pin-status.patch` | `uqmi` 的 QMI 协议：厂商固件返回未知 `pin1_status` 时不再报 `PIN_STATUS_FAILED` 阻塞接口 |
| `0003-uqmi-default-static-ipv4.patch` | `uqmi` 的 QMI 协议：`dhcp` 未设置时按静态处理（IPv4 直接落在接口自己），只有显式 `dhcp=1` 才创建 DHCP 子接口 |

**不再给 `modem_dial.sh` 打补丁。** 之前的两份补丁（接口名 `2_1`→`wwan`、QMI 强制
`proto none` + 改 `dnsmasq` 上游、PDP 默认值改 `ip`）已全部删除：

- 它们把「重启后接口被改成不配置协议、LAN 必须手填 DNS」变成了固定行为；
  其根因是补丁自己，而不是 QModem。
- 参考实现 QuartzWrt 的 H29K 设备层同样**没有任何 qmodem 代码补丁**，只用原生
  qmodem + 自研前端，即通过 5G SA n78 拨号与联网验收。

接口名、`proto`、运营商 DNS 全部走 netifd 的 `proto qmi` / `proto mbim`（uqmi / umbim），
详见下文「常见问题」。若实测后确实需要最小改动，再单独加补丁，不要恢复旧的两份。

> 补丁是针对**锁定基座**（`toys/scripts/upstream.env` 里的 `IMMORTALWRT_COMMIT`）的。
> `umbim` / `uqmi` 属于基座仓库而不是 feed，无法单独换版本；升级基座后如果上游已经带上
> 这些修正，`build.sh` 的 `git apply` 会直接报错，按提示删掉对应补丁即可。
> 判断方式：
>
> ```sh
> grep -c 'PIN status unavailable' immortalwrt/package/network/utils/uqmi/files/lib/netifd/proto/qmi.sh   # 0002
> grep -c 'if \[ "$dhcp" != 1 \]' immortalwrt/package/network/utils/uqmi/files/lib/netifd/proto/qmi.sh      # 0003
> ```
>
> 有输出说明树里已有对应修改（已应用或上游已修）。

## 关键配置符号

`INCLUDE_*` 选项定义在 `luci-app-qmodem` 包里，符号前缀是
`CONFIG_PACKAGE_luci-app-qmodem_INCLUDE_*`；`luci-app-qmodem-next` 只依赖
`qmodem`，不会自动带上这些符号，必须在 seed 里显式写：

```text
CONFIG_PACKAGE_luci-app-qmodem_INCLUDE_generic-qmi-wwan=y
# CONFIG_PACKAGE_luci-app-qmodem_INCLUDE_vendor-qmi-wwan is not set
```

例外：`PACKAGE_qmodem_INCLUDE_SEAL` 属于 `qmodem` 包本身。

当前先按上面的上游 CI 同款（generic QMI）组合验证。若模组在该驱动下有稳定性问题，
再参考 QuartzWrt 的实测组合切换，并重新验证 USB3 枚举与驱动绑定：
`INCLUDE_vendor-qmi-wwan` + `INCLUDE_ADD_PCI_SUPPORT` +
`INCLUDE_ADD_MTK_T7XX_SUPPORT`（带出 `kmod-mtk-t7xx` + `umbim`）+
`INCLUDE_ADD_QFIREHOSE_SUPPORT`。

## 常见问题

### 静态资源 404 `/luci-static/resources/view/qmodem/overview.js`

上游安装段把 `htdocs/*` 复制到 `$(1)/www/`；当 `$(1)/www` 不存在时 `cp` 会把
`htdocs/luci-static` 展开成 `www/resources`。`0001` 补丁改为：

```make
$(INSTALL_DIR) $(1)/www/luci-static
$(CP) ./htdocs/luci-static/* $(1)/www/luci-static/
```

改完必须重建镜像，`--check-only` 不会重新安装包。

### 接口方式：用 netifd 的 QMI / MBIM 协议

OpenWrt 自带像 PPPoE 一样的专用接口类型，不需要复用 DHCP 客户端：

- `proto qmi`（`uqmi` 提供 `/lib/netifd/proto/qmi.sh`）
- `proto mbim`（`umbim` 提供 `/lib/netifd/proto/mbim.sh`，已在 seed 里）

它们自己完成拨号，并通过 `proto_add_ipv4_address` / `proto_add_dns_server` 把运营商
下发的地址、网关、DNS 上报 netifd，再由 netifd 写
`/tmp/resolv.conf.d/resolv.conf.auto`——dnsmasq 一行不用改；链路是 raw-ip 直通，没有
NAT。seed 已加入 `luci-proto-qmi` + `uqmi`。

使用步骤：

1. 关掉 QModem 的拨号，避免 quectel-CM 与 uqmi 抢同一个 `cdc-wdm`：

```sh
uci set qmodem.<模组段名>.enable_dial='0'
uci commit qmodem
/etc/init.d/qmodem_network restart
```

> 想彻底停掉 QModem 拨号时可以改全局开关：`uci set qmodem.main.enable_dial='0'`。
> `modem_scan` 只在新建模组段时写 `enable_dial=1`，已有段的取值不会被覆盖。

2. LuCI「网络 → 接口 → 添加新接口」：协议选 **QMI Cellular**，设备填
   `/dev/cdc-wdm0`，APN 填运营商（例：`ctnet`、`3gnet`），PDP 类型选
   `IPv4/IPv6` 或 `IPv4`，认证 `none`，按需设 metric；防火墙区域选 `wan`。
   模组如果跑在 MBIM 组合下，协议改选 **MBIM Cellular**（需额外装
   `luci-proto-mbim`，`umbim` 已在 seed 里），设备同样是 `/dev/cdc-wdm0`。
3. 新镜像已默认按静态处理 IPv4（`0003` 补丁），LuCI 建完接口就能直接用；
   只有你显式把 `dhcp` 设成 `1` 时才需要改回来：

```sh
uci set network.wwan.dhcp='0'
uci commit network
ifup wwan
```

4. 保存并应用，由 netifd 拉起。QModem 仍可用来查看信号/小区、收发短信和 AT 调试。

### 备选：MBIM 模式

镜像里同时装了 `luci-proto-mbim` + `umbim`，模组切到 MBIM 组合后可以直接用：

1. 在 QModem 的 AT 调试里切组合并等待重新枚举（QMI 为 `32`，MBIM 为 `30`）：

```text
AT+GTUSBMODE=30
```

2. `lsusb -t` 应看到 `Driver=cdc_mbim`，并出现 `/dev/cdc-wdm0` 与 `wwan0`。
3. LuCI 新建接口，协议选 **MBIM Cellular**，设备 `/dev/cdc-wdm0`，填 APN、
   认证 `none`、区域 `wan`。`dhcp` / `dhcpv6` 留空即可（默认 `auto`：用 MBIM
   上报的地址做静态子接口）。

与 QMI 路线的差别：

- `mbim.sh` 一定把地址放在动态子接口 `<接口>_4` / `<接口>_6` 上（`proto static`，
  地址和 DNS 来自 MBIM 配置），父接口只负责拨号；这两个子接口不可在 LuCI 编辑。
  所以 MBIM 拿不到"接口自身持有 IPv4"的形态，这是协议实现决定的。
- **运营商 DNS**: 本仓库锁定版本的 `mbim.sh` 只在 `dhcp=1` 时把 DNS 塞给子接口
  （`[ "$dhcp" != 1 ] || { ... }` 写反了），纯静态子接口因此没有 DNS。
  因此在 MBIM 下**建议启用 DHCP**，由租约提供运营商 DNS：

```sh
uci set network.wwan.dhcp='1'
uci set network.wwan.dhcpv6='1'
uci commit network
ifup wwan
```

  上游 master 已修正这个问题（把 `ipv4dnsserver` / `ipv6dnsserver` 上报到父接口，
  静态子接口也能用），升级基座后静态模式会自动可用，本仓库不再为此单独维护补丁。
- `umbim` 的 PIN 检查只看 `umbim pinstate` 的退出码（`2` 才算需要 PIN），
  厂商返回未知值不会误判，因此 MBIM 模式**不需要** `0002` 补丁；`0002`/`0003`
  只作用于 `qmi.sh`，在 MBIM 下不生效也不冲突。
- 切回 QMI 时把组合改回 `AT+GTUSBMODE=32` 即可。

### 为什么不要用 QModem 拨号 + `proto dhcp`

QModem 的 `quectel-CM` 会自己 `ip addr/route add` 并处理 DNS，netifd 的 `proto dhcp`
又会同时在同一设备上跑 `udhcpc`，两者争抢地址、默认路由和接口状态，表现为
「模组侧有 IP、路由器侧没有」或路由反复丢失。

另外，DHCP 租约取决于模组：部分 Fibocom 固件在 **QMI 数据面建立后**会自己提供 DHCP
服务（下一节有判断方法），此时 `udhcpc` 能拿到地址；但这属于厂商行为，不能当作通用前提。
ECM/NCM/RNDIS 模式下模组也会提供 DHCP，但那会做 NAT（主机拿到 `192.168.225.x`，
运营商地址留在模组内部）。

`proto qmi` / `proto mbim` 的做法是把 QMI/MBIM 的应答直接当作地址/DNS 上报给 netifd，
不依赖链路上有没有 DHCP，也不会有两套拨号互相干扰。

### QMI 接口报 `PIN_STATUS_FAILED`

`qmi.sh` 先用 `--get-pin-status` 读 `pin1_status`，只认
`disabled` / `blocked` / `not_verified` / `verified` 四种值，其它值一律进默认分支，
报 `PIN_STATUS_FAILED` 并 `proto_block_restart`，接口就卡住了。部分 Fibocom 固件
即使卡没有开 PIN 锁也会返回 `unknown` 之类的值，于是被误判。

`0002-uqmi-tolerate-unknown-pin-status.patch` 改成：

- 遇到无法识别的值时先回退到 `--uim-get-sim-state` 再判断；
- 两个服务都给不出可识别值时只打印
  `PIN status unavailable (...), continuing`，不再阻塞接口（卡确实需要 PIN 时，
  后续数据拨号会报出更明确的错误）。

确认厂商实际返回值：

```sh
uqmi -d /dev/cdc-wdm0 --get-pin-status
uqmi -d /dev/cdc-wdm0 --uim-get-sim-state
```

> 不要用"随便填一个 PIN"来绕过：只有 `pin1_status` 为 `not_verified` 时 `pincode`
> 才会被使用，未知状态根本走不到验证分支，仍然报 `PIN_STATUS_FAILED`；而如果状态确实
> 是 `not_verified`，错误的 PIN 会消耗 SIM 的验证次数，连续失败会被 PUK 锁卡。

### `wwan_4` / `wwan_6` 子接口（对应 PPPoE 的「获取 IPv6 地址」）

`qmi.sh` 有两个与 PPPoE 类似的开关，都是上游 UCI 选项，**不需要改源码**：

| 选项 | 行为 |
| --- | --- |
| `dhcp` | `1` 时把 IPv4 交给不可编辑的 `<接口>_4`（`proto dhcp`）；未设置或 `0` 时 IPv4 直接写在接口自身（`0003` 补丁把“未设置”也归为后者） |
| `dhcpv6` | `1` 时创建动态子接口 `<接口>_6`（`proto dhcpv6`，`ifname @<接口>`），机制与 PPPoE 高级设置里「获取 IPv6 地址：自动」相同；不写或 `0` 时 IPv6 直接写在接口自身 |

LuCI 的 QMI 表单没有暴露这两个选项，所以建好接口后用 uci 补上：

```sh
uci set network.wwan.dhcp='0'
uci set network.wwan.dhcpv6='0'
uci commit network
ifup wwan
```

注意：PPPoE 的 `_6` 能拿到地址，是因为 PPP 链路上确实有 DHCPv6 服务；QMI raw-ip 链路上
没有 DHCPv6，`dhcpv6=1` 只会多出一个拿不到租约的子接口。推荐上边两行都写 `0`，
让 IPv4（以及 PDP 含 v6 时的 IPv6）都落在 `wwan` 自己身上。

补充：部分 Fibocom 固件在 QMI 数据面建立之后**会在链路上自带 DHCP 服务**，此时
`dhcp=1` 生成的 `<接口>_4` 能拿到地址，手工再建一个 DHCP 接口也会拿到同一个地址——
因为它们共享同一个 netdev/MAC 和同一份租约。判断是否为真 DHCP：

```sh
ubus call network.interface.wwan_4 status | grep -E 'dhcpserver|leasetime|ipv4-address'
logread | grep -i udhcpc
```

`dhcpserver` 非空、`logread` 里出现 `udhcpc: lease of ... obtained from ...` 就是真 DHCP。
注意 DHCP 只有在 `wwan`（`proto qmi`）把数据拨号拉起来之后才可用；单独建一个 DHCP
接口、没有上层 QMI 拨号时是拿不到地址的。

### 手动创建子接口（取代自动 `_4` / `_6`）

自动子接口是 netifd 用 `ubus call network add_dynamic` 建的动态接口，不在 UCI 里、
不能编辑。但它会把父接口的防火墙区域写进自己的配置（`fw3 -q network wwan`，
firewall4 自带 `fw3 -> fw4` 兼容），**所以只要把 `wwan` 加进 `wan` 区域，
`_4`/`_6` 自动就在 `wan` 里**，不需要（也无法）单独添加。

如果你要完全手动、可编辑的子接口（就像给 PPPoE 手建 DHCPv6 别名）：

1. 先关掉 QMI 的自动子接口：`option dhcp '0'`（新镜像默认）与 `option dhcpv6 '0'`，
   让 IPv4/IPv6 都落在 `wwan` 自身；MBIM 做不到这点（`mbim.sh` 总是创建 `_4`/`_6`）。
2. 手动建别名接口（`config alias`，父接口用 `option interface`）：

```sh
uci set network.wwan6=alias
uci set network.wwan6.interface='wwan'
uci set network.wwan6.proto='dhcpv6'
uci set network.wwan6.reqaddress='try'
uci set network.wwan6.reqprefix='auto'
uci commit network
# 加进 wan 区域（先确认 zone 名，下面的 [1] 按实际索引调整）
uci add_list firewall.@zone[1].network='wwan6'
uci commit firewall
/etc/init.d/firewall reload
```

3. 注意：DHCPv6 别名只有在链路上真有 DHCPv6 服务时才能拿到地址/前缀。QMI 的
   IPv6 与 PD 是 QMI WDS 直接下发的（落在 `wwan` 上），`odhcp6c` 可能收不到应答，
   用 `logread -e odhcp6c` 验证；若要给 LAN 下发前缀，优先让 netifd 从 `wwan` 的
   前缀做分配（`lan` 的 `ip6assign`），或使用 `dhcpv6=1` 的自动 `_6`
   （`extendprefix 1`，RFC 7278）。
`wwan_4` 在本链路上永远不会拿到地址，也不要再手工建同名别名接口——那只是 `dhcp`
误开时的副产物。

### APN 必须填写

APN 为空时 PDP 无法激活，表现是「拨号了但拿不到地址」。使用 `proto qmi` 时 APN 填在
该接口的配置里（LuCI 的 QMI 表单）；继续用 QModem 拨号时则填在「QModem → 拨号配置」。
APN 属于设备配置，不写进镜像。

### 从旧镜像迁移

旧补丁会写 UCI，升级后手工清理一次：

```sh
uci -q delete dhcp.@dnsmasq[0].resolvfile && uci commit dhcp
uci -q delete network.2_1
uci -q delete network.2_1v6
uci -q delete network.wwan          # 旧补丁/旧拨号建的段
uci -q delete network.wwan6
uci set qmodem.<模组段名>.enable_dial='0'
uci commit qmodem
/etc/init.d/qmodem_network restart
```

然后按上文新建 `wwan`（`proto qmi`，设备 `/dev/cdc-wdm0`）。拨号交给 netifd 后，
QModem 不再创建或改写 `network.*`，「重启被改成不配置协议」的问题不会再出现。

### 验证拨号与 DNS

```sh
ubus call network.interface.wwan status      # "proto": "qmi"，dns-server 非空
ip -4 addr show wwan0                        # 运营商地址，不是 192.168.225.x
cat /tmp/resolv.conf.d/resolv.conf.auto      # 含运营商 DNS
route -n                                     # default via <对端> dev wwan0
ping -c 3 223.5.5.5
nslookup www.baidu.com 127.0.0.1             # LAN 未填 DNS 也应成功
logread -e netifd | tail -20
```

### 拨号失败时的排查顺序

1. `lsusb -t` 确认模组跑在 5000M（冷启动由 `78-h29k-modem-usb3` 复位），
   `dmesg | grep -iE 'qmi_wwan|cdc_mbim|t7xx'` 看驱动绑定与 `cdc-wdm0` 是否出现。
2. `uqmi -d /dev/cdc-wdm0 --get-device-operating-mode`、`--get-current-settings`
   检查 QMI 通道是否可用、运营商是否已经分配地址。
3. `AT+CPIN?`、`AT+CSQ`、`AT+COPS?` 确认 SIM 与网络注册——SIM/天线接触不良时先怀疑硬件。
4. `ifup wwan` 后看 `logread -e netifd`；确认 QModem 的 `enable_dial` 已置 0，
   没有 quectel-CM 抢同一个 `cdc-wdm`。

### PDP 类型按设备单独设置

`pdp_type` 是运行时配置，页面默认 `IPv4/IPv6`。若某张卡在 `ipv4v6` 下 `-4 -6` 失败
（`call_end_reason is 1009`），只针对该设备改成 `ip`：

```sh
uci set qmodem.<模组段名>.pdp_type='ip'
uci commit qmodem
```

代价是 WAN 侧没有公网 IPv6。仓库不再用补丁改这个默认值。

## 许可

QModem feed 为 MPL-2.0 且带非商业限制。qmodem 固件仅供本地使用，不要公开发布，
也不要挂到 ASU 服务上。
