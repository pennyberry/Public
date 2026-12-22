#from the proxmox host:
# https://github.com/noon-at-cgn/geforce-sriov/blob/main/docs/vms.md#vm-command-reference
vmID=106
qm stop $vmID
geforce-sriov vm attach $vmID
#if you want to attach a specific GPU type, you can use the -type option. check available types with: 
# geforce-sriov vm types
# geforce-sriov vm attach -type 528 $vmID
qm start $vmID

#on the VM:
sudo su
mkdir -p /mnt/cdrom
mount /dev/sr0 /mnt/cdrom
. /mnt/cdrom/linux/install.sh
nvidia-smi