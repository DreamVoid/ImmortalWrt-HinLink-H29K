#!/usr/bin/env bash
# Generate a PR-ready git format-patch containing DTS + Makefile registration.
#
# Usage: toys/scripts/make-upstream-patch.sh [--out FILE]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/artifacts/0001-rockchip-add-hinlink-h29k.patch"

while [ $# -gt 0 ]; do
	case "$1" in
	--out) OUT="${2:?}"; shift 2 ;;
	--out=*) OUT="${1#--out=}"; shift ;;
	*) echo "unknown argument: $1" >&2; exit 1 ;;
	esac
done

# shellcheck disable=SC1090
set -a
. "$ROOT/toys/scripts/upstream.env"
set +a

TMP="$(mktemp -d)"
CHECK="$(mktemp -d)"
trap 'rm -rf "$TMP" "$CHECK"' EXIT

echo "==> cloning ${IMMORTALWRT_REF}"
git clone --depth 1 --branch "$IMMORTALWRT_REF" \
	"https://github.com/${IMMORTALWRT_REPO}.git" "$TMP"

install -D -m 0644 \
	"$ROOT/target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/rk3528-h29k.dts" \
	"$TMP/target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/rk3528-h29k.dts"

git -C "$TMP" apply "$ROOT/patches/0001-rockchip-register-hinlink-h29k.patch"
git -C "$TMP" add -A
git -C "$TMP" \
	-c user.name="QuartzWrt Builder" \
	-c user.email="builder@quartzwrt.invalid" \
	commit -s -m "rockchip: add support for HINLINK H29K"

mkdir -p "$(dirname "$OUT")"
git -C "$TMP" format-patch -1 --stdout > "$OUT"

echo "==> validating generated patch against a clean tree"
git clone --depth 1 --branch "$IMMORTALWRT_REF" \
	"https://github.com/${IMMORTALWRT_REPO}.git" "$CHECK"
git -C "$CHECK" apply --check "$OUT"

echo "==> $OUT"
