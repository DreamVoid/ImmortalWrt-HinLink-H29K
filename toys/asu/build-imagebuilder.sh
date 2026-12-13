#!/usr/bin/env bash
# Build the ImageBuilder archive for the pinned ImmortalWrt version.
#
# Usage: toys/asu/build-imagebuilder.sh [--workdir DIR] [--out DIR]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK_DIR="${IMMORTALWRT_WORK_DIR:-$HOME/immortalwrt-h29k-official}"
OUT_DIR="$ROOT/artifacts/official"

while [ $# -gt 0 ]; do
	case "$1" in
	--workdir) WORK_DIR="${2:?}"; shift 2 ;;
	--workdir=*) WORK_DIR="${1#--workdir=}"; shift ;;
	--out) OUT_DIR="${2:?}"; shift 2 ;;
	--out=*) OUT_DIR="${1#--out=}"; shift ;;
	*) echo "unknown argument: $1" >&2; exit 1 ;;
	esac
done

BASE_DIR="$WORK_DIR/immortalwrt"
[ -d "$BASE_DIR/.git" ] || {
	echo "error: no ImmortalWrt tree at $BASE_DIR; run toys/scripts/build.sh first" >&2
	exit 1
}

# Drop Windows PATH entries; U-Boot/Make pass PATH unquoted and paths with
# spaces or parentheses break the build.
clean_path=""
IFS=':' read -r -a entries <<< "$PATH"
for p in "${entries[@]}"; do
	[ -z "$p" ] && continue
	[[ "$p" != /* ]] && continue
	[[ "$p" == /mnt/* ]] && continue
	clean_path="${clean_path:+$clean_path:}$p"
done
export PATH="$clean_path"

echo "==> building ImageBuilder"
if ! (cd "$BASE_DIR" && make target/imagebuilder/compile); then
	echo "note: top-level target failed, retrying via target/imagebuilder"
	(cd "$BASE_DIR" && make -C target/imagebuilder compile)
fi

TARGET_DIR="$BASE_DIR/bin/targets/rockchip/armv8"
TAR="$(ls -t "$TARGET_DIR"/*imagebuilder*.tar.zst 2>/dev/null | head -1 || true)"
[ -n "$TAR" ] || {
	echo "error: ImageBuilder archive not found in $TARGET_DIR" >&2
	exit 1
}

# The stock ImageBuilder only bundles base-files/kernel/libc and relies on the
# official target package feed for the rest. That feed does not contain our
# aic8800/RNDIS/option kmods, so bundle the full target package repository
# into the ImageBuilder archive. The ImageBuilder's apk command already adds
# "$(PACKAGE_DIR)/packages.adb" as a local repository.
PKG_DIR="$TARGET_DIR/packages"
if [ -d "$PKG_DIR" ]; then
	echo "==> bundling target packages from $PKG_DIR"
	TMP_IB="$(mktemp -d)"
	trap 'rm -rf "$TMP_IB"' EXIT
	tar --zstd -xf "$TAR" -C "$TMP_IB"
	IB_ROOT="$(find "$TMP_IB" -maxdepth 1 -type d -name 'immortalwrt-imagebuilder-*' | head -1)"
	[ -n "$IB_ROOT" ] || {
		echo "error: extracted ImageBuilder root not found" >&2
		exit 1
	}
	find "$PKG_DIR" -maxdepth 1 -type f \
		\( -name '*.apk' -o -name 'packages.adb' -o -name 'index.json' \) \
		-exec cp -f {} "$IB_ROOT/packages/" \;
	rm -f "$TAR"
	tar --zstd -cf "$TAR" -C "$TMP_IB" "$(basename "$IB_ROOT")"
fi

mkdir -p "$OUT_DIR"
cp -p "$TAR" "$OUT_DIR/"
[ -f "$TARGET_DIR/profiles.json" ] && cp -p "$TARGET_DIR/profiles.json" "$OUT_DIR/"
echo "==> $(basename "$TAR")"
