#!/usr/bin/env bash
# End-to-end checks against the running lab. Exit code is the number of failures.
# check() calls functions indirectly, which ShellCheck reports as unreachable.
# shellcheck disable=SC2317
set -uo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
[[ -f $INVENTORY ]] || die "no inventory; run scripts/up.sh first"

VIP_ADDR=$(vip)
fails=0
check() { # check <description> <command...>
  local desc=$1
  shift
  if "$@" >/dev/null 2>&1; then
    echo "PASS  $desc"
  else
    echo "FAIL  $desc"
    fails=$((fails + 1))
  fi
}

https_200() { [[ $(curl -s -o /dev/null -w '%{http_code}' --max-time 3 --cacert "$CA_CERT" "https://$VIP_ADDR/") == 200 ]]; }
both_backends() {
  local seen
  seen=$(for _ in $(seq 10); do curl -s --max-time 3 --cacert "$CA_CERT" "https://$VIP_ADDR/" | grep '^Hostname:'; done | sort -u | wc -l)
  [[ $seen -eq 2 ]]
}
redirects() {
  [[ $(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 3 "http://$VIP_ADDR/") == "301 https://$VIP_ADDR/" ]]
}
filtered() { # filtered <ip> <port>: the connection attempt must time out, not be answered
  local rc=0
  timeout 3 bash -c "</dev/tcp/$1/$2" 2>/dev/null || rc=$?
  [[ $rc -eq 124 ]]
}
# ssh exits 255 when refused, so capture its output instead of piping it (pipefail).
password_refused() {
  local out
  out=$(ssh "${SSH_OPTS[@]}" -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive \
    "ops@$1" true 2>&1)
  [[ $out == *"Permission denied (publickey)"* ]]
}
root_refused() {
  local out
  out=$(ssh "${SSH_OPTS[@]}" "root@$1" true 2>&1)
  [[ $out == *"Permission denied"* ]]
}
one_vip_holder() {
  local n=0 h
  for h in $(inv_hosts lb); do has_vip "$h" && n=$((n + 1)); done
  [[ $n -eq 1 ]]
}
ufw_active() { on "$1" "sudo ufw status" | grep -q '^Status: active'; }

check "HTTPS via VIP returns 200 and the certificate verifies" https_200
check "both application nodes answer within 10 requests" both_backends
check "HTTP redirects to HTTPS" redirects
check "exactly one load balancer holds the VIP" one_vip_holder
for h in $(inv_hosts app); do
  check "$h: app port is filtered for non-load-balancer clients" filtered "$(inv_var "$h" ansible_host)" 8080
done
check "unused port on the VIP is filtered" filtered "$VIP_ADDR" 9999
for h in $(inv_hosts lb) $(inv_hosts app); do
  ip=$(inv_var "$h" ansible_host)
  check "$h: ufw is active" ufw_active "$h"
  check "$h: SSH password login refused" password_refused "$ip"
  check "$h: SSH root login refused" root_refused "$ip"
done

echo "$fails check(s) failed"
exit "$fails"
