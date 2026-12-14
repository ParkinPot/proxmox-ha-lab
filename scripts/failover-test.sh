#!/usr/bin/env bash
# Measure downtime seen by a client of the VIP while a failure is injected.
#
#   failover-test.sh --mode stop-haproxy|poweroff|app-stop [--trials N] [--out DIR]
#
# A new HTTPS request starts roughly every 100 ms, each with a 1 s limit. Raw probe logs and a summary CSV
# are written to DIR (default: results/).
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

MODE="" TRIALS=1 OUT="$ROOT_DIR/results"
while [[ $# -gt 0 ]]; do
  case $1 in
    --mode) MODE=$2 ;;
    --trials) TRIALS=$2 ;;
    --out) OUT=$2 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift 2
done
[[ $MODE =~ ^(stop-haproxy|poweroff|app-stop)$ ]] || die "--mode must be stop-haproxy, poweroff or app-stop"
[[ -f $INVENTORY ]] || die "no inventory; run scripts/up.sh first"
load_env

VIP_ADDR=$(vip)
MASTER=$(inv_hosts lb | sed -n 1p)
BACKUP=$(inv_hosts lb | sed -n 2p)
APP=$(inv_hosts app | sed -n 1p)
NODE="${PVE_NODE:-pve}"
BEFORE_S="${BEFORE_S:-10}"
AFTER_S="${AFTER_S:-15}"
# 1 s, because an idle request on the nested lab was measured at up to 0.5 s.
PROBE_TIMEOUT="${PROBE_TIMEOUT:-1}"
RAW="$OUT/probes/$MODE"
SUMMARY="$OUT/failover-summary.csv"
mkdir -p "$RAW"
[[ -f $SUMMARY ]] || echo "mode,trial,downtime_ms,longest_ms,failed_probes,outage_windows,pre_failed,total_probes,probe_interval_ms,vip_on_backup" >"$SUMMARY"

now_ms() { date +%s%3N; }

probe() { # probe <logfile>
  local t code
  t=$(now_ms)
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time "$PROBE_TIMEOUT" --cacert "$CA_CERT" "https://$VIP_ADDR/") || true
  echo "$t,$code" >>"$1"
}

vip_ok() { curl -fs -o /dev/null --max-time 1 --cacert "$CA_CERT" "https://$VIP_ADDR/"; }

# Every trial starts from the same healthy state.
wait_healthy() {
  local i
  for i in $(seq 180); do
    if has_vip "$MASTER" && ! has_vip "$BACKUP" &&
      on "$BACKUP" "systemctl is-active --quiet haproxy keepalived" &&
      on "$APP" "sudo docker inspect -f '{{.State.Running}}' whoami" 2>/dev/null | grep -q true &&
      vip_ok; then
      sleep 8 # let HAProxy mark backends up and preemption finish
      return 0
    fi
    sleep 2
  done
  die "lab did not return to a healthy state (attempt $i)"
}

inject() {
  case $MODE in
    stop-haproxy) on "$MASTER" "sudo systemctl stop haproxy" ;;
    poweroff) pve_api POST "nodes/$NODE/qemu/$(inv_var "$MASTER" vmid)/status/stop" >/dev/null ;;
    app-stop) on "$APP" "sudo docker stop -t 0 whoami" >/dev/null ;;
  esac
}

restore() {
  case $MODE in
    stop-haproxy) on "$MASTER" "sudo systemctl start haproxy" ;;
    poweroff) pve_api POST "nodes/$NODE/qemu/$(inv_var "$MASTER" vmid)/status/start" >/dev/null ;;
    app-stop) on "$APP" "sudo docker start whoami" >/dev/null ;;
  esac
}

# If a run is interrupted, do not leave the lab broken.
injected=0
trap '[[ $injected -eq 1 ]] && restore || true' EXIT

first=$(($(awk -F, -v m="$MODE" '$1 == m' "$SUMMARY" | wc -l) + 1))
for trial in $(seq "$first" $((first + TRIALS - 1))); do
  wait_healthy
  log="$RAW/trial-$(printf '%02d' "$trial").csv"
  : >"$log"

  start=$(now_ms)
  inject_at=$((start + BEFORE_S * 1000))
  end=$((inject_at + AFTER_S * 1000))
  injected_at=0
  while (($(now_ms) < end)); do
    probe "$log" &
    if ((injected_at == 0 && $(now_ms) >= inject_at)); then
      injected_at=$(now_ms)
      injected=1
      inject &
      inject_pid=$!
    fi
    sleep 0.1
  done
  wait "$inject_pid" || die "failure injection failed"
  wait

  moved=no
  if [[ $MODE != app-stop ]] && has_vip "$BACKUP"; then moved=yes; fi
  [[ $MODE == app-stop ]] && moved=n/a

  sorted=$(sort -t, -k1,1n "$log")
  printf 'timestamp_ms,http_code\n%s\n' "$sorted" >"$log"
  if ! result=$(python3 "$ROOT_DIR/scripts/analyze_probes.py" "$log" "$injected_at"); then
    # Keep the evidence of a trial that cannot be scored; never overwrite it silently.
    mkdir -p "$OUT/rejected"
    mv "$log" "$OUT/rejected/$MODE-$start.csv"
    die "trial $trial rejected; probe log kept in $OUT/rejected"
  fi
  echo "$MODE,$trial,$result,$moved" >>"$SUMMARY"
  echo "trial $trial [$MODE] downtime,longest,failed,windows,pre_failed,total,interval = $result vip_on_backup=$moved"

  restore
  injected=0
done
