variable "proxmox_endpoint" {
  description = "Proxmox API URL, e.g. https://pve.example.com:8006/"
  type        = string
}

variable "proxmox_api_token" {
  description = "API token as user@realm!name=secret. Supply through TF_VAR_proxmox_api_token."
  type        = string
  sensitive   = true
}

variable "node_name" {
  type    = string
  default = "pve"
}

variable "pool_id" {
  description = "Resource pool the token is restricted to."
  type        = string
  default     = "ha-lab"
}

variable "template_id" {
  type    = number
  default = 9000
}

variable "datastore_id" {
  type    = string
  default = "local-lvm"
}

variable "bridge" {
  type    = string
  default = "vmbr1"
}

variable "gateway" {
  type    = string
  default = "192.168.56.10"
}

variable "dns_servers" {
  type    = list(string)
  default = ["10.0.2.3"]
}

variable "prefix_length" {
  type    = number
  default = 24
}

variable "vip" {
  description = "Virtual IP shared by the load balancers. Must be outside any DHCP range."
  type        = string
  default     = "192.168.56.50"
}

variable "ssh_public_key_file" {
  type    = string
  default = "~/.ssh/id_ed25519.pub"
}

variable "admin_user" {
  type    = string
  default = "ops"
}

variable "nodes" {
  description = "Guests to create, keyed by hostname."
  type = map(object({
    vm_id  = number
    role   = string
    ip     = string
    cores  = number
    memory = number
    disk   = number
  }))
  default = {
    lb-1  = { vm_id = 121, role = "lb", ip = "192.168.56.21", cores = 1, memory = 1024, disk = 10 }
    lb-2  = { vm_id = 122, role = "lb", ip = "192.168.56.22", cores = 1, memory = 1024, disk = 10 }
    app-1 = { vm_id = 131, role = "app", ip = "192.168.56.31", cores = 1, memory = 1024, disk = 10 }
    app-2 = { vm_id = 132, role = "app", ip = "192.168.56.32", cores = 1, memory = 1024, disk = 10 }
  }

  validation {
    condition     = alltrue([for n in var.nodes : contains(["lb", "app"], n.role)])
    error_message = "Every node role must be \"lb\" or \"app\"."
  }
}
