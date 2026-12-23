wget https://github.com/JakeATX/llamAmpere/releases/download/v0.9.2/llamampere-v0.9.2-linux-x86_64-cuda12-server.tar
tar -xf llamampere-v0.9.2-linux-x86_64-cuda12-server.tar
cd llamampere-v0.9.2-linux-x86_64-cuda12-server
#copy llm files to ./LLMs folder - this uses gguf format
./llamampere-v0.9.2-linux-x86_64-cuda12-server/llama-server -m ./LLMs/DeepSeek-V4.1-Flash-1214-UD-IQ3_S-00001-of-00008.gguf --port 8080 --host 0.0.0.0 -np 1 -c 8192 -ncmoe auto --moe-cache-cpu-share 0.5 --load-mode none