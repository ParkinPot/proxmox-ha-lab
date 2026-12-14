provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
}

resource "proxmox_virtual_environment_vm" "node" {
  for_each = var.nodes

  name          = each.key
  vm_id         = each.value.vm_id
  node_name     = var.node_name
  pool_id       = var.pool_id
  tags          = ["ha-lab", each.value.role]
  scsi_hardware = "virtio-scsi-single"

  # Linked clone: fast, and only changed blocks use thin-pool space.
  clone {
    vm_id = var.template_id
    full  = false
  }

  cpu {
    cores = each.value.cores
    type  = "host"
  }

  memory {
    dedicated = each.value.memory
  }

  disk {
    datastore_id = var.datastore_id
    interface    = "scsi0"
    size         = each.value.disk
    discard      = "on"
  }

  network_device {
    bridge = var.bridge
  }

  serial_device {}

  # These guests are disposable. A graceful shutdown sent to a guest that is still
  # booting is ignored, and destroy then waits up to 30 minutes for it.
  stop_on_destroy = true

  initialization {
    datastore_id = var.datastore_id
    # Package upgrades are handled by Ansible (unattended-upgrades), not on first boot.
    upgrade = false

    ip_config {
      ipv4 {
        address = "${each.value.ip}/${var.prefix_length}"
        gateway = var.gateway
      }
    }

    dns {
      servers = var.dns_servers
    }

    user_account {
      username = var.admin_user
      keys     = [trimspace(file(pathexpand(var.ssh_public_key_file)))]
    }
  }
}

resource "local_file" "inventory" {
  filename        = "${path.module}/../ansible/inventory.ini"
  file_permission = "0644"
  content = templatefile("${path.module}/inventory.tftpl", {
    nodes      = var.nodes
    vip        = var.vip
    admin_user = var.admin_user
  })
}
