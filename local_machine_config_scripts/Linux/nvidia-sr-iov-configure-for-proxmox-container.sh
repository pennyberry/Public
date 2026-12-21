pctid=108
pct set $pctid --dev0 /dev/nvidia0,mode=0666 --dev1 /dev/nvidiactl,mode=0666 --dev2 /dev/nvidia-uvm,mode=0666 --dev3 /dev/nvidia-uvm-tools,mode=0666
pct push $pctid /var/lib/geforce-sriov/nvidia/NVIDIA-Linux-x86_64-620.70.06-grid.run /root/nvidia.run
pct exec $pctid -- sh /root/nvidia.run --no-kernel-modules --silent
#if you get a modprobe error, you may need to install it:
# pct exec $pctid -- apt-get install -y -qq kmod
pct exec $pctid -- nvidia-smi --query-gpu=name,driver_version