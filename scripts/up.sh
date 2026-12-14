#!/usr/bin/env bash
# Build the whole lab from nothing and print how long it took.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
load_env

start=$(date +%s)
step() { printf '\n== %s (t+%ss)\n' "$1" "$(($(date +%s) - start))"; }

step "Lab certificate"
"$ROOT_DIR/scripts/gen-lab-ca.sh"

step "Terraform apply"
terraform -chdir="$ROOT_DIR/terraform" init -input=false -no-color >/dev/null
terraform -chdir="$ROOT_DIR/terraform" apply -auto-approve -input=false -no-color

step "Ansible"
(cd "$ROOT_DIR/ansible" && ansible-playbook site.yml)

step "Smoke tests"
"$ROOT_DIR/scripts/smoke-test.sh"

echo
echo "ELAPSED_SECONDS=$(($(date +%s) - start))"
