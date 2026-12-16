variable "proxmox_vm_name" {
    description = "Proxmox VM name."
    type        = string
}
variable "username" {}

variable "proxmox_node_name" {
    description = "Proxmox node name where the VM will be created (cluster nodes: kiwi, pve2, pve3)."
    type        = string
    default     = "kiwi"
}

variable "agent_enabled" {
    description = "Whether the QEMU guest agent should be enabled."
    type        = bool
    default     = true
}

variable "cpu_cores" {
    description = "Number of CPU cores. CPU inference speed scales with cores - llama.cpp defaults to one thread per physical core."
    type        = number
    default     = 16

    validation {
        condition     = var.cpu_cores >= 1
        error_message = "cpu_cores must be at least 1."
    }
}

variable "cpu_sockets" {
    description = "Number of CPU sockets."
    type        = number
    default     = 1

    validation {
        condition     = var.cpu_sockets >= 1
        error_message = "cpu_sockets must be at least 1."
    }
}

variable "cpu_type" {
    description = "CPU type exposed to the VM. 'host' is the recommended default for LLM inference so the guest sees every host CPU feature (AVX, etc.) and llama.cpp can compile for it."
    type        = string
    default     = "host"

    validation {
        condition = contains([
            "x86-64-v2-AES",
            "486",
            "Broadwell", "Broadwell-IBRS", "Broadwell-noTSX", "Broadwell-noTSX-IBRS",
            "Cascadelake-Server", "Cascadelake-Server-noTSX", "Cascadelake-Server-v2", "Cascadelake-Server-v4", "Cascadelake-Server-v5",
            "Conroe",
            "Cooperlake", "Cooperlake-v2",
            "EPYC", "EPYC-Genoa", "EPYC-IBPB", "EPYC-Milan", "EPYC-Rome", "EPYC-Rome-v2", "EPYC-v3", "EPYC-v4",
            "Haswell", "Haswell-IBRS", "Haswell-noTSX", "Haswell-noTSX-IBRS",
            "Icelake-Client", "Icelake-Client-noTSX",
            "Icelake-Server", "Icelake-Server-noTSX", "Icelake-Server-v3", "Icelake-Server-v4", "Icelake-Server-v5", "Icelake-Server-v6",
            "IvyBridge", "IvyBridge-IBRS",
            "KnightsMill",
            "Nehalem", "Nehalem-IBRS",
            "Opteron_G1", "Opteron_G2", "Opteron_G3", "Opteron_G4", "Opteron_G5",
            "Penryn",
            "SandyBridge", "SandyBridge-IBRS",
            "SapphireRapids",
            "Skylake-Client", "Skylake-Client-IBRS", "Skylake-Client-noTSX-IBRS", "Skylake-Client-v4",
            "Skylake-Server", "Skylake-Server-IBRS", "Skylake-Server-noTSX-IBRS", "Skylake-Server-v4", "Skylake-Server-v5",
            "Westmere", "Westmere-IBRS",
            "athlon", "core2duo", "coreduo",
            "host",
            "kvm32", "kvm64",
            "max",
            "pentium", "pentium2", "pentium3",
            "phenom",
            "qemu32", "qemu64",
            "x86-64-v2", "x86-64-v3", "x86-64-v4"
        ], var.cpu_type)
        error_message = "cpu_type must be one of the supported CPU model strings (e.g. qemu64, host, x86-64-v2-AES, EPYC, Skylake-Server, etc.)."
    }
}

variable "memory_gb" {
    description = "RAM for the VM in gigabytes - terraform prompts for this if not supplied (-var memory_gb or TF_VAR_memory_gb). The model weights and the KV cache for the context window both live in RAM - size this for the model plus context you want to serve."
    type        = number

    validation {
        condition     = var.memory_gb >= 1
        error_message = "memory_gb must be at least 1."
    }
}

variable "datastore_id" {
    description = "Datastore ID where the VM disk will be created/imported."
    type        = string
    default     = "nvme"
}

variable "interface" {
    description = "Disk interface for the VM (e.g. scsi, virtio, sata)."
    type        = string
    default     = "scsi0"
}

variable "disk_size_gb" {
    description = "Size of the VM disk in gigabytes - terraform prompts for this if not supplied (-var disk_size_gb or TF_VAR_disk_size_gb). GGUF models are large - an 8B Q4_K_M is around 5 GB, a 70B Q4_K_M around 40 GB."
    type        = number
}

variable "network_bridge" {
    description = "Network bridge to attach the VM's network interface to."
    type        = string
    default     = "vmbr0"
}

variable "SSH_PASSWORD" {}

variable "number_of_vms" {
    description = "Number of VMs to create."
    type        = number
    default     = 1
}

variable "image_datastore_id" {
    description = "Datastore used to store the downloaded image and the cloud-init snippet."
    type        = string
    default     = "iso-storage"
}

variable "domain_dns_name" {
    description = "Domain DNS name to append to the hostname."
    type        = string
    default     = "internal"
}

variable "hf_model" {
    description = "Hugging Face GGUF model in llama.cpp -hf shorthand form repo:QUANT, e.g. bartowski/Meta-Llama-3.1-8B-Instruct-GGUF:Q4_K_M. Leave EMPTY (the default) to run llama-server in router mode over every GGUF file in models_dir (the NFS share) - drop files there and select them by name in API requests. When set, the model is served as a single model (-hf): it is reused from models_dir if the file is already there, otherwise downloaded into models_dir on first start. Browse GGUF repos at https://huggingface.co/models?apps=llama.cpp - Q4_K_M is the usual starting point; with the 3080 Ti (12 GB VRAM) a Q4_K_M up to ~11 GB offloads fully, larger models partially spill to CPU with gpu_layers=auto."
    type        = string
    default     = ""
}

