#!/bin/bash
# Geforce-sriov vGPU bring-up: RTX 3080 Ti on Supermicro H11SSL-i (EPYC 7001 Naples), Proxmox
# this is tested using proxmox 9.3.1, kernel 7.0.14-35-pve, nvidia 3080ti (0000:21:00.0),
# and amd epyc naples cpu (7001) running on a supermicro h11ssl-i board
# reference: https://github.com/noon-at-cgn/geforce-sriov
#
# Run ON THE PROXMOX HOST AS ROOT, in order, with reboots where written.
# The stock instructions fail on this board with:
#   pci 0000:21:00.0: VF BAR 0 [mem size 0x00400000]: can't assign; no space
#   pci-pf-stub 0000:21:00.0: not enough MMIO resources for SR-IOV
# because BIOS gives the GPU root port only a 17 MiB 32-bit MMIO window and the
# SR-IOV capability is never visible to BIOS at POST (it is software-armed), so
# BIOS never reserves VF space. Two extra fixes are needed (both below):
#   A) a one-line patch to the geforce_sriov.ko PCI helper so the kernel sizes
#      VF BAR apertures for YOUR vf count (4) instead of the hardware totalvfs (16)
#   B) a boot script that link-disables an unused SoC bridge and forces a full
#      PCI reassignment so the kernel re-packs root-port windows and grows the
#      GPU port window from 17M to 21M (no BIOS option can do this)
#
# BIOS: turn on "Above 4G Decoding". "SR-IOV Support" does not matter here
# (measured: BIOS 3.7 still gives the same 17M window; the VF capability never
# exists at POST). H11SSL-i has NO Resizable BAR option - not needed.

set -e
PF=0000:21:00.0          # the 3080 Ti
GPU_PORT=0000:20:01.1    # root port the GPU sits behind
SOC_PORT=0000:20:07.1    # unused AMD internal GPP (feeds bus 26: xHCI + PSP) - sacrificed for MMIO space
VFS=4
VGPU_TYPE=526            # RTXA6000-3Q profile in the tool's type table
GSVER=0.6.5
BUNDLE=/opt/vGPU/NVIDIA-GRID-Linux-KVM-620.70.04-620.70.06-621.14.zip

############################################################
# STEP 0 - kernel boot parameters
############################################################
#append pci=realloc to the kernel boot parameters in /etc/default/grub and run update-grub
existing_grub_config=$(grep "GRUB_CMDLINE_LINUX_DEFAULT" /etc/default/grub)
if ! echo "$existing_grub_config" | grep -q pci=realloc; then
  new_grub_config="${existing_grub_config%\"} pci=realloc\""
  sed -i "s|$existing_grub_config|$new_grub_config|" /etc/default/grub
  update-grub
fi

#append to /etc/kernel/cmdline (only if that file exists on your install)
if [ -f /etc/kernel/cmdline ] && ! grep -q pci=realloc /etc/kernel/cmdline; then
  echo "pci=realloc" >> /etc/kernel/cmdline
  proxmox-boot-tool refresh
fi

############################################################
# STEP 1 - driver bundle plus host packages
############################################################
# download and save the vGPU driver package to your proxmox host that has the gpu installed
# save it to /opt/vGPU
# https://alist.homelabproject.cc/foxipan/vGPU
mkdir -p /opt/vGPU

#pre-reqs
#https://github.com/noon-at-cgn/geforce-sriov/blob/main/docs/getting-started.md#install-host-packages
apt install -y pve-nvidia-vgpu-helper make pciutils patch
pve-nvidia-vgpu-helper setup
reboot   # REBOOT HERE, then continue after this line

############################################################
# STEP 2 - install geforce-sriov
############################################################
# 1. Install geforce-sriov (release tarball ships pre-built static binary; compiles minimal C hook)
cd /opt/vGPU
wget -nc https://github.com/noon-at-cgn/geforce-sriov/releases/download/v${GSVER}/geforce-sriov-${GSVER}.tar.gz
tar xzf geforce-sriov-${GSVER}.tar.gz
cd geforce-sriov-${GSVER}
make install

# 2. Run the dry-run
geforce-sriov setup --dry-run --bundle $BUNDLE

# 3. Actual setup. Flags that matter on this board:
#    --vf-bar1 off       no VF BAR1 resize (H11SSL-i has no resizable bar; 256 MiB/VF tier)
#    --p2p off           single GPU host
#    --vfs 4             your VF count; the aperture patch below sizes everything from this
#    --dc-unlocks off    stay on the conservative unlocked feature set
#    --mechanisms ...=vfcount   tells the PCI helper to intercept the standard SR-IOV cap
#    --host-cuda on      host CUDA/NVENC userland plus nvidia-uvm, needed for
#                        containers (STEP 8) and host-side CUDA next to the vGPU VMs
geforce-sriov setup --yes --vf-bar1 off --p2p off --vfs $VFS --dc-unlocks off \
  --mechanisms $PF=vfcount --host-cuda on --gpu $PF --bundle $BUNDLE --accept-nvidia-license

