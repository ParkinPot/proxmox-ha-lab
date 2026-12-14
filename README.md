# Proxmox HA Lab

Terraform and Ansible build two load balancers and two application servers on Proxmox VE, harden them, and put a service behind a shared virtual IP (VIP). A test harness then breaks things and measures what a client sees.

**Measured:** median client downtime of **2.38 s** when HAProxy stops on the active load balancer and **3.42 s** when that node is powered off (10 trials each, nested virtualization on a laptop).

## Features

- One command (`scripts/up.sh`) goes from a VM template to a tested service.
- Terraform creates four Ubuntu 24.04 guests and generates the Ansible inventory.
- Ansible roles: baseline, hardening, Docker, demo app, HAProxy (TLS), Keepalived.
- Failure-injection harness with raw probe logs committed under `results/`.
- A Proxmox API token limited to one resource pool, one storage and one bridge.

## Architecture

```
 Control container (Debian 13 LXC, 192.168.56.11)
   terraform ── Proxmox API :8006 (token, TLS verified) ──► Proxmox VE
   ansible   ── SSH, key only ────────────────────────────► guests
   scripts/    (also the client that probes the VIP)

                  client ── HTTPS ──► VIP 192.168.56.50
                   ┌──────────────────────┴───────────────┐
          lb-1 .21 (MASTER)                        lb-2 .22 (BACKUP)
          Keepalived  ◄──────── VRRP (unicast) ───────► Keepalived
          HAProxy, TLS                             HAProxy, TLS
                   └──────────┬───────────────────┬───────┘
                        app-1 .31            app-2 .32
                        whoami (Docker)      whoami (Docker)
```

Terraform owns VM lifecycle; Ansible owns everything inside a guest. Keepalived holds the VIP on one balancer and gives it up if HAProxy's process disappears. HAProxy checks both application nodes and stops routing to a failed one.

## Folder structure

```
terraform/   VMs, variables, inventory template
ansible/     site.yml, group_vars, roles/{common,hardening,docker,app,haproxy,keepalived}
scripts/     bootstrap-template.sh, up.sh, down.sh, smoke-test.sh, failover-test.sh,
             analyze_probes.py, lynis-audit.sh, gen-lab-ca.sh, lib.sh
tests/       unit tests for the downtime calculation
results/     raw measurements and test output
.github/     lint workflow
```

## Setup

### 1. Proxmox host

Needs a Proxmox VE 9 host with KVM (`ls /dev/kvm`), a thin storage `local-lvm` with about 40 GB free, and a bridge for the guests. In this lab `vmbr1` is `192.168.56.10/24` on a host-only adapter, with NAT to the internet:

```
auto vmbr1
iface vmbr1 inet static
    address 192.168.56.10/24
    bridge-ports enp0s8
    bridge-stp off
    bridge-fd 0
    post-up echo 1 > /proc/sys/net/ipv4/ip_forward
    post-up iptables -t nat -A POSTROUTING -s 192.168.56.0/24 -o vmbr0 -j MASQUERADE
    post-down iptables -t nat -D POSTROUTING -s 192.168.56.0/24 -o vmbr0 -j MASQUERADE
```

On a VirtualBox-hosted Proxmox, that adapter must allow promiscuous mode, and nested VT-x requires the Windows hypervisor to be off.

Build the template once:

```bash
ssh root@<proxmox> 'bash -s' < scripts/bootstrap-template.sh
```

### 2. API access (on Proxmox, as root)

```bash
pveum role add HALabVM --privs "VM.Allocate,VM.Clone,VM.Audit,VM.PowerMgmt,VM.Config.Disk,VM.Config.CPU,VM.Config.Memory,VM.Config.Network,VM.Config.Cloudinit,VM.Config.CDROM,VM.Config.Options,VM.Config.HWType,Pool.Audit"
pveum role add HALabStorage --privs "Datastore.AllocateSpace,Datastore.Audit"
pveum role add HALabNet --privs "SDN.Use"
pveum user add terraform@pve
pveum user token add terraform@pve ha-lab --privsep 1 --expire <unix-time>
for pair in /pool/ha-lab:HALabVM /storage/local-lvm:HALabStorage /sdn/zones/localnetwork/vmbr1:HALabNet; do
  pveum acl modify "${pair%:*}" --users terraform@pve --roles "${pair#*:}"
  pveum acl modify "${pair%:*}" --tokens 'terraform@pve!ha-lab' --roles "${pair#*:}"
done
```

