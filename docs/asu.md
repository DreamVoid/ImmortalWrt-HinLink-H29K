# 自托管 ASU（可选）

官方 ASU 服务器是 `https://sysupgrade.kyarucloud.moe` 与
`https://sysupgrade.immortalwrt.org`。在 H29K 合入上游、或手上没有满足官方最低配置
的主机之前，可以选择下面两条自托管路线。两条路线对外 URL 相同，切换只改 DNS /
反代目标。

## 客户端设置

```uci
config server 'server'
    option url 'https://asu.example.com'
```

仓库提供模板 `toys/asu/server/99-asu-server.in`（`@ASU_DOMAIN@` 占位）。手动安装：

```sh
sed "s|@ASU_DOMAIN@|asu.example.com|g" toys/asu/server/99-asu-server.in \
  > immortalwrt/files/etc/uci-defaults/99-asu-server
chmod 0755 immortalwrt/files/etc/uci-defaults/99-asu-server
```

`files/` 是 OpenWrt 的 rootfs overlay，`make` 时会自动叠加。

> 镜像默认不包含 ASU 客户端（与官方 ImmortalWrt 行为一致）。需要 `owut` /
> `luci-app-attendedsysupgrade` 时，在编固件前追加：
> `cat toys/seed/extras.config >> .config && make defconfig`。

## 路线 B — GitHub Actions + relay（当前默认）

适合低配主机（<2 核 / <2 GiB / <50 GiB）。三块：

1. **ImageBuilder（需要自己生成与托管）**：本仓库的 CI 只上传 artifact，不发布
   release。用 `toys/asu/build-imagebuilder.sh --workdir ~/immortalwrt` 生成
   `artifacts/official/immortalwrt-imagebuilder-*.tar.zst`，放到对象存储或自己的
   release，再把地址写进仓库变量 `ASU_IMAGEBUILDER_URL`（支持 `{version}` 占位）；
2. `asu-build` workflow：由 relay 通过 `repository_dispatch` 触发，下载上面那个
   ImageBuilder 跑 `make image PROFILE=hinlink_h29k`（未设置变量时回退到
   `v<version>` release asset）；
3. `toys/asu/relay/`：实现 ASU API 子集，SQLite 存状态，本地 `store/` 缓存镜像。

relay 的 `overview` 默认从本仓库的 `v<version>` release 发现版本；不发布 release
时只会返回 `ASU_DEFAULT_VERSION`，手动改这个变量即可。

`asu-build.yml` 默认放在 `toys/workflows/`（GitHub 不会执行，因为自托管 ASU 是可选功能）。
启用时：

```sh
git mv toys/workflows/asu-build.yml .github/workflows/
```

Route B 需要的仓库配置：

| 类型 | 名称 | 用途 |
| --- | --- | --- |
| secret | `ASU_RELAY_CALLBACK_URL` | relay 地址，含 `/t/<token>` |
| secret | `ASU_RELAY_TOKEN` | 回调时 `X-Relay-Token` |

relay 自身需要 fine-grained token：`actions: read`（查 run、下 artifact）+
`contents: write`（发 `repository_dispatch`），以 `GITHUB_TOKEN` 注入，不要下发到路由器。

### relay 环境变量

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `GITHUB_REPOSITORY` | — | `owner/repo` |
| `GITHUB_TOKEN` | — | 上面的 token |
| `GITHUB_API_URL` | `https://api.github.com` | 兼容 GHE |
| `ASU_OFFICIAL_SERVER` | `https://sysupgrade.kyarucloud.moe` | 代理 revision 元数据 |
| `ASU_UPSTREAM` | `https://downloads.immortalwrt.org` | overview 返回的元数据基址 |
| `ASU_ALLOWED_PROFILE` | `hinlink_h29k` | 只允许该 profile |
| `ASU_ALLOWED_TARGET` | `rockchip/armv8` | 只允许该 target |
| `ASU_VERSION_PATTERN` | `^25\.12\.\d+$` | 版本白名单 |
| `ASU_DEFAULT_VERSION` | `25.12.2` | 查不到 release 时的兜底 |
| `ASU_MAX_PACKAGES` / `ASU_MAX_DEFAULTS` | `200` / `4096` | 请求上限 |
| `ASU_ACCESS_TOKEN` | 空 | 设置后路由在 `/t/<token>` 下 |
| `ASU_STORE_DIR` / `ASU_DB_PATH` | `./store` / `./asu-relay.db` | 状态与缓存 |

