output "node_ips" {
  value = { for name, n in var.nodes : name => n.ip }
}

output "node_vm_ids" {
  value = { for name, vm in proxmox_virtual_environment_vm.node : name => vm.vm_id }
}

output "vip" {
  value = var.vip
}
