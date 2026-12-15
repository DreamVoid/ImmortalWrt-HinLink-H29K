#!/usr/bin/env bash
# Optional one-shot wrapper around the standard ImmortalWrt build flow.
#
# Usage: toys/scripts/build.sh [--variant official|qmodem] [--workdir DIR]
#                              [--jobs N] [--no-download] [--check-only]
#                              [--ccache]
#
# It only automates what the documentation asks you to do by hand:
#   git clone --depth 1 -b <tag>  ->  ./apply.sh  ->  feeds update/install
#   ->  cp <seed> .config  ->  make defconfig  ->  make -jN
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="$ROOT/toys/scripts/upstream.env"
VARIANT="official"
WORK_DIR=""
JOBS="${JOBS:-$(nproc)}"
DO_DOWNLOAD=1
CHECK_ONLY=0
USE_CCACHE=0

usage() {
	sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
	exit 1
}

while [ $# -gt 0 ]; do
	case "$1" in
	--variant) VARIANT="${2:?--variant needs official|qmodem}"; shift 2 ;;
	--variant=*) VARIANT="${1#--variant=}"; shift ;;
	--workdir) WORK_DIR="${2:?--workdir needs a path}"; shift 2 ;;
	--workdir=*) WORK_DIR="${1#--workdir=}"; shift ;;
	--jobs) JOBS="${2:?--jobs needs a number}"; shift 2 ;;
	--jobs=*) JOBS="${1#--jobs=}"; shift ;;
	--no-download) DO_DOWNLOAD=0; shift ;;
	--check-only) CHECK_ONLY=1; shift ;;
	--ccache) USE_CCACHE=1; shift ;;
	-h | --help) usage ;;
	*) echo "unknown argument: $1" >&2; usage ;;
	esac
done

case "$VARIANT" in
official) SEED="$ROOT/hinlink_h29k.config" ;;
qmodem) SEED="$ROOT/toys/qmodem/qmodem.config" ;;
*)
	echo "error: variant must be official or qmodem" >&2
	exit 1
	;;
esac

if [ -z "$WORK_DIR" ]; then
	WORK_DIR="${IMMORTALWRT_WORK_DIR:-$HOME/immortalwrt-h29k-$VARIANT}"
fi
BASE_DIR="$WORK_DIR/immortalwrt"

# shellcheck disable=SC1090
set -a
. "$ENV_FILE"
set +a

if grep -qi microsoft /proc/version 2>/dev/null && [[ "$WORK_DIR" == /mnt/* ]]; then
	echo "error: WSL build directory must not be under /mnt/*; set --workdir to a Linux path" >&2
	exit 1
fi

# Drop Windows PATH entries (spaces / parentheses break U-Boot's unquoted
# `PATH=...` and the ImageBuilder shell commands).
clean_path=""
IFS=':' read -r -a entries <<< "$PATH"
for p in "${entries[@]}"; do
	[ -z "$p" ] && continue
	[[ "$p" != /* ]] && continue
	[[ "$p" == /mnt/* ]] && continue
	clean_path="${clean_path:+$clean_path:}$p"
done
if [ "$clean_path" != "$PATH" ]; then
	echo "note: dropped /mnt/* from PATH; plain make needs the same (docs/troubleshooting.md #1)"
fi
export PATH="$clean_path"

for cmd in git make gcc g++ flex bison m4 unzip rsync wget python3 zstd file libtoolize node time; do
	command -v "$cmd" >/dev/null || {
		echo "error: missing $cmd; run toys/scripts/setup-wsl.sh" >&2
		exit 1
	}
done
python3 -c 'import elftools' >/dev/null 2>&1 || {
	echo "error: missing python3-pyelftools; run toys/scripts/setup-wsl.sh" >&2
	exit 1
}
if readlink -f "$(command -v awk)" | grep -q mawk; then
	echo "error: awk points to mawk; switch to gawk" >&2
	exit 1
fi

mkdir -p "$WORK_DIR"
echo "==> base: ${IMMORTALWRT_REPO} ${IMMORTALWRT_REF} (${IMMORTALWRT_COMMIT})"
echo "==> workdir: $WORK_DIR"

if [ -d "$BASE_DIR/.git" ]; then
	git -C "$BASE_DIR" fetch --depth 1 origin \
		"+refs/tags/${IMMORTALWRT_REF}:refs/tags/${IMMORTALWRT_REF}"
	git -C "$BASE_DIR" checkout -f "$IMMORTALWRT_REF"
else
	git clone --depth 1 --branch "$IMMORTALWRT_REF" \
		"https://github.com/${IMMORTALWRT_REPO}.git" "$BASE_DIR"
fi

actual="$(git -C "$BASE_DIR" rev-parse HEAD)"
if [ "$actual" != "$IMMORTALWRT_COMMIT" ]; then
	echo "warning: HEAD ${actual} differs from pinned ${IMMORTALWRT_COMMIT}" >&2
fi

echo "==> applying device layer"
bash "$ROOT/apply.sh" "$BASE_DIR"

if [ "$VARIANT" = "qmodem" ]; then
	echo "==> adding qmodem feed"
	cat "$ROOT/toys/qmodem/feeds.qmodem.conf" >> "$BASE_DIR/feeds.conf"
fi

# A previous build may have left feeds/video, feeds/video.index and
# package/feeds/video behind. include/feeds.mk builds FEEDS_AVAILABLE from
# feeds.conf and package/feeds/*, so prune every feed that is no longer
# declared before updating. Otherwise a stale video feed still ends up in
# /etc/apk/repositories.d/distfeeds.list.
echo "==> pruning feeds removed from feeds.conf"
for feed_dir in "$BASE_DIR"/feeds/*; do
	[ -d "$feed_dir" ] || continue
	feed_name="${feed_dir##*/}"
	case "$feed_name" in
	*.tmp | base) continue ;;
	esac
	if ! grep -qE "^[[:space:]]*src-[^ ]+[[:space:]]+${feed_name}([[:space:]]|$)" \
		"$BASE_DIR/feeds.conf"; then
		echo "    removing stale feed: $feed_name"
		rm -rf "$feed_dir" "$BASE_DIR/feeds/$feed_name".* \
			"$BASE_DIR/package/feeds/$feed_name"
	fi