# explicitly pick the vGPU type so activate-finish writes current_vgpu_type on each VF
# (manual sysfs writes fail with EINVAL outside the tool's own flow - let the tool do it)
# if this prints "setting current_vgpu_type=... failed: invalid argument", ignore it;
# it lands in config and the boot phase applies it.
geforce-sriov setup --yes --skip-driver --gpu $PF --bundle $BUNDLE \
  --accept-nvidia-license --type $VGPU_TYPE

############################################################
# STEP 3 - patch the PCI helper so VF apertures fit (fix A)
############################################################
# The kernel sizes each VF BAR aperture as per-VF size x reported totalvfs at
# probe time. Hardware says 16 VFs, so VF BAR0 wants 16 x 256 KiB = 4 MiB plus
# alignment even though you only run 4. The vfcount mechanism only ever RAISES
# totalvfs (gs_vf_raise); this patch swaps in a min() (gs_vf_cap) so it can
# also cap it at your configured VF count.
SRC=/usr/src/geforce-sriov-${GSVER}
python3 - <<'PYEOF'
import re, shutil, sys, os
src = "/usr/src/geforce-sriov-0.6.5/geforce_sriov.c"
txt = open(src).read()
if "gs_vf_cap" in txt:
    print("already patched"); sys.exit(0)
helper = """
/* cap (min) instead of raise for standard-chain PFs so the kernel sizes IOV
 * apertures from the configured VF count on MMIO-starved hosts. */
static u32 gs_vf_cap(u32 bits, u32 want)
{
\treturn (bits && want && bits > want) ? want : bits;
}

static int gs_ops_read("""
assert "static int gs_ops_read(" in txt, "source layout changed - patch by hand"
txt = txt.replace("static int gs_ops_read(", helper, 1)
n = txt.count("gs_vf_raise(")
txt = re.sub(r"gs_vf_raise\(", "gs_vf_cap(", txt)
print(f"patched {n} call sites in {src}")
open(src, "w").write(txt)
PYEOF

# rebuild the module against the running kernel and install it over the dkms copy
cd /root
rm -rf gs-patched && cp -a $SRC gs-patched
cd gs-patched
make KDIR=/lib/modules/$(uname -r)/build
KO=/lib/modules/$(uname -r)/updates/dkms/geforce_sriov.ko
cp -a $KO ${KO}.orig || true     # keep the stock copy
cp geforce_sriov.ko $KO
depmod -a
reboot   # REBOOT HERE (steps 4 and 5 install first; they boot after this reboot)

############################################################
# STEP 4 - boot-time MMIO re-pack script (fix B)
############################################################
# NOTE: sacrifices the AMD xHCI plus PSP on the dead link - BMC virtual-KVM USB
# keyboard/mouse and that controller's ports are gone while the OS runs. PS/2,
# BMC SOL serial, and SSH are unaffected.
cat > /usr/local/sbin/geforce-mmio-fix.sh <<EOF
#!/bin/bash
# Re-pack root bus 0000:20 MMIO windows (H11SSL-i VF BAR0 fix for geforce-sriov).
# Link-disable the SoC internal port feeding bus 26 (xHCI+PSP we do not need),
# remove that block plus the GPU root port, then a GLOBAL rescan makes the
# kernel re-pack root-port windows: the GPU port grows 17M to 21M and the VF
# BAR0 aperture finally assigns. A plain remove does not stick - any rescan
# re-enumerates the SoC bridge and it first-fits the freed gap, hence Link Disable.
exec >/var/log/geforce-mmio-fix.log 2>&1
set -x
PF=$PF
PORT=$GPU_PORT
SOC=$SOC_PORT
[ -e /sys/bus/pci/devices/\$PORT ] || exit 0
[ "\$(cat /sys/bus/pci/devices/\$PF/sriov_numvfs 2>/dev/null)" = $VFS ] && exit 0

setpci -s \$SOC CAP_EXP+0x10.w=0x0010:0x0010   # PCIe LnkCtl Link Disable
sleep 1
for d in /sys/bus/pci/devices/\$SOC/0000:26:*; do
  d=\$(basename \$d)
  drv=\$(basename "\$(readlink /sys/bus/pci/devices/\$d/driver)" 2>/dev/null)
  [ -n "\$drv" ] && echo \$d > /sys/bus/pci/drivers/\$drv/unbind
