sudo apt install -y python3-pip python3-venv
python3 -m venv ~/hf-venv
source ~/hf-venv/bin/activate

pip install -U huggingface_hub

hf download unsloth/Qwen4-35B-A3B-GGUF --include "BF16/*.gguf" --local-dir /mnt/zfs/nfs/applications/llms/models/Qwen4-35B-A3B-GGUF
hf download hf://unsloth/DeepSeek-V4.1-Flash-1214-GGUF --include "UD-IQ3_S/*.gguf" --local-dir /mnt/zfs/nfs/applications/llms/models/