#Provisions the LLM inference stack on the VM created by this terraform config (CPU/RAM inference - no GPU):
#  1. Builds llama.cpp from source (GGML_NATIVE is on by default, so the binaries use every instruction set this CPU has)
#  2. Sets up a systemd service running llama-server, which downloads the GGUF model from Hugging Face
#     on first start and serves an OpenAI-compatible API
#Placeholders (__HF_MODEL__, __API_PORT__, etc.) are substituted by terraform
#(see the replace() chain in main.tf) before this script runs - same pattern as install-k3s-server.sh.
#Note: terraform runs remote-exec scripts with /bin/sh (dash on Ubuntu), which has no
#pipefail option - set -eu only. The script uses no pipelines, so nothing is lost.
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
#its Hugging Face downloads go through the vendored cpp-httplib, not libcurl)
sudo apt-get update
sudo apt-get install -y build-essential cmake git libssl-dev

#Build llama.cpp - a few minutes on a multi-core machine
if [ ! -d /opt/llama.cpp ]; then
    sudo git clone --depth 1 https://github.com/ggml-org/llama.cpp /opt/llama.cpp
fi
if [ ! -x /opt/llama.cpp/build/bin/llama-server ]; then
    echo "Building llama.cpp..."
    #Configure, capturing the output: without OpenSSL cmake silently continues without
    #HTTPS support and the Hugging Face download fails at runtime - verify it was found.
    #(Output goes to a file, not a pipe: grep -q would exit early and can kill cmake mid-configure.)
    sudo cmake -B /opt/llama.cpp/build -S /opt/llama.cpp -DCMAKE_BUILD_TYPE=Release -DLLAMA_OPENSSL=ON >/tmp/llama-cmake-configure.log 2>&1 || {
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

#Downloaded model files land here (llama-server's working directory when the service runs)
sudo mkdir -p /opt/models

#systemd unit - starts at boot, restarts on failure.
#The GGUF model is downloaded from Hugging Face on first start (several GB - watch the journal).
#--jinja makes the OpenAI API use the model's real chat template, which tool calling (Hermes) needs.
#llama-server has no built-in API key auth - it is meant for a trusted internal network.
#For a gated model you must download manually: change -hf below to --model /opt/models/<file.gguf>.
sudo tee /etc/systemd/system/llm-server.service >/dev/null <<'EOF'
[Unit]
Description=llama-server OpenAI-compatible API (CPU inference)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=/opt/models
ExecStart=/opt/llama.cpp/build/bin/llama-server -hf __HF_MODEL__ --host 0.0.0.0 --port __API_PORT__ __CONTEXT_ARG__ --jinja __SERVER_EXTRA_ARGS__
Restart=on-failure
RestartSec=15

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable llm-server.service
sudo systemctl restart llm-server.service
echo "llm-server service started. First start downloads the model from Hugging Face (can take a while)."
echo "Follow progress with: journalctl -u llm-server -f"
echo "Health check once the model is loaded: curl http://localhost:__API_PORT__/health"