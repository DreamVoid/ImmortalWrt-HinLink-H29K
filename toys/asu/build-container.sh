#!/usr/bin/env bash
# Build (and optionally push) a GHCR ImageBuilder container consumed by ASU.
#
# The official ImmortalWrt ImageBuilder container provides the toolchain/user;
# we replace /builder with the ImageBuilder built from this device tree.
#
# Usage: toys/asu/build-container.sh --tar <imagebuilder.tar.zst> \
#          [--tag ghcr.io/owner/immortalwrt-imagebuilder:rockchip-armv8-v25.12.2] \
#          [--push]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck disable=SC1090
set -a
. "$ROOT/toys/scripts/upstream.env"
set +a

TAR=""
TAG=""
PUSH=0

while [ $# -gt 0 ]; do
	case "$1" in
	--tar) TAR="${2:?}"; shift 2 ;;
	--tar=*) TAR="${1#--tar=}"; shift ;;
	--tag) TAG="${2:?}"; shift 2 ;;
	--tag=*) TAG="${1#--tag=}"; shift ;;
	--push) PUSH=1; shift ;;
	*) echo "unknown argument: $1" >&2; exit 1 ;;
	esac
done

[ -n "$TAR" ] && [ -f "$TAR" ] || {
	echo "error: --tar is required" >&2
	exit 1
}

if [ -z "$TAG" ]; then
	OWNER="${GHCR_OWNER:-owner}"
	TAG="ghcr.io/${OWNER}/immortalwrt-imagebuilder:rockchip-armv8-${IMMORTALWRT_REF}"
fi

BASE_IMAGE="${ASU_BASE_IMAGE:-ghcr.io/immortalwrt/imagebuilder:rockchip-armv8-${IMMORTALWRT_REF}}"
ENGINE="${CONTAINER_ENGINE:-}"
if [ -z "$ENGINE" ]; then
	if command -v docker >/dev/null; then
		ENGINE=docker
	elif command -v podman >/dev/null; then
		ENGINE=podman
	else
		echo "error: docker or podman is required" >&2
		exit 1
	fi
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$TAR" "$TMP/imagebuilder.tar.zst"

cat > "$TMP/Dockerfile" <<EOF
FROM ${BASE_IMAGE}
USER root
COPY imagebuilder.tar.zst /tmp/imagebuilder.tar.zst
RUN rm -rf /builder/* \\
 && tar --zstd -xf /tmp/imagebuilder.tar.zst -C /builder --strip-components=1 \\
 && (id buildbot >/dev/null 2>&1 || useradd -m -d /home/buildbot buildbot) \\
 && chown -R buildbot:buildbot /builder \\
 && rm -f /tmp/imagebuilder.tar.zst
USER buildbot
WORKDIR /builder
EOF

echo "==> $ENGINE build -t $TAG"
"$ENGINE" build -t "$TAG" "$TMP"

if [ "$PUSH" = 1 ]; then
	echo "==> $ENGINE push $TAG"
	"$ENGINE" push "$TAG"
fi
