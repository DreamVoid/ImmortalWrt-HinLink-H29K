#!/usr/bin/env bash
# Verify image, manifest, profiles and optional ImageBuilder output.
#
# Usage: toys/scripts/verify.sh [--workdir DIR] [--variant official|qmodem] [--artifacts DIR]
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
	--artifacts) OUT_DIR="${2:?}"; shift 2 ;;
	--artifacts=*) OUT_DIR="${1#--artifacts=}"; shift ;;
	*) echo "unknown argument: $1" >&2; exit 1 ;;
	esac
done

OUT_DIR="${OUT_DIR:-$ROOT/artifacts/$VARIANT}"
# build.sh keeps the tree at <workdir>/immortalwrt; a manual clone is used as is.
if [ -d "$WORK_DIR/immortalwrt" ]; then
	TREE_DIR="$WORK_DIR/immortalwrt"
else
	TREE_DIR="$WORK_DIR"
fi
TARGET_DIR="$TREE_DIR/bin/targets/rockchip/armv8"

fail() { echo "FAIL: $*" >&2; exit 1; }

shopt -s nullglob
images=("$OUT_DIR"/*hinlink_h29k*squashfs-sysupgrade.img.gz)
[ "${#images[@]}" -gt 0 ] || fail "no H29K squashfs sysupgrade image in $OUT_DIR"
echo "OK image: ${images[0]}"

manifests=("$OUT_DIR"/*.manifest)
[ "${#manifests[@]}" -gt 0 ] || fail "no manifest in $OUT_DIR"
manifest="${manifests[0]}"
echo "OK manifest: $manifest"

# Device packages come from DEVICE_PACKAGES in patches/0001 and must always be
# present once the device profile is selected.
for pkg in kmod-aic8800-sdio aic8800-sdio-firmware wpad-openssl \
	kmod-usb-net-rndis kmod-usb-serial-option \
	kmod-usb-net-qmi-wwan kmod-usb-net-cdc-mbim umbim; do
	grep -qE "^${pkg}([[:space:]]|$)" "$manifest" || fail "missing package: $pkg"
done
echo "OK device package set"

# The ASU client is an optional extra (toys/seed/extras.config), not an
# ImmortalWrt default, so only report it.
for pkg in luci-app-attendedsysupgrade owut; do
	if grep -qE "^${pkg}([[:space:]]|$)" "$manifest"; then
		echo "OK ASU client: $pkg"
	else
		echo "note: $pkg not in image (add toys/seed/extras.config for the ASU client)"
	fi
done

if [ "$VARIANT" = "official" ]; then
	if grep -qE '^(qmodem|luci-app-qmodem-next|quartz-)' "$manifest"; then
		fail "official manifest contains qmodem/quartz packages"
	fi
	echo "OK no qmodem/quartz packages"
else
	for pkg in qmodem luci-app-qmodem-next; do
		grep -qE "^${pkg}([[:space:]]|$)" "$manifest" || fail "missing package: $pkg"
	done
	if grep -qE '^quartz-' "$manifest"; then
		fail "qmodem manifest contains quartz packages"
	fi
	echo "OK qmodem package set"
fi

profiles="$OUT_DIR/profiles.json"
[ -f "$profiles" ] || profiles="$TARGET_DIR/profiles.json"
[ -f "$profiles" ] || fail "profiles.json not found"
python3 - "$profiles" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
if "hinlink_h29k" not in data.get("profiles", {}):
    raise SystemExit("FAIL: hinlink_h29k missing from profiles.json")
print("OK profile: hinlink_h29k")
PY

ibs=("$OUT_DIR"/*imagebuilder*.tar.zst)
if [ "${#ibs[@]}" -gt 0 ]; then
	echo "OK ImageBuilder: ${ibs[0]}"
elif [ "$VARIANT" = "official" ]; then
	echo "note: ImageBuilder archive not present (run toys/asu/build-imagebuilder.sh)"
fi