A privilege-separated token gets the intersection of its own permissions and the user's, so both need the ACL.

### 3. Control machine (Linux)

Install Terraform (HashiCorp's apt repository), `ansible`, `ansible-lint`, `shellcheck` and `python3-pytest`. Create `~/.ssh/id_ed25519` for the guests. Trust the Proxmox CA (`/etc/pve/pve-root-ca.pem`) and resolve the host's certificate name to its lab address, so TLS verification stays on. Then:

```bash
cp .env.example .env    # set the endpoint and token; .env is git-ignored
```

## Execution

```bash
scripts/up.sh                                          # build and smoke-test
scripts/failover-test.sh --mode stop-haproxy --trials 10
scripts/failover-test.sh --mode poweroff --trials 10
scripts/failover-test.sh --mode app-stop --trials 5
python3 scripts/analyze_probes.py --summary results/failover-summary.csv
scripts/down.sh                                        # destroy and verify
```

`failover-test.sh` appends to `results/`. Use `--out /tmp/x` for a practice run.

## Demonstration (about 5 minutes, after `up.sh`)

1. `curl --cacert certs/ca.crt https://192.168.56.50/` a few times: `Hostname` alternates between `app-1` and `app-2`.
2. `scripts/failover-test.sh --mode stop-haproxy --out /tmp/demo`, then compare `ip addr` on both balancers and read the printed gap.
3. Stop the container on `app-1`; the HAProxy stats page (`http://192.168.56.21:8404/stats`, control machine only) marks it DOWN and requests continue on `app-2`.
4. `ssh -o PubkeyAuthentication=no ops@192.168.56.21` is refused.

Without a Proxmox host you can still read the code, run the unit tests and inspect the committed probe logs.

## Tests

| Test | How | Result |
| --- | --- | --- |
| Terraform format and validation, TFLint | `terraform fmt -check`, `validate`, `tflint` | pass |
| `ansible-lint` | production profile | 0 failures, 0 warnings |
| ShellCheck | `shellcheck -x scripts/*.sh` | pass |
| Unit tests | `pytest tests` | 11 passed |
| Smoke tests (HTTPS, balancing, redirect, VIP, firewall, SSH) | `scripts/smoke-test.sh` | 19 passed, 0 failed |
| Teardown | `scripts/down.sh` | no lab guests left |
| Secret scan | `gitleaks` | no leaks found |
| Idempotency after a reboot of all guests | second `ansible-playbook site.yml` | `changed=0`, 0 failed on all four |

The GitHub Actions workflow runs the static checks, unit tests and secret scan on every push. It cannot run the smoke or failover tests, which need the Proxmox lab.

## Measured results

Measured on 14-15 December 2026. Raw data is in `results/`.

### Failover downtime

| Failure injected on the active node | Trials | Median | Min | Max |
| --- | --- | --- | --- | --- |
| `systemctl stop haproxy` | 10 | 2.38 s | 1.77 s | 2.79 s |
| Hard power-off (`qm stop` through the API) | 10 | 3.42 s | 3.13 s | 3.68 s |
| App container stopped on `app-1` | 5 | 0 s | 0 s | 0.25 s |

In all 20 load-balancer trials the VIP moved to `lb-2`, there was exactly one outage per trial, and no request failed before the fault was injected. In the app trials, four lost no request and one lost a single request.

**Expected from the configuration (design values, not measurements):** about 2 s to detect a stopped HAProxy (`interval 1` x `fall 2`); about 3.6 s for the backup to declare a silent master dead (`advert_int 1`, priority 100).

**Method.** `failover-test.sh` starts a new HTTPS request to the VIP about every 100 ms (achieved median spacing 115 to 130 ms), each with a 1 s limit. The fault is injected after 10 s and probing continues for 15 s. Downtime runs from the start of the last successful request before the first failure to the start of the first success after it, so resolution is one probe spacing. Each trial starts only after `lb-1` holds the VIP again and the service answers.

### Provisioning

| Measure | Result |
| --- | --- |
| `scripts/up.sh` from no guests to passing smoke tests | **1625 s (27 min), one run** |

This is a single run, so there is no median or range. It includes the first boot of four guests and all package downloads, on doubly virtualized hardware and a home internet connection. It is not representative of bare metal.

### Hardening (Lynis 3.0.9)

| Guests | Index on a fresh guest | After the `common` and `hardening` roles |
| --- | --- | --- |
| `lb-1`, `lb-2`, `app-1`, `app-2` | 59 | 65 |

Lynis was not rerun after the last two hardening fixes (martian logging and `apport`).

### Test environment

| Item | Value |
| --- | --- |
| Host | Intel i5-13500HX (20 threads), 16 GB RAM, Windows 11 with its hypervisor off |
| Hypervisor | VirtualBox 7.2.6, VM process priority `high` |
| Proxmox VM | 4 vCPU, 7 GB RAM; Proxmox VE 9.1.1, kernel 6.17 |
| Guests | 4 x Ubuntu 24.04, 1 vCPU, 1 GB RAM, 10 GB disk, linked clones |
| Control container | Debian 13, 2 cores, 768 MB; also the probing client |
| Tools | Terraform 1.17.3, `bpg/proxmox` 0.126.0, ansible-core 2.19.11, HAProxy 2.8.30, Keepalived 2.2.8 |

The failover trials and the provisioning run used the code before two later changes, neither on the request path: `stop_on_destroy` (teardown) and disabling `apport` (hardening persistence).

## Problems found by testing

| Symptom | Cause | Fix |
| --- | --- | --- |
| Healthy balancer dropped into FAULT; several outages in one failover | `systemctl is-active` exceeded Keepalived's 1 s script timeout under load | `pgrep -x haproxy` with a 3 s timeout |
| Nobody held the VIP | Keepalived resolved the `pidof` symlink and ran `killall5` | Use `pgrep` |
| A task reported `changed` on every run | `ufw` reapplied its own sysctl file | Set the value in `/etc/ufw/sysctl.conf` too |
| A sysctl reverted after reboot | `apport` sets `fs.suid_dumpable` at boot | Disable `apport` |
| `destroy` stalled for over 10 minutes | Graceful shutdown ignored by guests still booting | `stop_on_destroy = true` |
| Guest CPU work 7 to 10 times slower than on the Proxmox host | Most likely the VM process running at normal priority | Raised VM process priority; the slowdown went away |

## Limitations

- **One physical machine.** Two balancers on one laptop give no hardware redundancy. Proxmox is a single node, not a cluster.
- **Nested virtualization** makes timings slow and noisy. VirtualBox crashed five times during this work with the same internal assertion in its nested paging code, and host standby interrupted it once. Crashed runs were discarded and rerun.
- **One client on the same network segment.** Long-lived connections and clients behind a router with stale ARP are not measured. Availability was measured, not capacity.
- **The health check** detects a missing HAProxy process, not a hung one.
- **Lab TLS only:** a self-made CA. Guest SSH host keys are not verified, because guests are rebuilt with new keys.
- **Secrets:** Terraform state is local and unencrypted. A team would use remote, locked, encrypted state and a secrets manager.
- **Lab-only credential file:** the token expires 60 days after creation and has to be recreated.

## Differences from the original plan

| Planned | Built | Reason |
| --- | --- | --- |
| Ansible in WSL2 | Debian container on Proxmox | WSL2 needs the Windows hypervisor, which blocks VT-x |
| Proxmox VM with 8 GB | 7 GB | Host memory |
| Guests on `vmbr0`, VIP `.100` | `vmbr1`, VIP `.50` | NAT adapter is not reachable from the lab; `.100` was a DHCP server |
| Probe limit 0.5 s | 1 s | An idle request was measured at up to 0.5 s |
| Three timed cold builds | One | Time and VM instability |

## Licence

MIT. See [LICENSE](LICENSE).