variable "api_port" {
    description = "Port the OpenAI-compatible llama-server API listens on."
    type        = number
    default     = 8000
}

variable "context_length" {
    description = "Context window in tokens passed to llama-server (-c). Null (the default) omits -c and lets llama-server use the model's trained context length - note some models train on huge windows (Llama 3.1 8B: 131072, ~16 GB of KV cache), so set this explicitly for those. Hermes Agent wants 64k+ context for tool use; the KV cache is roughly 128-144 KB per token depending on the model, so lower values save RAM."
    type        = number
    default     = null

    validation {
        condition     = var.context_length == null || var.context_length >= 4096
        error_message = "context_length must be at least 4096, or null to use the model's trained context."
    }
}

variable "server_extra_args" {
    description = "Extra flags appended to the llama-server command, e.g. \"--parallel 4 --cache-prompt\". Leave empty for none."
    type        = string
    default     = ""
}

variable "gpu_pci_id" {
    description = "Full host PCI address of the GPU to pass through to the VM (RTX 3080 Ti on kiwi: 0000:21:00.0). Passed to the VM through a PCI resource mapping (PVE forbids raw host= hostpci entries for non-root API users). Set to \"\" to build a CPU-only VM with no passthrough. The node must have IOMMU enabled (intel_iommu=on / amd_iommu=on on the kernel cmdline) and nothing on the host may be using the card."
    type        = string
    default     = "0000:21:00.0"
}

variable "gpu_mapping_name" {
    description = "Name of the PVE PCI resource mapping the VM's hostpci refers to (Datacenter -> Resources -> Mappings -> PCI)."
    type        = string
    default     = "llm-gpu"
}

variable "manage_gpu_mapping" {
    description = "true: terraform creates the PCI resource mapping (name = gpu_mapping_name, device = gpu_pci_id on proxmox_node_name; needs PVE >= 8.4 and the token's Mapping.Modify). false: reference an existing mapping by gpu_mapping_name instead."
    type        = bool
    default     = true
}

variable "gpu_device_id" {
    description = "Vendor:product id of the GPU, used as the persistent device id inside the PCI resource mapping (RTX 3080 Ti: 10de:2208 - verify with lspci -nn | grep -i nvidia on the node). Only read when manage_gpu_mapping = true."
    type        = string
    default     = "10de:2208"

    validation {
        condition     = can(regex("^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}$", var.gpu_device_id))
        error_message = "gpu_device_id must be a vendor:product PCI id like 10de:2208."
    }
}

variable "gpu_iommu_group" {
    description = "IOMMU group number of the GPU on the node - REQUIRED in the mapping entry (qmstart fails with \"missing expected property 'iommugroup'\" without it). Your 3080 Ti on numbah2: 40 (find any card's group with: find /sys/kernel/iommu_groups -name '0000:21:00.0')."
    type        = number
    default     = 40
}

variable "gpu_subsystem_id" {
    description = "Board vendor:subsystem id recorded in the mapping entry (your card: 1458:4088 = Gigabyte; from lspci -nn, the second [....] pair). Only read when manage_gpu_mapping = true."
    type        = string
    default     = "1458:4088"

    validation {
        condition     = can(regex("^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}$", var.gpu_subsystem_id))
        error_message = "gpu_subsystem_id must be a vendor:subsystem PCI id like 1458:4088."
    }
}

variable "gpu_layers" {
    description = "Value for llama-server -ngl: how many transformer layers to store in GPU VRAM. \"auto\" (default) packs as many as fit in the 3080 Ti's 12 GB and runs the rest on CPU; a number pins the count; \"all\" forces every layer onto the GPU (fails to start if the model does not fit); \"0\" is CPU-only."
    type        = string
    default     = "auto"

    validation {
        condition     = can(tonumber(var.gpu_layers)) || contains(["auto", "all"], var.gpu_layers)
        error_message = "gpu_layers must be a number, \"auto\", or \"all\"."
    }
}

variable "nfs_server" {
    description = "IP of the NFS (ZFS) server hosting the model files (same server connect-to-nfs.sh uses)."
    type        = string
    default     = "192.168.1.213"
}

variable "nfs_export_path" {
    description = "NFS export path on the server, also used as the in-VM mount point (same mount as local_machine_config_scripts/Linux/connect-to-nfs.sh)."
    type        = string
    default     = "/mnt/zfs/nfs"
}

variable "models_dir" {
    description = "Directory inside the NFS mount that holds the GGUF model files (hosted share: applications/llms/models). llama-server serves models from here: router mode scans it, -hf reuses/downloads files into it. Must live under nfs_export_path since only the export root is mounted in the VM."
    type        = string
    default     = "/mnt/zfs/nfs/applications/llms/models"

    validation {
        condition     = length(var.models_dir) > length(var.nfs_export_path) && substr(var.models_dir, 0, length(var.nfs_export_path) + 1) == "${var.nfs_export_path}/"
        error_message = "models_dir must be a subdirectory of the NFS mount (nfs_export_path) - only that path is mounted from the server."
    }
}

# Note: Provider credentials (SSH_PASSWORD, PROXMOX_VE_ENDPOINT, and PROXMOX_VE_API_TOKEN) are expected to be supplied
# via environment variables as recommended by the proxmox provider.