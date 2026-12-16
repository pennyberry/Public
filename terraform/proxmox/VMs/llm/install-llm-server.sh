#Provisions the LLM inference stack on the VM created by this terraform config (GPU offload via a
#passed-through RTX 3080 Ti - see the hostpci block in main.tf - with llama.cpp spilling to CPU
#when a model exceeds VRAM):
#  1. Mounts the ZFS NFS share (same mount as local_machine_config_scripts/Linux/connect-to-nfs.sh)
#     so model GGUF files are hosted on the NAS at __MODELS_DIR__
#  2. Installs the NVIDIA driver (ubuntu-drivers picks the right one for the passed-through GPU)
#     and the CUDA toolkit from NVIDIA's repo (pinned 12-8 so builds are reproducible)
#  3. Builds llama.cpp from source with -DGGML_CUDA=ON (arch pinned to sm_86 = Ampere = 3080 Ti,
#     which cuts the build time vs. compiling for every architecture)
#  4. Sets up a systemd service running llama-server with -ngl __GPU_LAYERS__ (GPU offload),
#     serving either the single -hf model or, when hf_model is empty, router mode over every GGUF
#     in the models dir - with an OpenAI-compatible API
#Placeholders (__HF_MODEL__, __NFS_SERVER__, etc.) are substituted by terraform (see the replace()
#chain in main.tf) before this script runs - same pattern as install-k3s-server.sh.
#Note: terraform runs remote-exec scripts with /bin/sh (dash on Ubuntu), which has no
#pipefail option - set -eu only. The script uses no pipelines whose left-hand exit code matters.
set -eu

#Wait for cloud-init to finish first (it writes /tmp/cloud-config.done when complete) so apt doesn't fight the cloud-init lock
echo "Waiting for cloud-init to finish..."
for i in $(seq 1 180); do
    if [ -f /tmp/cloud-config.done ]; then
        break
    fi
    sleep 10
done

export DEBIAN_FRONTEND=noninteractive

#Build dependencies (libssl-dev provides the OpenSSL headers llama.cpp needs for HTTPS -
#its Hugging Face downloads go through the vendored cpp-httplib, not libcurl).
#nfs-common for the model share, ubuntu-drivers-common to pick the NVIDIA driver automatically.
sudo apt-get update
sudo apt-get install -y build-essential cmake git libssl-dev nfs-common ubuntu-drivers-common

#--- NFS: GGUF model files hosted on the ZFS server (mirrors connect-to-nfs.sh, non-interactive) ---
#Only the export root is mounted (same path on server and in the VM); models_dir is a subdir of it.
sudo mkdir -p __NFS_EXPORT__
if ! mountpoint -q __NFS_EXPORT__; then
    echo "Mounting __NFS_SERVER__:__NFS_EXPORT__..."
    sudo mount __NFS_SERVER__:__NFS_EXPORT__ __NFS_EXPORT__ || {
        echo "ERROR: NFS mount of __NFS_SERVER__:__NFS_EXPORT__ failed."
        echo "Check the export exists on the ZFS server and allows this VM's network, then re-run."
        exit 1
    }
fi
if ! grep -q "^__NFS_SERVER__:__NFS_EXPORT__ " /etc/fstab; then
    #_netdev: mount after networking; nofail: boot survives the NFS server being down
    echo "__NFS_SERVER__:__NFS_EXPORT__ __NFS_EXPORT__ nfs defaults,_netdev,nofail 0 0" | sudo tee -a /etc/fstab >/dev/null
fi
if [ ! -d __MODELS_DIR__ ]; then
    echo "ERROR: __MODELS_DIR__ does not exist on the NFS share."
    echo "Create it on the server (mkdir -p /mnt/zfs/nfs/applications/llms/models) and put the GGUF files there, then re-run."
    exit 1
fi
echo "Model files served from: __MODELS_DIR__"

#--- NVIDIA GPU (passed through from the host via hostpci0) ---
if ! lspci -nn | grep -qi 'nvidia'; then
    echo "ERROR: no NVIDIA device visible inside the VM."
    echo "Check gpu_pci_id / hostpci passthrough and that IOMMU is enabled on the Proxmox node."
    exit 1
fi
echo "GPU visible in the VM:"
lspci -nn | grep -i nvidia
#autoinstall picks the recommended driver (open kernel modules on current GPUs) via DKMS
sudo ubuntu-drivers autoinstall
#Load without reboot; warn instead of dying if the running kernel needs a reboot first -
#nvidia-smi is the real gatekeeper below, and the service retries on failure anyway.
sudo depmod -a
if sudo modprobe nvidia 2>/dev/null && nvidia-smi >/dev/null 2>&1; then
    nvidia-smi
else
    echo "WARNING: nvidia-smi not working yet - the GPU will come up after the first reboot of the VM."
