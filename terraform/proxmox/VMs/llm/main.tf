terraform {
  required_providers {
    proxmox = {
      source = "bpg/proxmox"
      #https://registry.terraform.io/providers/bpg/proxmox/latest/docs
    }
  }
}
provider "proxmox" {
    
    # PROXMOX_VE_ENDPOINT use an environment variable for this!
    # e.g. "https://pve.yourdomain.com:8006/"

    # PROXMOX_VE_API_TOKEN use an environment variable for this!
    # run configure-pve-access.sh on your Proxmox server to create a user for terraform
    # e.g. "terraform@pve!provider=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
    insecure = true
    #Snippet uploads (user_data_cloud_config) are NOT API calls - the provider SSHes to the
    #target PVE node as root. Load the key file directly instead of the Windows ssh-agent
    #("agent = true" silently presents nothing if the agent isn't loaded, giving
    #"attempted methods [none password]"). The root ~/.ssh/authorized_keys on every node you
    #build on must contain this same id_rsa.pub. SSH_PASSWORD stays as a fallback.
    ssh {
        agent    = false
        username = "root"
        private_key = file("~/.ssh/id_rsa")
        password = var.SSH_PASSWORD
    }
}

locals {
  vm_indexes = range(var.number_of_vms)
  vm_names = var.number_of_vms == 1 ? [var.proxmox_vm_name] : [for i in local.vm_indexes : "${var.proxmox_vm_name}-${i}"]
  #Empty when gpu_pci_id is unset (CPU-only VM); otherwise the resource-mapping name the
  #hostpci block refers to (created below when manage_gpu_mapping, or an existing PVE mapping).
  gpu_mapping = var.gpu_pci_id == "" ? "" : (
    var.manage_gpu_mapping ? proxmox_hardware_mapping_pci.gpu[0].name : var.gpu_mapping_name
  )
}

resource "proxmox_virtual_environment_vm" "ubuntu_vm" {
    count       = var.number_of_vms
    name        = local.vm_names[count.index]
    description = "Managed by Terraform"
    tags        = ["terraform", "ubuntu", "llm"]
    node_name   = var.proxmox_node_name
    on_boot     = true
    machine     = "q35"
    agent {
      enabled = var.agent_enabled
    }
    cpu {
      cores = var.cpu_cores
      sockets = var.cpu_sockets
      type = var.cpu_type
    }
    #GPU passthrough (RTX 3080 Ti) so llama.cpp gets CUDA inside the VM.
    #MUST go through a resource mapping (see proxmox_hardware_mapping_pci below): the PVE API
    #rejects raw host= hostpci entries for API users ("only root can set 'hostpci0' config for
    #non-mapped devices"), while mappings are usable with Mapping.Use - which the terraform
    #token already has. pcie = true is required for GPU + q35. Set gpu_pci_id = "" to skip
    #the block (CPU-only build). IOMMU must be enabled on the node.
    dynamic "hostpci" {
      for_each = local.gpu_mapping == "" ? [] : [1]
      content {
        device  = "hostpci0"
        mapping = local.gpu_mapping
        pcie    = true
      }
    }
    memory {
      dedicated = var.memory_gb * 1024
      floating = var.memory_gb * 1024
    }
    disk {
      datastore_id = var.datastore_id
      interface    = var.interface
      import_from  = data.proxmox_file.latest_ubuntu_24_noble_qcow2_img.id
      size = var.disk_size_gb
    }
    network_device {
      bridge = var.network_bridge
    }
    lifecycle {
      ignore_changes = [ disk, node_name, agent, initialization, cpu, memory ]
    }
    provisioner "remote-exec" {
      when = create
      #Substitute the install-llm-server.sh placeholders with variable values (same pattern as clustered_applications/k3s)
      inline = [replace(replace(replace(replace(replace(replace(replace(replace(
        file("${path.module}/install-llm-server.sh"),
        "__HF_MODEL__", var.hf_model),
        "__API_PORT__", tostring(var.api_port)),
        "__CONTEXT_ARG__", var.context_length == null ? "" : "-c ${var.context_length}"),
        "__SERVER_EXTRA_ARGS__", var.server_extra_args),
        "__NFS_SERVER__", var.nfs_server),
        "__NFS_EXPORT__", var.nfs_export_path),
        "__MODELS_DIR__", var.models_dir),
        "__GPU_LAYERS__", var.gpu_layers)]
      connection {
        type        = "ssh"
        user        = var.username
        private_key = sensitive(file("~/.ssh/id_rsa"))
        host = [for ip in flatten(self.ipv4_addresses) : ip if substr(ip, 0, 4) != "127."][0]

        timeout     = "2m"
      }
    }
    initialization { 
      user_data_file_id = proxmox_virtual_environment_file.user_data_cloud_config[count.index].id
      datastore_id = var.image_datastore_id
      ip_config {
        ipv4 {
          address = "dhcp"
        }
      }
    }
}