done

(cd "$BASE_DIR" && ./scripts/feeds update -a && ./scripts/feeds install -a)

if [ "$VARIANT" = "qmodem" ]; then
	echo "==> applying qmodem feed patches"
	shopt -s nullglob
	for qmodem_patch in "$ROOT"/toys/qmodem/patches/*.patch; do
		if git -C "$BASE_DIR" apply --check "$qmodem_patch" 2>/dev/null; then
			git -C "$BASE_DIR" apply "$qmodem_patch"
		elif git -C "$BASE_DIR" apply --check --reverse "$qmodem_patch" 2>/dev/null; then
			echo "    already applied: $(basename "$qmodem_patch")"
		else
			echo "error: qmodem patch does not apply: $qmodem_patch" >&2
			exit 1
		fi
	done
fi

echo "==> configure ($VARIANT)"
cp "$SEED" "$BASE_DIR/.config"
if [ "$USE_CCACHE" = 1 ]; then
	echo "==> enabling ccache (cache dir: $BASE_DIR/.ccache)"
	echo "CONFIG_CCACHE=y" >> "$BASE_DIR/.config"
fi
(cd "$BASE_DIR" && make defconfig)

echo "==> Gate A: seed lines preserved in .config"
missing=0
while IFS= read -r line || [ -n "$line" ]; do
	stripped="${line#"${line%%[![:space:]]*}"}"
	[ -z "$stripped" ] && continue
	case "$stripped" in
	'# CONFIG_'*' is not set') ;;
	'#'*) continue ;;
	esac
	stripped="$(printf '%s' "$stripped" | sed -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//')"
	[ -z "$stripped" ] && continue
	if ! grep -qxF "$stripped" "$BASE_DIR/.config"; then
		echo "FAIL(Gate A): $stripped" >&2
		missing=$((missing + 1))
	fi
done < "$SEED"
[ "$missing" -eq 0 ] || {
	echo "error: $missing seed lines were dropped" >&2
	exit 1
}

if [ "$CHECK_ONLY" = 1 ]; then
	echo "==> check-only: patch, feeds and Gate A passed"
	exit 0
fi

if [ "$DO_DOWNLOAD" = 1 ]; then
	echo "==> download"
	(cd "$BASE_DIR" && make download -j"$JOBS")
fi

echo "==> build"
(cd "$BASE_DIR" && make -j"$JOBS")

echo "==> collect"
bash "$ROOT/toys/scripts/collect.sh" --workdir "$WORK_DIR" --variant "$VARIANT"
echo "==> done: $ROOT/artifacts/$VARIANT"
