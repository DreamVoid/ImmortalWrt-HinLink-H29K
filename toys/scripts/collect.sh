#!/usr/bin/env bash
# Copy rockchip/armv8 build artifacts into artifacts/<variant>/.
#
# Usage: toys/scripts/collect.sh [--workdir DIR] [--variant official|qmodem] [--out DIR]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VARIANT=official
WORK_DIR="${IMMORTALWRT_WORK_DIR:-$HOME/immortalwrt-h29k-$VARIANT}"
OUT_DIR=""

while [ $# -gt 0 ]; do
	case "$1" in
	--workdir) WORK_DIR="${2:?}"; shift 2 ;;
	--workdir=*) WORK_DIR="${1#--workdir=}"; shift ;;
	--variant) VARIANT="${2:?}"; shift 2 ;;
	--variant=*) VARIANT="${1#--variant=}"; shift ;;
	--out) OUT_DIR="${2:?}"; shift 2 ;;
	--out=*) OUT_DIR="${1#--out=}"; shift ;;
	*) echo "unknown argument: $1" >&2; exit 1 ;;
	esac
done

OUT_DIR="${OUT_DIR:-$ROOT/artifacts/$VARIANT}"
TARGET_DIR="$WORK_DIR/immortalwrt/bin/targets/rockchip/armv8"
[ -d "$TARGET_DIR" ] || {
	echo "error: no build output at $TARGET_DIR" >&2
	exit 1
}

mkdir -p "$OUT_DIR"
shopt -s nullglob
for f in \
	"$TARGET_DIR"/*.img.gz \
	"$TARGET_DIR"/*.manifest \
	"$TARGET_DIR"/*.buildinfo \
	"$TARGET_DIR"/sha256sums \
	"$TARGET_DIR"/profiles.json \
	"$TARGET_DIR"/*imagebuilder*.tar.zst; do
	[ -f "$f" ] && cp -p "$f" "$OUT_DIR/"
done

echo "==> artifacts in $OUT_DIR"
ls -1 "$OUT_DIR"