done
sleep 1
for d in /sys/bus/pci/devices/\$SOC/0000:26:*; do
  [ -e "\$d" ] && echo 1 > "\$d/remove"
done
[ -e /sys/bus/pci/devices/\$SOC ] && echo 1 > /sys/bus/pci/devices/\$SOC/remove
sleep 1
[ -e /sys/bus/pci/devices/\$PORT ] && echo 1 > /sys/bus/pci/devices/\$PORT/remove
sleep 1
echo 1 > /sys/bus/pci/rescan
sleep 3

# enable VFs while the PF is on pci-pf-stub (nvidia refuses sysfs sriov)
drv=\$(basename "\$(readlink /sys/bus/pci/devices/\$PF/driver)" 2>/dev/null)
if [ "\$drv" = nvidia ]; then
  echo \$PF > /sys/bus/pci/drivers/nvidia/unbind
  sleep 1
fi
echo pci-pf-stub > /sys/bus/pci/devices/\$PF/driver_override
echo \$PF > /sys/bus/pci/drivers/pci-pf-stub/bind 2>/dev/null
sleep 1
echo $VFS > /sys/bus/pci/devices/\$PF/sriov_numvfs
exit 0
EOF
chmod 755 /usr/local/sbin/geforce-mmio-fix.sh

############################################################
# STEP 5 - systemd wiring: run the fix before geforce-sriov-activate
############################################################
cat > /etc/systemd/system/geforce-mmio.service <<'EOF'
[Unit]
Description=Re-pack root bus 0000:20 MMIO windows for geforce-sriov (H11SSL-i VF BAR0 fix)
DefaultDependencies=no
After=systemd-modules-load.service geforce-sriov-livepatch.service
Before=geforce-sriov-activate.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/geforce-mmio-fix.sh

[Install]
WantedBy=multi-user.target
EOF

mkdir -p /etc/systemd/system/geforce-sriov-activate.service.d
cat > /etc/systemd/system/geforce-sriov-activate.service.d/mmio-fix.conf <<'EOF'
[Unit]
Requires=geforce-mmio.service
After=geforce-mmio.service
EOF

systemctl daemon-reload
systemctl enable geforce-mmio.service
reboot   # FINAL REBOOT, then verify below

############################################################
# STEP 6 - verify (after final reboot)
############################################################
# all three must be "active":
systemctl is-active geforce-mmio geforce-sriov-activate geforce-sriov-activate-finish
# expect 4 and 4:
cat /sys/bus/pci/devices/$PF/sriov_totalvfs /sys/bus/pci/devices/$PF/sriov_numvfs
# expect the window grown to about 21M (was 17M):
lspci -vv -s $GPU_PORT | grep "Memory behind bridge"
# expect "ready 4/4 $VGPU_TYPE" and "1 of 1 selected GPUs ready":
geforce-sriov status
# per-VF, expect driver=nvidia and current_vgpu_type=$VGPU_TYPE:
for f in 4 5 6 7; do d=/sys/bus/pci/devices/0000:21:00.$f; echo "21:00.$f $(basename $(readlink $d/driver)) type=$(cat $d/nvidia/current_vgpu_type)"; done
# failure log to read if anything above is wrong:
cat /var/log/geforce-mmio-fix.log

############################################################
# STEP 7 - attach a VM
############################################################
# writes hostpci0: <VF>,pcie=1,mdev=nvidia-$VGPU_TYPE into the VM config
# (backs up the old VM conf to /var/lib/geforce-sriov/vm-backups/).
# It warns if the VM is not OVMF/UEFI - SeaBIOS works on this box, but switch
# to bios: ovmf plus q35 if you ever need bigger VF BAR1.
# geforce-sriov vm attach <VMID>
# qm start <VMID>
# the vGPU shows up live:
# nvidia-smi vgpu
# Guest: install stock R580/R620 GRID vGPU driver plus the guest tools from
# local:iso/geforce-sriov-guest-tools.iso (mounted in the guest). Guests need
# normal NVIDIA License System licensing.

############################################################
# NOTES
############################################################
# - After a kernel update the dkms rebuild uses /usr/src (already patched in
#   step 3), so the aperture patch survives. If you rerun 'geforce-sriov setup'
#   with a new bundle, check: grep -c gs_vf_cap /usr/src/geforce-sriov-*/geforce_sriov.c
#   and rebuild plus copy the .ko again if it went back to 0.
# - If a BIOS update or hardware change shrinks the window again, the symptom
#   is 'can't assign; no space' in dmesg; read /var/log/geforce-mmio-fix.log
#   and github.com/noon-at-cgn/geforce-sriov docs/recovery.md.
# - 'geforce-sriov report' collects a compat report for upstream bug reports.