fi

#--- CUDA toolkit (pinned 12-8) from NVIDIA's official repo ---
if [ ! -d /usr/local/cuda-12.8 ]; then
    curl -fsSL https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb -o /tmp/cuda-keyring.deb
    sudo dpkg -i /tmp/cuda-keyring.deb
    sudo apt-get update
    sudo apt-get install -y cuda-toolkit-12-8
fi

#Build llama.cpp with the CUDA backend - longer than a CPU-only build, but the sm_86 pin
#keeps it to one GPU architecture instead of every supported one
if [ ! -d /opt/llama.cpp ]; then
    sudo git clone --depth 1 https://github.com/ggml-org/llama.cpp /opt/llama.cpp
fi
if [ ! -x /opt/llama.cpp/build/bin/llama-server ]; then
    echo "Building llama.cpp (CUDA, sm_86)..."
    #Configure, capturing the output: without OpenSSL cmake silently continues without
    #HTTPS support and the Hugging Face download fails at runtime - verify it was found.
    #(Output goes to a file, not a pipe: grep -q would exit early and can kill cmake mid-configure.)
    #If nvcc were missing, -DGGML_CUDA=ON makes configure hard-fail, so configure success = CUDA found.
    sudo cmake -B /opt/llama.cpp/build -S /opt/llama.cpp -DCMAKE_BUILD_TYPE=Release -DLLAMA_OPENSSL=ON \
        -DGGML_CUDA=ON -DCMAKE_CUDA_COMPILER=/usr/local/cuda/bin/nvcc -DCMAKE_CUDA_ARCHITECTURES=86 \
        >/tmp/llama-cmake-configure.log 2>&1 || {
        echo "ERROR: cmake configure failed:"
        cat /tmp/llama-cmake-configure.log
        exit 1
    }
    if grep -q "OpenSSL found" /tmp/llama-cmake-configure.log; then
        echo "OpenSSL found - HTTPS support enabled"
    else
        echo "ERROR: cmake did not find OpenSSL - llama-server would be built without HTTPS support."
        echo "Check that libssl-dev is installed, then re-run. Full configure log:"
        cat /tmp/llama-cmake-configure.log
        exit 1
    fi
    sudo cmake --build /opt/llama.cpp/build --config Release -j "$(nproc)"
fi
#Belt-and-braces: the CUDA backend library must exist or -ngl would silently do nothing
if ! find /opt/llama.cpp/build -name 'libggml-cuda*' -print -quit | grep -q .; then
    echo "ERROR: build produced no libggml-cuda - the GPU backend was not compiled."
    exit 1
fi

#Model selection: -hf single model (file reused from / downloaded into the models dir, which is
#the unit's WorkingDirectory) vs. router mode serving every GGUF hosted on the NFS share.
if [ -n "__HF_MODEL__" ]; then
    MODEL_ARGS="-hf __HF_MODEL__"
else
    #--models-memory-margin keeps 1 GB of the 12 GB free and unloads least-recently-used models
    #so switching between models on one GPU never OOMs
    MODEL_ARGS="--models-dir __MODELS_DIR__ --models-memory-margin 1024"
fi

#systemd unit - starts at boot, restarts on failure.
#LD_LIBRARY_PATH points at the CUDA toolkit's runtime libs (cuBLAS etc.), which are not on the
#default loader path. remote-fs.target ordering: start after the NFS mount is up.
#--jinja makes the OpenAI API use the model's real chat template, which tool calling (Hermes) needs.
#llama-server has no built-in API key auth - it is meant for a trusted internal network.
sudo tee /etc/systemd/system/llm-server.service >/dev/null <<EOF
[Unit]
Description=llama-server OpenAI-compatible API (CUDA GPU offload)
After=network-online.target remote-fs.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=__MODELS_DIR__
Environment=LD_LIBRARY_PATH=/usr/local/cuda/lib64
ExecStart=/opt/llama.cpp/build/bin/llama-server ${MODEL_ARGS} --host 0.0.0.0 --port __API_PORT__ __CONTEXT_ARG__ --jinja -ngl __GPU_LAYERS__ __SERVER_EXTRA_ARGS__
Restart=on-failure
RestartSec=15

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable llm-server.service
sudo systemctl restart llm-server.service
echo "llm-server service started (GPU offload: -ngl __GPU_LAYERS__)."
if [ -z "__HF_MODEL__" ]; then
    echo "Router mode: every GGUF in __MODELS_DIR__ is served - query GET /v1/models to list them."
else
    echo "First start downloads the model into __MODELS_DIR__ if it is not already there (can take a while)."
fi
echo "Follow progress with: journalctl -u llm-server -f"
echo "Health check once the model is loaded: curl http://localhost:__API_PORT__/health"
