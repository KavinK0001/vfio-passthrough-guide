# How to create a Paravirtualized Windows 11 VM with Full GPU Passthrough on ASUS TUF F16 FX607VJB

> **NOTE:** This guide is for the ASUS TUF F16 FX607VJB

# This guide assumes a few things listed below.

1. You are on Arch Linux
2. You are doing this on an ASUS TUF F16 FX607VJB with
   - CPU: Intel Core 5 210H
   - GPU: NVIDIA RTX 3050 6GB variant
   - RAM: 16GB
3. You are using the 'Hybrid' mode in `supergfxctl` or `envycontrol`
4. You already have `qemu` and `virt-manager` installed.
5. You are using GRUB as your bootloader and `mkinitcpio` to generate your initramfs.
6. You have Intel VT-x and VT-d enabled in the BIOS.
7. You have a working libvirt system connection (`qemu:///system`) in `virt-manager` and an active NAT network for the VM.
8. You have `modconf` in the `HOOKS` array in `/etc/mkinitcpio.conf`.
9. If you plan on using the optional VMX setting in Step 2, you have nested virtualization enabled on the Linux host.

# Files required:

1. Tiny11 ISO (optional: you can use a regular Windows 11 ISO as well)
2. Latest version of `virtio-win.iso` (VirtIO guest drivers for paravirtualization). Download it [here](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/)
3. `acpitable.bin`. Emulated battery to satisfy GPU power management requirements. Download it [here](https://asus-linux.org/files/vfio/acpitable.bin).
4. Looking Glass client on Linux host (install method depends on distro)
5. Looking Glass host on Windows 11 guest. This can be downloaded later once the Windows guest has been setup.

# 1. Enable IOMMU & Bind the RTX 3050 to `vfio-pci`

First, verify your RTX 3050's PCIe ID (`10de:25ac`) and isolate it at boot so Arch never loads the proprietary `nvidia` driver onto it.

Check the GPU's PCI address and ID:

```bash
lspci -nn | grep -E "NVIDIA"
```

![NVIDIA PCI ID](assets/01-nvidia-pci-id.png)

Note down the string within square brackets. It is `10de:25ac` for me. This is the PCI ID of our GPU.

Now, open `/etc/default/grub` and add these kernel parameters to `GRUB_CMDLINE_LINUX_DEFAULT`

- `intel_iommu=on` or `amd_iommu=on` depending on your CPU vendor.
- `iommu=pt`
- `vfio-pci.ids=YOURPCIID` for me, it will be `vfio-pci.ids=10de:25ac`

The file should look like this.

![GRUB kernel parameters](assets/02-grub-configuration.png)

Update grub configuration with:

```bash
doas grub-mkconfig -o /boot/grub/grub.cfg
```

Now we have to add a few modules to our `mkinitcpio.conf`. Open `/etc/mkinitcpio.conf`, and add these to the `MODULES` section of `/etc/mkinitcpio.conf`

```text
vfio_pci vfio vfio_iommu_type1
```

It should now look like this:

![mkinitcpio modules](assets/03-mkinitcpio-modules.png)

Now, create a new file `/etc/modprobe.d/vfio.conf`
This is where our vfio config file will reside.

Add these lines to the file:

```text
softdep nvidia pre: vfio-pci
softdep nouveau pre: vfio-pci
```

These lines instruct the kernel to load `vfio-pci` BEFORE the `nvidia` and `nouveau` modules so that vfio can grab the hardware before `nvidia` and `nouveau` does.

![VFIO soft dependencies](assets/04-vfio-configuration.png)

Regenerate the initramfs with:

```bash
doas mkinitcpio -P
```

and reboot your PC.

After reboot, verify that `vfio-pci` owns the NVIDIA GPU using this command:

```bash
lspci -k | grep -E "vfio-pci|NVIDIA"
```

![VFIO driver verification](assets/05-vfio-verification.png)

Look for `Kernel driver in use: vfio-pci` under the NVIDIA GPU.

Now, let's check which devices are in the GPU's IOMMU group. My GPU's PCI address is `0000:01:00.0`. If yours is different, replace it in the command below.

```bash
ls -l /sys/bus/pci/devices/0000:01:00.0/iommu_group/devices/
```

In my case, the RTX 3050 is the only device in the group. If the directory doesn't exist, check that VT-d is enabled in the BIOS and that `intel_iommu=on` appears in `cat /proc/cmdline`. If you see other devices, check the [IOMMU group](https://wiki.archlinux.org/title/PCI_passthrough_via_OVMF#Ensuring_that_the_groups_are_valid) before proceeding.

# 2. Creating the Windows 11 VM

Open `virt-manager` and Enable XML editing through **Edit > Preferences > General > Enable XML editing**

Now, create a new Windows 11 VM and make sure to check **Customize configuration before install**.

Before you begin the installation, go into **Overview** and verify that the chipset is **Q35** and the firmware is **UEFI (OVMF)**. For a standard Windows 11 install, select a Secure Boot configuration with Microsoft keys enrolled and enable Secure Boot in the VM's UEFI settings.

Check the hardware list for **TPM v2.0**. If it's missing, click **Add Hardware > TPM**, select **Emulated** and set the version to **2.0**.

On Arch Linux, you'll need `edk2-ovmf` for UEFI and `swtpm` for the emulated TPM.

![VM creation settings](assets/06-vm-creation.png)

Go into SATA Disk 1, and change the type from `SATA` to `VirtIO`.  Change the cache mode to `writeback` and discard mode to `unmap`

![VirtIO disk settings](assets/07-virtio-disk.png)

Click on Add Hardware at the bottom, and add a new Storage device

- **Device type:** CDROM device
- **Image file:** `virtio-win-xxxxx.iso` (the virtio win drivers)
- **Bus type:** SATA

![VirtIO driver CD](assets/08-virtio-driver-cd.png)

In **CPUs**, enable **Copy host CPU configuration (host-passthrough)** and **Manually set CPU topology**. I increased the allocation from 4 to 8 vCPUs here.

![CPU topology settings](assets/09-cpu-topology.png)

For my VM, I went with **1 socket, 4 cores and 2 threads per core**.

`1 × 4 × 2 = 8 vCPUs`

If you want to keep the same layout and increase the vCPU count later, you can change **Cores**. The socket and thread counts describe what Windows sees, so you can choose a different layout too.

Our Core 5 210H has 4 performance cores with 2 threads each and 4 efficiency cores with 1 thread each. Choosing 4 cores and 2 threads in virt-manager doesn't automatically pin the VM to the performance cores.

![vCPU topology chart](assets/10-vcpu-topology-chart.png)

The chart shows a few example layouts. Keep in mind that the 16-vCPU examples exceed this laptop's 12 logical CPUs.

Now, go into **Devices > NIC** and change the type to  `virtio`

![VirtIO network adapter](assets/11-virtio-network.png)

and click **Apply**.

Next, click on **Add Hardware** and add an **RNG Device** with the default settings.

![RNG device](assets/12-rng-device.png)

Next, go under **Overview > XML** and replace the `<hyperv>` with the below

```xml
    <hyperv mode="custom">
      <relaxed state="on"/>
      <vapic state="on"/>
      <spinlocks state="on" retries="8191"/>
      <vpindex state="on"/>
      <runtime state="on"/>
      <synic state="on"/>
      <stimer state="on">
        <direct state="on"/>
      </stimer>
      <reset state="on"/>
      <vendor_id state="on" value="1234567890ab"/>
      <frequencies state="on"/>
      <reenlightenment state="on"/>
      <tlbflush state="on"/>
      <ipi state="on"/>
      <evmcs state="on"/>
    </hyperv>
```

> **NOTE:** The below is for Intel CPUs only.

Click **Apply**.

Now, paste this block of code just under the `<topology>` line.

```xml
<feature policy="require" name="vmx"/>
```

![VMX feature in XML](assets/13-vmx-feature.png)

This makes sure that Intel VTX is enabled for the VM.

Now, click **Add Hardware** and add a Channel with these settings

![QEMU guest agent channel](assets/14-qemu-guest-agent.png)

This is the QEMU guest agent that allows for native communication between the WIndows guest and Linux host

Now you can click on **Begin Installation**

During the installation, when it asks you for location to install Windows 11, you will not notice any drives, because the `VirtIO` drivers aren't loaded yet.

![Windows disk selection](assets/15-windows-disk-selection.png)

To load them, click on **Load Driver > Browse > CD Drive virtio-win-x.x.xxx > viostor > w11 > amd64 > OK**

![VirtIO driver folder](assets/16-virtio-driver-folder.png)

Select the driver and click install.

![Storage driver selection](assets/17-storage-driver-selection.png)

If you get to the network setup screen and Windows can't find your Ethernet adapter, click **Install driver** if available and browse to `NetKVM\w11\amd64` on the VirtIO CD.

If you don't see that option, press **Shift + F10** to open Command Prompt. Use `dir D:\`, `dir E:\` and so on to find the drive containing the `NetKVM` folder. Replace `E:` below with that drive letter.

```cmd
pnputil /add-driver E:\NetKVM\w11\amd64\netkvm.inf /install
```

Close Command Prompt, finish setting up Windows and proceed to Step 3.

# 3. Configuring newly created Windows VM with `virtio` drivers and a few general tweaks.

After installation, go to **File Manager** and open the **virtio-win** CD drive.

![VirtIO CD in File Explorer](assets/18-virtio-cd.png)

Run `virtio-win-guest-tools.exe`

![VirtIO guest tools installer](assets/19-virtio-guest-tools.png)

Go through and finish the setup. 
After its done, shut down the VM.

You can now remove the **virtio-win.iso** CDROM from Devices and boot back into Windows.

## Now we will apply a few general tweaks for a smoother desktop experience.

Go to **services.msc** and disable the **SysMain** service.

Now, go to **regedit** and navigate to this path.

```text
Computer\HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows
```

Right click **Windows** and create a new key named **Explorer** 

Inside **Explorer** create New and select **DWORD (32-bit value)**. Name it `DisableSearchBoxSuggestions` and set value to **1**.

![Explorer registry policy](assets/20-explorer-registry.png)

## Now we will disable unnecessary scheduled tasks.

Press **Win + R** and type **taskschd.msc**

Go under **Task Scheduler Library > Microsoft > Windows > Application Experience** and look for **ProgramDataUpdater** 

Disable these scheduled tasks

- **Task Scheduler Library > Microsoft > Windows > Autochk** and look for **Proxy**
- **Task Scheduler Library > Microsoft > Windows > Customer Experience Improvement Program** and look for **Consolidator**
- **Task Scheduler Library > Microsoft > Windows > Customer Experience Improvement Program** and look for **UsbCeip**
- **Task Scheduler Library > Microsoft > Windows > DiskDiagnostic** and look for **Microsoft-Windows-DiskDiagnosticDataCollector**
- **Task Scheduler Library > Microsoft > Windows > Maps** and look for **MapsToastTask** and **MapsUpdateTask**
- **Task Scheduler Library > Microsoft > Windows > RetailDemo** and look for **CleanupOfflineContent**
- **Task Scheduler Library > Microsoft > Windows > Windows Error Reporting** and look for **Queue Reporting**

## Now lets disable certain visual effects

Press **Win + R** and type **sysdm.cpl**, and navigate to **Advanced > Performance > Settings**

Adjust these to your preferences.

![Windows visual effects](assets/21-windows-visual-effects.png)

Shut down Windows completely and wait for virt-manager to show **Shutoff** before moving on to Step 4.

# 4. Passing the NVIDIA GPU to the Windows Guest.

Go ahead and change the opening tag in the **XML** for the VM to this.

```xml
<domain xmlns:qemu="http://libvirt.org/schemas/domain/qemu/1.0" type="kvm">
```

![QEMU namespace](assets/22-qemu-namespace.png)

This allows QEMU to take custom command line arguments.

Now, copy over the Fake Battery `acpitable.bin` to `/var/lib/libvirt/images`, and run this command to adjust permissions

```bash
doas chmod 644 /var/lib/libvirt/images/acpitable.bin
```

- 6 - Owner Read AND Write
- 4 - Group Read
- 4 - Everyone else Read

![Battery file permissions](assets/23-battery-file-permissions.png)

Now, add this snippet at the bottom of the XML, right before `</domain>`

```xml
<qemu:commandline> 
	<qemu:arg value='-acpitable'/> 
	<qemu:arg value='file=/var/lib/libvirt/images/acpitable.bin'/> </qemu:commandline>
```

![ACPI table arguments](assets/24-acpi-table-arguments.png)

After this, click **Add Hardware > PCI host device** and select the NVIDIA GPU.

![NVIDIA PCI host device](assets/25-pci-host-device.png)

Now you can install the NVIDIA game ready drivers from NVIDIA's website

Reboot the VM after installation. 

# 5. Setting up Looking Glass and Virtual Display Driver on the Windows 11 guest and host

## On the Linux host:

Shut down the Windows VM and head back to Arch Linux.

First, make sure you have `dkms` and the appropriate kernel headers installed. I am using `linux-zen`, so for me it will be `linux-zen-headers`. If you are using the regular `linux` kernel, install `linux-headers` instead.

Install `looking-glass` and `looking-glass-module-dkms` from the AUR.

Verify that the module has been built and installed for your kernel using:

```bash
dkms status
```

## Configuring KVMFR

Before we proceed, we need to decide how much shared memory we want to allocate to Looking Glass.

This depends on the resolution of your virtual display and whether or not you are using HDR.

| Resolution | SDR | HDR |
| --- | --- | --- |
| 1920x1080 | 32 MiB | 64 MiB |
| 1920x1200 | 32 MiB | 64 MiB |
| 2560x1440 | 64 MiB | 128 MiB |
| 3840x2160 | 128 MiB | 256 MiB |

Since our laptop has a native resolution of 1920x1200 and I am using SDR, I will be allocating 32 MiB.

Now, create a new file `/etc/modprobe.d/kvmfr.conf` and add this line to it.

```conf
options kvmfr static_size_mb=32
```

Next, create another file `/etc/modules-load.d/kvmfr.conf` and add this line to it.

```conf
kvmfr
```

This makes sure that the `kvmfr` kernel module gets loaded automatically every time we boot into Linux.

## Setting up permissions for `/dev/kvmfr0`

Create a new file `/etc/udev/rules.d/99-kvmfr.rules` and add this line to it.

```udev
SUBSYSTEM=="kvmfr", OWNER="YOURUSERNAME", GROUP="kvm", MODE="0660"
```

Replace `YOURUSERNAME` with your Linux username.

Now, what exactly does this rule do?

- `SUBSYSTEM=="kvmfr"` applies this rule to KVMFR devices.
- `OWNER="YOURUSERNAME"` makes your Linux user the owner of the device.
- `GROUP="kvm"` assigns the device to the `kvm` group.
- `MODE="0660"` gives both the owner and group read and write permissions.

By default, the system instance of libvirt on Arch Linux runs QEMU under the `libvirt-qemu` user. This user is already a member of the `kvm` group.

You can verify this using:

```bash
id libvirt-qemu
```

You should see `kvm` listed under groups.

This gives our Linux user access through the owner permissions and QEMU access through the group permissions. If you’ve changed the user or group in `/etc/libvirt/qemu.conf`, check that the account running QEMU has access too.

Now, reload the udev rules and load the kernel module using:

```bash
doas udevadm control --reload-rules
doas modprobe kvmfr
```

If you already had the module loaded before configuring it, reboot your PC.

Verify that the device has been created using:

```bash
ls -lh /dev/kvmfr0
```

The output should look something like this.

```text
crw-rw---- 1 YOURUSERNAME kvm 235, 0 Dec 31 13:15 /dev/kvmfr0
```

Notice the `c` at the beginning. This tells us that `/dev/kvmfr0` is a character device. Make sure you see it before booting the VM with IVSHMEM.

We also need to allow QEMU to access the device through libvirt’s cgroup settings.

Now, open `/etc/libvirt/qemu.conf` and look for `cgroup_device_acl`.

Uncomment the entire `cgroup_device_acl` block if it is commented out and add this entry to the list.

```conf
"/dev/kvmfr0",
```

It should now look something like this.

```conf
cgroup_device_acl = [
    "/dev/null", "/dev/full", "/dev/zero",
    "/dev/random", "/dev/urandom",
    "/dev/ptmx", "/dev/userfaultfd",
    "/dev/kvmfr0"
]
```

> **NOTE:** Make sure to keep any other entries that you already have in this list.

Save the file and restart libvirt using:

```bash
doas systemctl restart libvirtd
```

If your system uses modular libvirt daemons, restart `virtqemud` instead.

```bash
doas systemctl restart virtqemud
```

## Adding IVSHMEM to the Windows VM

Open `virt-manager` and go into **Overview > XML** of your Windows VM.

Remember the `<qemu:commandline>` section we added in Step 4 for the fake battery?

We are going to add a few more lines to it.

Add these lines just before the closing `</qemu:commandline>` tag.

```xml
<qemu:arg value='-device'/>
<qemu:arg value='{"driver":"ivshmem-plain","id":"shmem0","memdev":"looking-glass"}'/>
<qemu:arg value='-object'/>
<qemu:arg value='{"qom-type":"memory-backend-file","id":"looking-glass","mem-path":"/dev/kvmfr0","size":33554432,"share":true}'/>
```

Your entire `<qemu:commandline>` section should now look like this.

```xml
<qemu:commandline>
    <qemu:arg value='-acpitable'/>
    <qemu:arg value='file=/var/lib/libvirt/images/acpitable.bin'/>
    <qemu:arg value='-device'/>
    <qemu:arg value='{"driver":"ivshmem-plain","id":"shmem0","memdev":"looking-glass"}'/>
    <qemu:arg value='-object'/>
    <qemu:arg value='{"qom-type":"memory-backend-file","id":"looking-glass","mem-path":"/dev/kvmfr0","size":33554432,"share":true}'/>
</qemu:commandline>
```

Now, what is this ridiculously long number `33554432`?

That’s the amount of shared memory we allocated earlier, expressed in bytes :P

`32 × 1024 × 1024 = 33554432`

If you decided to allocate a different amount of shared memory, change the `size` value to match the `static_size_mb` value you used in `/etc/modprobe.d/kvmfr.conf`.

| Shared memory | Size in bytes |
| --- | --- |
| 32 MiB | 33554432 |
| 64 MiB | 67108864 |
| 128 MiB | 134217728 |
| 256 MiB | 268435456 |

Click **Apply** and boot into the Windows VM. Keep the emulated display enabled until Step 7.

## On the Windows guest:

1. Download [Looking Glass Windows Host](https://looking-glass.io/downloads) and go through the installation setup. Make sure you download the same version as your Linux client. In my case, it’s **B7**, which comes bundled with the IVSHMEM driver.

2. Download the **VirtualDriverControl** portable `.exe` for x64 Windows from [MikeTheTech’s Virtual Display Driver releases](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases) and open it.

3. Go into **Dashboard > Display driver lifecycle** and click **Download & install**.

4. Once you see **Driver online**, set the number of virtual displays to **1**.

5. Create a resolution profile with your monitor’s native resolution and refresh rate. In my case, it’s **1920x1200 @ 144 Hz**.

6. Go under **GPU** on the sidebar and select the RTX 3050 as the render adapter.

7. Go into **Settings > System > Display** and select **Extend these displays**. Click **Identify** to figure out which display is which.

8. Select the display created by VDD, set the resolution and check **Make this my main display**.

9. Go into **Advanced display**, select the VDD display and set the refresh rate. Verify that both the resolution and refresh rate match the profile you created earlier.

10. Reboot the Windows VM.

We can now move on to Step 6.

# 6. Configuring Looking Glass on the Linux host


Open a terminal and run:

```bash
looking-glass-client -f /dev/kvmfr0
```

This confirms that `looking-glass` works


Now, I don't want to type out `-f /dev/kvmfr0` every single time I want to launch Looking Glass.

So lets create a configuration file for it.

Create a new file named `.looking-glass-client.ini` in your home directory.

```bash
nano ~/.looking-glass-client.ini
```

Add the following lines to it.

```ini
[app]
shmFile=/dev/kvmfr0
allowDMA=yes

[win]
fullScreen=yes

[input]
escapeKey=KEY_RIGHTALT
```


- `shmFile` tells Looking Glass where our shared memory device is located.
- `allowDMA` allows Looking Glass to use DMA transfers when supported.
- `fullScreen` makes Looking Glass launch in fullscreen.
- `escapeKey` changes the default Looking Glass escape key from Scroll Lock to Right Alt.

Save the file and exit.

You can now launch Looking Glass by simply running:

```bash
looking-glass-client
```

Make sure that Looking Glass is displaying the virtual display we created using VDD and that you can interact with the Windows desktop.

# 7. Removing the emulated display

Now that we have confirmed that Looking Glass is working, we can finally get rid of the emulated display.

Shut down the Windows VM.

Open `virt-manager` and go into the hardware details of your Windows VM.

Select your **Video** device and change the model to **None**.


Click **Apply**.

> **NOTE:** Do not remove the **Display Spice** device. Looking Glass can use SPICE for keyboard input, mouse input, audio and clipboard sharing.

Now, boot the Windows VM again and launch Looking Glass.

```bash
looking-glass-client
```


And there we have it.

A Windows 11 VM with full GPU passthrough running directly on our laptop without the need for an external monitor!!!!


**NOTE:** I also created a script called `gpu-toggle.sh` to switch my gpu from being bound to `vfio-pci` and `nvidia` without a reboot. I have included it in the root of the GitHub repo.