### 运行

```sh
cd toys/asu/relay
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
export GITHUB_REPOSITORY=owner/repo GITHUB_TOKEN=... ASU_ACCESS_TOKEN=change-me
python app.py
```

或容器：

```sh
docker build -t asu-relay .
docker run --rm -p 127.0.0.1:8000:8000 \
  -e GITHUB_REPOSITORY=owner/repo -e GITHUB_TOKEN=... \
  -e ASU_ACCESS_TOKEN=change-me -v "$PWD/data:/data" asu-relay
```

只把 `127.0.0.1:8000` 通过反代暴露：

```nginx
location / {
    proxy_pass http://127.0.0.1:8000;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_read_timeout 300s;
}
```

### 限制

- Actions 排队 + ImageBuilder 构建通常 3–10 分钟，`owut` 可能超时，重试即可；
- `overview` 的版本来自已发布的 `v<version>` release（缓存 5 分钟），发布后自动可见；
- 只接受 `hinlink_h29k` / `rockchip/armv8` / 官方包；
- 镜像存本地，磁盘紧张时定期清理或接 R2/S3。

## 路线 A — 标准 ASU 服务器

官方最低配置：2 核 / 2 GiB / 50 GiB；推荐 4 核 / 4 GiB / 200 GiB。

```sh
git clone https://github.com/immortalwrt/asu.git upstream
# 编辑 asu.toml：upstream_url、base_container、启用的分支
podman network create asu-build
ln -sf /run/user/$(id -u)/podman/podman.sock podman.sock
systemctl --user enable --now podman.socket
podman-compose -f toys/asu/server/podman-compose.yml up -d
```

`toys/asu/server/` 下的 `asu.toml`、`Caddyfile`、`podman-compose.yml` 是参考配置，
只覆盖 `upstream_url`、`base_container` 与启用的分支，其余保持官方 schema。

### 元数据覆盖层

```sh
toys/asu/gen-asu-metadata.sh \
  --profiles immortalwrt/bin/targets/rockchip/armv8/profiles.json \
  --version 25.12.2 \
  --out asu-meta
```

输出 `asu-meta/releases/<version>/targets/rockchip/armv8/profiles.json` 与
`asu-meta/.versions.json`。把 `asu-meta/` 挂到 `/srv/asu-meta`（或改 `Caddyfile`），
其余路径（包索引、镜像、旧 profiles）反代到 `downloads.immortalwrt.org`。

ImageBuilder 容器由 `toys/asu/build-imagebuilder.sh` + `build-container.sh` 生成：

```sh
toys/asu/build-imagebuilder.sh --workdir $HOME/immortalwrt-h29k-official
toys/asu/build-container.sh --tar artifacts/official/*imagebuilder*.tar.zst \
  --tag ghcr.io/<owner>/immortalwrt-imagebuilder:rockchip-armv8-v25.12.2 --push
```

`build-imagebuilder.sh` 会把 `bin/targets/rockchip/armv8/packages/` 里的 target 包
（AIC8800 / RNDIS / option 等）一起打进归档，按需编译时不依赖官方 kmod 源。

## 切回官方服务器

H29K 的 PR 合入、官方镜像与 ImageBuilder 发布后，把客户端 URL 改为
`https://sysupgrade.kyarucloud.moe` 或 `https://sysupgrade.immortalwrt.org`，
然后停掉自托管服务。
