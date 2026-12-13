#!/usr/bin/env bash
# Overlay this device port onto an ImmortalWrt checkout.
#
# Usage: ./apply.sh <immortalwrt-dir>
#
# The repository mirrors the upstream tree, so applying it is a plain copy:
#   patches/*.patch   modified upstream files (device + U-Boot registration)
#   target/**         new files (board DTS, modem USB3 hook)
#   feeds.conf        generated from the tree's feeds.conf.default, video removed
#
# After this, build like any official ImmortalWrt device:
#   cp hinlink_h29k.config .config
#   make defconfig && make -j"$(nproc)"
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${1:?usage: apply.sh <immortalwrt-dir>}"
BASE_DIR="$(cd "$BASE_DIR" && pwd)"

[ -f "$BASE_DIR/rules.mk" ] || {
	echo "error: $BASE_DIR does not look like an OpenWrt/ImmortalWrt tree" >&2
	exit 1
}

case "$BASE_DIR" in
/mnt/*)
	cat >&2 <<'EOF'
error: the ImmortalWrt tree is on a Windows drive (/mnt/*), which OpenWrt
cannot build on. Its prerequisite check runs:

    rm -f test.*; touch test.fs; test ! -f test.FS

drvfs is case-insensitive, so this always fails with
"OpenWrt can only be built on a case-sensitive filesystem". Symlinks, exec
bits and build performance are also broken there.

Clone into the Linux filesystem instead, for example:

    git clone --depth 1 -b v25.12.2 https://github.com/immortalwrt/immortalwrt.git ~/immortalwrt
    /path/to/this/repo/apply.sh ~/immortalwrt
EOF
	exit 1
	;;
esac

if [ -d "$BASE_DIR/.git" ]; then
	echo "==> resetting files modified by patches"
	git -C "$BASE_DIR" checkout -- \
		target/linux/rockchip/image/armv8.mk \
		package/boot/uboot-rockchip/Makefile 2>/dev/null || true
fi

shopt -s nullglob
for p in "$ROOT"/patches/*.patch; do
	echo "==> applying $(basename "$p")"
	git -C "$BASE_DIR" apply --check "$p"
	git -C "$BASE_DIR" apply "$p"
done

echo "==> installing target files"
while IFS= read -r -d '' rel; do
	case "$rel" in
	*/etc/init.d/*) mode=0755 ;;
	*) mode=0644 ;;
	esac
	install -D -m "$mode" "$ROOT/$rel" "$BASE_DIR/$rel"
	echo "    $rel"
done < <(cd "$ROOT" && find target -type f -print0)

# Keep the upstream feed pins (^commit): a release tag is only reproducible
# with the feed revisions it was tested against. Pulling feed HEAD instead
# mixes in packages that expect a newer base tree.
echo "==> generating feeds.conf (drops the unpublished video feed)"
if [ -f "$BASE_DIR/feeds.conf.default" ]; then
	grep -vE '^[[:space:]]*src-git[[:space:]]+video([[:space:]]|$)' \
		"$BASE_DIR/feeds.conf.default" > "$BASE_DIR/feeds.conf"
else
	echo "warning: $BASE_DIR/feeds.conf.default not found" >&2
fi

echo "==> device layer applied"
echo
echo "next steps:"
echo "  cd $BASE_DIR"
echo "  cp $ROOT/hinlink_h29k.config .config"
echo "  make defconfig && make -j\"\$(nproc)\""
