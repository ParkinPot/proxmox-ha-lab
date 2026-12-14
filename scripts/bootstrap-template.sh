#!/usr/bin/env bash
# Run once, as root, on the Proxmox host: builds the Ubuntu 24.04 cloud-init template.
# Usage: ssh root@<proxmox> 'bash -s' < scripts/bootstrap-template.sh
set -euo pipefail

TEMPLATE_ID="${TEMPLATE_ID:-9000}"
TEMPLATE_NAME="${TEMPLATE_NAME:-ubuntu-2404-cloud}"
STORAGE="${STORAGE:-local-lvm}"
BRIDGE="${BRIDGE:-vmbr1}"
POOL="${POOL:-ha-lab}"
DISK_SIZE="${DISK_SIZE:-10G}"
IMAGE_BASE="${IMAGE_BASE:-https://cloud-images.ubuntu.com/noble/current}"
IMAGE="noble-server-cloudimg-amd64.img"
WORKDIR="${WORKDIR:-/var/lib/vz/template/cloudimg}"

if qm status "$TEMPLATE_ID" >/dev/null 2>&1; then
  echo "VM $TEMPLATE_ID already exists; nothing to do." >&2
  exit 0
fi

pvesh get "/pools/$POOL" >/dev/null 2>&1 || pvesh create /pools --poolid "$POOL"

mkdir -p "$WORKDIR"
cd "$WORKDIR"
curl -fsSLO "$IMAGE_BASE/SHA256SUMS"
[[ -f $IMAGE ]] || curl -fsSLO "$IMAGE_BASE/$IMAGE"
grep -E " \*?${IMAGE}\$" SHA256SUMS | sha256sum -c -

qm create "$TEMPLATE_ID" --name "$TEMPLATE_NAME" --pool "$POOL" \
  --memory 1024 --cores 1 --cpu host --ostype l26 \
  --net0 "virtio,bridge=$BRIDGE" --scsihw virtio-scsi-single \
  --serial0 socket --vga serial0
qm set "$TEMPLATE_ID" --scsi0 "$STORAGE:0,import-from=$WORKDIR/$IMAGE,discard=on"
qm set "$TEMPLATE_ID" --ide2 "$STORAGE:cloudinit" --boot order=scsi0
qm disk resize "$TEMPLATE_ID" scsi0 "$DISK_SIZE"
qm template "$TEMPLATE_ID"

echo "Template $TEMPLATE_ID ($TEMPLATE_NAME) ready."
sha256sum "$IMAGE"