#PCI resource mapping for the GPU (needs PVE >= 8.4). This is the workaround for PVE's
#root-only restriction on raw hostpci host= entries: create a cluster-level mapping with the
#token's Mapping.Modify privilege and hand the VM the mapping name (Mapping.Use).
#If you already have a suitable mapping in PVE (Datacenter -> Resources -> Mappings -> PCI,
#e.g. the auto-created "gpu"), set manage_gpu_mapping = false and gpu_mapping_name to it.
#gpu_device_id is the vendor:product PCI id used as the mapping entry's persistent id
#(RTX 3080 Ti: 10de:2208 - confirm with: lspci -nn | grep -i nvidia, on node kiwi).
resource "proxmox_hardware_mapping_pci" "gpu" {
  count = var.gpu_pci_id == "" || !var.manage_gpu_mapping ? 0 : 1

  name    = var.gpu_mapping_name
  comment = "RTX 3080 Ti - GPU passthrough for LLM VMs (managed by terraform)"

  #iommu_group and subsystem_id must be filled in: qmstart re-validates the mapping against
  #live hardware and fails with "missing expected property 'iommugroup'" if they're absent.
  map = [{
    id           = var.gpu_device_id
    node         = var.proxmox_node_name
    path         = var.gpu_pci_id
    iommu_group  = var.gpu_iommu_group
    subsystem_id = var.gpu_subsystem_id
  }]
}

#Download the Ubuntu cloud image into the datastore as part of this apply, so the config is
#self-contained (same resource the images/ directory uses). overwrite_unmanaged replaces a
#pre-existing copy of the image on the datastore (e.g. one left by an earlier images/ run)
#instead of erroring on it.
resource "proxmox_download_file" "ubuntu_noble_qcow2_img" {
  node_name           = var.proxmox_node_name
  datastore_id        = "iso-storage"
  content_type        = "import"
  url                 = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
  file_name           = "ubuntu-noble-amd64.qcow2"
  overwrite_unmanaged = true
}

data "proxmox_file" "latest_ubuntu_24_noble_qcow2_img" {
  #Wait for the download resource so the first apply doesn't look for a file it hasn't created yet
  depends_on = [proxmox_download_file.ubuntu_noble_qcow2_img]
  node_name = var.proxmox_node_name
  datastore_id = "iso-storage"
  content_type = "import"
  file_name    = "ubuntu-noble-amd64.qcow2"
}

data "local_sensitive_file" "ssh_key" {
  filename = pathexpand("~/.ssh/id_rsa.pub")
}

resource "proxmox_virtual_environment_file" "user_data_cloud_config" {
  count = var.number_of_vms
  content_type = "snippets"
  datastore_id = var.image_datastore_id
  #The snippet must land on the node that actually runs the VM (image_node_name put it on
  #whatever node the image download defaulted to - wrong node when the VM is built elsewhere).
  node_name    = var.proxmox_node_name


  source_raw {
    data = <<-EOF
    #cloud-config
    hostname: "${local.vm_names[count.index]}.${var.domain_dns_name}"
    timezone: America/New_York
    users:
      - default
      - name: ${var.username}
        groups:
          - sudo
        shell: /bin/bash
        ssh_authorized_keys:
          - ${trimspace(data.local_sensitive_file.ssh_key.content)}
        sudo: ALL=(ALL) NOPASSWD:ALL
    package_update: true
    packages:
      - qemu-guest-agent
      - net-tools
      - curl
    runcmd:
      - systemctl enable qemu-guest-agent
      - systemctl start qemu-guest-agent
      - sleep 5
      - echo "done" > /tmp/cloud-config.done
    EOF

    file_name = "user-data-cloud-config-${local.vm_names[count.index]}.yaml"
  }
}

output "ip" {
  value = [for ip in flatten(proxmox_virtual_environment_vm.ubuntu_vm.*.ipv4_addresses) : ip if substr(ip, 0, 4) != "127."]
}
output "name" {
  value = proxmox_virtual_environment_vm.ubuntu_vm.*.name
}
output "llm_api_url" {
  description = "OpenAI-compatible API endpoint (llama-server) - point Hermes at this (hermes model -> Custom endpoint, or model.base_url in ~/.hermes/config.yaml)."
  value = "http://${[for ip in flatten(proxmox_virtual_environment_vm.ubuntu_vm.*.ipv4_addresses) : ip if substr(ip, 0, 4) != "127."][0]}:${var.api_port}/v1"
}