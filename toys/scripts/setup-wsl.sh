#!/usr/bin/env bash
# One-time WSL / Debian dependency setup for ImmortalWrt builds.
set -euo pipefail

if ! grep -qi microsoft /proc/version 2>/dev/null; then
	echo "note: this does not look like WSL; continuing on Debian/Ubuntu anyway"
fi

sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
	build-essential gawk gettext libncurses-dev zlib1g-dev libssl-dev \
	libelf-dev libdw-dev python3 python3-pip python3-setuptools python3-dev \
	python3-pyelftools rsync unzip zstd file wget curl git subversion flex bison \
	libtool-bin \
	autoconf automake pkg-config time qemu-utils genisoimage swig ccache \
	clang g++-multilib gcc-multilib pv pwgen signify-openbsd nodejs npm

if command -v awk >/dev/null && readlink -f "$(command -v awk)" | grep -q mawk; then
	echo "warning: awk points to mawk; switch it to gawk:"
	echo "  sudo update-alternatives --config awk"
fi

cat <<'EOF'

Ready. Recommended next steps:
  chmod +x apply.sh toys/scripts/*.sh
  toys/scripts/build.sh --variant official

Build directories must live on a Linux filesystem (for example $HOME), not /mnt/*.
EOF
