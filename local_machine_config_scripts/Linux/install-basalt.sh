wget https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb
wget -O - https://apt.kitware.com/keys/kitware-archive-latest.asc | gpg --dearmor - | sudo tee /etc/apt/trusted.gpg.d/kitware.gpg >/dev/null
sudo apt-add-repository 'deb https://apt.kitware.com/ubuntu/ noble main'
sudo dpkg -i cuda-keyring_1.1-1_all.deb
sudo apt update
sudo apt install cuda-toolkit python3-pip python3.12-venv cmake ninja-build -y
git clone https://github.com/jesdga95/basalt
cd basalt
cmake --workflow --preset release
cmake --preset release -DBASALT_MODELS=qwen4exp
cmake --build --preset release
python3 -m venv basalt
source basalt/bin/activate
pip install -r requirements.txt
pip install huggingface_hub
mkdir -p models/profiles

json='{
  "version": 2,
  "models": [
    {
      "model": "/home/joe/Qwen3.8-FN-NVFP4-DQ6_K.basalt",
      "gpu": "0,1,2",
      "kv": "int8",
      "max-context": 250000,
      "idle-unload": 200,
      "ram-reserve-mib": 12000
    }
  ],
  "server": {
    "host": "0.0.0.0",
    "port": 8080
  }
}'

echo "$json" > ~/basalt_config.json
bin/basalt serve --config ~/basalt_config.json