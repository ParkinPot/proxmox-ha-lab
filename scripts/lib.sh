#!/usr/bin/env bash
# Shared helpers. Source this file; do not run it.
# SC2034: variables are used by the sourcing script. SC2029: client-side expansion is intended.
# shellcheck disable=SC2034,SC2029

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INVENTORY="$ROOT_DIR/ansible/inventory.ini"
CA_CERT="$ROOT_DIR/certs/ca.crt"
SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)

die() {
  echo "ERROR: $*" >&2
  exit 1
}

# Proxmox credentials: an untracked .env in the repo, or ~/.ha-lab.env.
load_env() {
  local f
  for f in "$ROOT_DIR/.env" "$HOME/.ha-lab.env"; do
    if [[ -f $f ]]; then
      # shellcheck disable=SC1090
      source "$f"
      break
    fi
  done
  [[ -n ${TF_VAR_proxmox_endpoint:-} && -n ${TF_VAR_proxmox_api_token:-} ]] ||
    die "set TF_VAR_proxmox_endpoint and TF_VAR_proxmox_api_token (see .env.example)"
}

# inv_hosts <group>: hostnames in an inventory group
inv_hosts() {
  awk -v g="[$1]" '$0 == g {on=1; next} /^\[/ {on=0} on && NF {print $1}' "$INVENTORY"
}

# inv_var <host> <key>: a host variable such as ansible_host or vmid
inv_var() {
  awk -v h="$1" -v k="$2" '$1 == h {for (i = 2; i <= NF; i++) {split($i, a, "="); if (a[1] == k) print a[2]}}' "$INVENTORY"
}

vip() {
  awk -F= '$1 == "vip" {print $2}' "$INVENTORY"
}

# on <host> <command...>: run a command on a guest over SSH
on() {
  local host=$1
  shift
  ssh "${SSH_OPTS[@]}" "ops@$(inv_var "$host" ansible_host)" "$@"
}

has_vip() {
  on "$1" "ip -4 -o addr show" 2>/dev/null | grep -qF " $(vip)/"
}

# pve_api <method> <path>
pve_api() {
  curl -fsS -X "$1" -H "Authorization: PVEAPIToken=${TF_VAR_proxmox_api_token}" \
    "${TF_VAR_proxmox_endpoint%/}/api2/json/$2"
}
