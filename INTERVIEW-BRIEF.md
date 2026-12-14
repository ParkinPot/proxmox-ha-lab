# Interview brief: Proxmox HA Lab

Two hours to be able to explain and defend this project. Answer from the code, not from memory of this page. Measured numbers live in [README.md](README.md#measured-results) and `results/`.

## Schedule

| Time | Do | Done when you can |
| --- | --- | --- |
| 0:00-0:30 | Read "Concepts" | Explain VRRP and "infrastructure as code" without notes |
| 0:30-1:00 | Draw the architecture from memory, then the path of one request and of one failover | Say which box does what, and who notices a failure |
| 1:00-1:30 | Read `terraform/main.tf`, `keepalived.conf.j2`, `haproxy.cfg.j2`, `failover-test.sh`, `analyze_probes.py` | Justify every setting in the two templates |
| 1:30-2:00 | Answer the questions aloud, then check them here | Answer the troubleshooting ones step by step |

## Concepts

**Terraform (declarative).** You describe the end state; `plan` compares it with the state file and shows the difference; `apply` makes the change. The state file maps resources in code to real VM IDs and can contain sensitive values, so it is git-ignored. A provider (`bpg/proxmox`) translates resources into Proxmox API calls.

**Ansible (configuration).** An inventory lists hosts, roles group tasks, and handlers run only when a task changed something. Idempotency means a second run changes nothing. Here that is tested: the second run must report `changed=0`.

**Why two tools.** Terraform owns the VM lifecycle. Ansible owns everything inside the guest. Terraform generates the inventory, so no IP list is edited by hand.

**VRRP (Keepalived).** Two routers share a virtual IP. The master sends an advertisement every `advert_int` (1 s). If the backup hears none for about three intervals plus a skew based on its priority (about 3.6 s at priority 100), it takes the IP and sends gratuitous ARP so neighbours update their tables. Here a `track_script` also checks HAProxy every second; after two failures the master enters FAULT and gives up the IP, without waiting for the backup to time out.

**Load balancing.** HAProxy works at layer 7: it terminates TLS, reads the HTTP request and picks a backend (round robin). It checks `/health` on each app node every second and stops using one after two failures. `retries` and `redispatch` resend a failed connection to the other node.

**TLS with a lab CA.** The client trusts a CA that `gen-lab-ca.sh` creates; the CA signs a certificate for the VIP. It proves the client is talking to a holder of that key, within this lab. It proves nothing to anyone who has not chosen to trust the CA.

**Hardening.** Key-only SSH, no root login, `ufw` default deny with per-role allow rules, fail2ban, kernel sysctls, unattended security upgrades. Lynis scores the result.

## Engineering decisions

| Decision | Reason | Cost |
| --- | --- | --- |
| API token limited to one pool, one storage, one bridge, with an expiry | A leaked token cannot touch other VMs | More setup than using `root@pam` |
| Linked clones | Fast, and use little thin-pool space | Guests depend on the template; it cannot be deleted while they exist |
| Unicast VRRP | No reliance on multicast through nested virtual switches | Peers must be listed explicitly |
| Container uses host networking | Ports published by Docker's bridge bypass `ufw` | No network namespace isolation for the app |
| `pgrep -x haproxy` as the health check | Fast. `systemctl is-active` exceeded its 1 s timeout under load, and `pidof` is a symlink that Keepalived resolves to `killall5` | Detects a dead process, not a hung one |
| Ansible runs in a container on Proxmox, not WSL2 | WSL2 needs the Windows hypervisor, which blocks VT-x for VirtualBox | One more guest to look after |

## Likely questions

**What happens if both load balancers think they are MASTER?**
Split brain: both answer ARP for the VIP and clients flap between them. It happens when VRRP packets are lost between peers, for example a firewall blocking IP protocol 112. That is why the hardening role adds a `vrrp` rule to `/etc/ufw/before.rules`. Detect it with `ip addr` on both nodes (the smoke test fails unless exactly one holds the VIP) and `tcpdump -n proto 112`.

**Why did failover take as long as it did?**
Stopping HAProxy: up to `interval × fall` (about 2 s) to notice, then the FAULT advertisement lets the backup take over almost at once. Powering off the master: no goodbye is sent, so the backup waits for its master-down timer (about 3.6 s). To go faster, lower `advert_int` or the check interval, at the price of more false failovers on a jittery host. I saw that risk for real here.

**What did you get wrong first?**
Three things, all found by testing. The health check used `systemctl`, which timed out on a loaded host and faulted the healthy balancer. Then `pidof`, which resolved to `killall5`, so both nodes faulted and nobody held the VIP. And `ufw` was silently resetting one hardening sysctl, which showed up as a task that reported "changed" on every run.

**Why is the server back on the master after it recovers?**
Preemption: the higher priority node reclaims the VIP. It gives a predictable layout at the cost of a second brief move. `nopreempt` would avoid that.

**How do you resize one VM without rebuilding the others?**
Change that entry in `var.nodes`. `terraform plan` shows an in-place update for that key only, because `for_each` tracks resources by name (with `count`, removing one would shift the others).

**Why HAProxy, not Nginx? Why Keepalived, not a cloud load balancer?**
HAProxy has active health checks and a stats page in the open-source build. A cloud load balancer is the right answer in a cloud; on your own machines, something has to provide the floating IP, and VRRP is the standard way.

**How are secrets kept out of Git? What would a team do?**
The token comes from an environment file that is git-ignored; `.env.example` has placeholders; certificates and state are ignored; CI runs gitleaks. For a team: remote encrypted state with locking, a secrets manager such as Vault, and short-lived credentials.

**What does your downtime number mean, and what does it not include?**
It is the gap seen by one client on the same network segment, starting one new HTTPS request about every 0.12 s. Resolution is one probe interval. It does not cover long-lived connections (they break on failover), clients behind a router with a stale ARP entry, or real hardware.

## Troubleshooting scenarios

| Symptom | Check, in order |
| --- | --- |
| VIP unreachable after failover | `ip addr` on both LBs; Keepalived journal; `ip neigh` on the client (stale ARP); on a nested host, promiscuous mode on the virtual NIC |
| No node holds the VIP | Both in FAULT. `journalctl -u keepalived`; run the health script by hand; check what the binary really resolves to |
| Second Ansible run shows `changed` | Which task? Something else is writing the same setting (here, `ufw`), or a `command` task lacks `changed_when` |
| `terraform plan` wants to change a VM nobody edited | Drift from a manual change in the Proxmox UI; apply to revert it, or update the code |
| 503 from the VIP | HAProxy stats page: are backends DOWN? `ufw` on the app node; is the container running? |

## Limitations to say out loud

- One physical laptop. There is no real hardware redundancy; "two load balancers" share one machine.
- Two layers of virtualization. Timings are slower and noisier than bare metal, and VirtualBox crashed during this work.
- Single-node Proxmox, not a cluster; Proxmox HA migration is not used despite the lab's name.
- A demo service with a self-signed CA, not a production application.
- One client, light load: this measures availability, not capacity.

## References

- Terraform: developer.hashicorp.com/terraform
- `bpg/proxmox` provider: registry.terraform.io/providers/bpg/proxmox
- Ansible: docs.ansible.com
- Keepalived: keepalived.org
- HAProxy configuration manual: docs.haproxy.org
- VRRPv3: RFC 5798
- Proxmox VE Administration Guide: pve.proxmox.com/pve-docs
- Lynis: cisofy.com/lynis
