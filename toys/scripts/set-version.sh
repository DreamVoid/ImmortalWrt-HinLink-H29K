#!/usr/bin/env bash
# Update toys/scripts/upstream.env from an ImmortalWrt version or tag.
#
# Usage: toys/scripts/set-version.sh 25.12.3
#        toys/scripts/set-version.sh latest
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="$ROOT/toys/scripts/upstream.env"

usage() {
	sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
	exit 1
}

VERSION="${1:-}"
[ -n "$VERSION" ] || usage

# shellcheck disable=SC1090
set -a
. "$ENV_FILE"
set +a

if [ "$VERSION" = "latest" ]; then
	VERSION="$(curl -fsSL https://downloads.immortalwrt.org/.versions.json |
		python3 -c 'import json,sys; print(json.load(sys.stdin)["stable_version"])')"
fi

VERSION="${VERSION#v}"
REF="v${VERSION}"

SHA="$(git ls-remote --tags "https://github.com/${IMMORTALWRT_REPO}.git" "refs/tags/${REF}^{}" |
	awk 'NR == 1 { print $1 }')"
if [ -z "$SHA" ]; then
	SHA="$(git ls-remote --tags "https://github.com/${IMMORTALWRT_REPO}.git" "refs/tags/${REF}" |
		awk 'NR == 1 { print $1 }')"
fi
[ -n "$SHA" ] || {
	echo "error: tag ${REF} not found in ${IMMORTALWRT_REPO}" >&2
	exit 1
}

python3 - "$ENV_FILE" "$REF" "$VERSION" "$SHA" <<'PY'
import re
import sys

path, ref, version, sha = sys.argv[1:5]
text = open(path, encoding="utf-8").read()

def replace(key, value):
    global text
    new, count = re.subn(rf"^{re.escape(key)}=.*$", f"{key}={value}", text, flags=re.M)
    if count != 1:
        raise SystemExit(f"error: expected one {key}= line in {path}")
    text = new

replace("IMMORTALWRT_REF", ref)
replace("IMMORTALWRT_VERSION", version)
replace("IMMORTALWRT_COMMIT", sha)
open(path, "w", encoding="utf-8").write(text)
PY

echo "ImmortalWrt ${VERSION} -> ${SHA}"
echo "updated ${ENV_FILE}"
