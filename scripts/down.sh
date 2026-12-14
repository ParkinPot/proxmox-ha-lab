#!/usr/bin/env bash
# Destroy the lab guests and confirm nothing is left behind.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
load_env

terraform -chdir="$ROOT_DIR/terraform" init -input=false -no-color >/dev/null
terraform -chdir="$ROOT_DIR/terraform" destroy -auto-approve -input=false -no-color

left=$(pve_api GET "pools/?poolid=ha-lab" |
  python3 -c 'import json,sys; print(" ".join(str(m["vmid"]) for m in json.load(sys.stdin)["data"][0]["members"] if m.get("type")=="qemu" and not m.get("template")))')
[[ -z $left ]] || die "guests still present: $left"
echo "Teardown verified: no lab guests remain."
