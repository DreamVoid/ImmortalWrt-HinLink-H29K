#!/usr/bin/env bash
# Create the static ASU metadata overlay from build output.
#
# Usage: toys/asu/gen-asu-metadata.sh --profiles <profiles.json> \
#          --version 25.12.2 [--out asu-meta]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROFILES=""
VERSION=""
OUT="$ROOT/asu-meta"

while [ $# -gt 0 ]; do
	case "$1" in
	--profiles) PROFILES="${2:?}"; shift 2 ;;
	--profiles=*) PROFILES="${1#--profiles=}"; shift ;;
	--version) VERSION="${2:?}"; shift 2 ;;
	--version=*) VERSION="${1#--version=}"; shift ;;
	--out) OUT="${2:?}"; shift 2 ;;
	--out=*) OUT="${1#--out=}"; shift ;;
	*) echo "unknown argument: $1" >&2; exit 1 ;;
	esac
done

[ -f "$PROFILES" ] || {
	echo "error: profiles.json not found: $PROFILES" >&2
	exit 1
}
[ -n "$VERSION" ] || {
	# shellcheck disable=SC1090
	set -a
	. "$ROOT/toys/scripts/upstream.env"
	set +a
	VERSION="$IMMORTALWRT_VERSION"
}

python3 - "$PROFILES" "$VERSION" "$OUT" <<'PY'
import json
import shutil
import sys
from pathlib import Path

profiles_path = Path(sys.argv[1])
version = sys.argv[2]
out = Path(sys.argv[3])

data = json.loads(profiles_path.read_text(encoding="utf-8"))
if "hinlink_h29k" not in data.get("profiles", {}):
    raise SystemExit("error: profiles.json does not contain hinlink_h29k")

dst = out / "releases" / version / "targets" / "rockchip" / "armv8" / "profiles.json"
dst.parent.mkdir(parents=True, exist_ok=True)
shutil.copyfile(profiles_path, dst)

releases = out / "releases"
versions = sorted(
    (p.name for p in releases.iterdir() if p.is_dir()),
    reverse=True,
)
metadata = {
    "stable_version": versions[0] if versions else version,
    "oldstable_version": versions[1] if len(versions) > 1 else "",
    "upcoming_version": "",
    "versions_list": versions,
}
(out / ".versions.json").write_text(
    json.dumps(metadata, indent=2) + "\n", encoding="utf-8"
)

print(f"wrote {dst}")
print(f"wrote {out / '.versions.json'}")
PY

echo "Caddy overlay path: /releases/${VERSION}/targets/rockchip/armv8/profiles.json"
