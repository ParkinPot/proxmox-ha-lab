#!/usr/bin/env bash
# Record the Lynis hardening index of every guest. Usage: lynis-audit.sh <label>
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

label=${1:?usage: lynis-audit.sh <label>}
out="$ROOT_DIR/results/lynis.csv"
mkdir -p "$(dirname "$out")"
[[ -f $out ]] || echo "label,host,lynis_version,hardening_index,date" >"$out"

for h in $(inv_hosts lb) $(inv_hosts app); do
  # </dev/null keeps ssh from consuming the script's input
  on "$h" "sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lynis >/dev/null 2>&1 || (sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lynis >/dev/null)" </dev/null
  on "$h" "sudo lynis audit system --quick --quiet --no-colors >/dev/null 2>&1 || true" </dev/null
  report=$(on "$h" "sudo grep -E '^(hardening_index|lynis_version)=' /var/log/lynis-report.dat" </dev/null)
  index=$(sed -n 's/^hardening_index=//p' <<<"$report")
  version=$(sed -n 's/^lynis_version=//p' <<<"$report")
  [[ -n $index ]] || die "$h: no hardening index in the Lynis report"
  echo "$label,$h,$version,$index,$(date +%F)" | tee -a "$out"
done
