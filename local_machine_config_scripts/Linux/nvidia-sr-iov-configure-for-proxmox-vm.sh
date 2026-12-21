#from the proxmox host:
# https://github.com/noon-at-cgn/geforce-sriov/blob/main/docs/vms.md#vm-command-reference
vmID=106
qm stop $vmID
geforce-sriov vm attach $vmID
qm start $vmID

#on the VM:
sudo su
mkdir -p /mnt/cdrom
mount /dev/sr0 /mnt/cdrom
. /mnt/cdrom/linux/install.sh
nvidia-smi