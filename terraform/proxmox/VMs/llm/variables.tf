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
    description = "Datastore used to store the downloaded image before import."
    type        = string
    default     = "iso-storage"
}

variable "image_node_name" {
    description = "Node used to download the cloud image (cluster nodes: kiwi, pve2, pve3)."
    type        = string
    default     = "kiwi"
}

variable "domain_dns_name" {
    description = "Domain DNS name to append to the hostname."
    type        = string
    default     = "internal"
}

variable "hf_model" {
    description = "Hugging Face GGUF model in llama.cpp -hf shorthand form repo:QUANT, e.g. bartowski/Meta-Llama-3.1-8B-Instruct-GGUF:Q4_K_M - terraform prompts for this if not supplied (-var hf_model or TF_VAR_hf_model). The model is downloaded from Hugging Face on first llama-server start. Browse GGUF repos at https://huggingface.co/models?apps=llama.cpp - Q4_K_M is the usual starting point, Q5_K_M/Q6_K if RAM allows. RAM sizing is linked to this choice: total RAM needed is roughly the model file size, plus the KV cache for context_length (Llama 3.1 8B class: ~128 KB per token at f16, so 65536 tokens is ~8 GB), plus ~2 GB overhead - an 8B Q4_K_M at 65536 context needs ~16 GB."
    type        = string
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

# Note: Provider credentials (SSH_PASSWORD, PROXMOX_VE_ENDPOINT, and PROXMOX_VE_API_TOKEN) are expected to be supplied
# via environment variables as recommended by the proxmox provider.