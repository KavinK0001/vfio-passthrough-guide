#!/usr/bin/env bash
# RTX 3050 driver switch for Arch and win11.
set -euo pipefail
export LC_ALL=C PATH=/usr/bin:/usr/sbin:/bin:/sbin

# The vm's name within libvirt is assumed to be win11. You can change this according to your convenience
vm=win11
pci=0000:01:00.0
dev=/sys/bus/pci/devices/$pci

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
bold='' accent='' reset='' green='' red='' blue=''
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then
    bold=$'\e[1m'
    accent=$'\e[1;36m'
    green=$'\e[1;32m'
    red=$'\e[1;31m'
    blue=$'\e[1;34m'
    reset=$'\e[0m'
fi

# Format only display text. Driver names used by sysfs stay plain.
driver_label() {
    case "$1" in
        nvidia)   printf '%sNVIDIA%s' "$green" "$reset" ;;
        vfio-pci) printf '%svfio-pci%s' "$red" "$reset" ;;
        unbound)  printf '%sunbound%s' "$blue" "$reset" ;;
        *)        printf '%s' "$1" ;;
    esac
}

show_help() {
    cat <<HELP

  ${bold}GPU Toggle${reset}  ·  RTX 3050  ·  $pci

  ${accent}Usage${reset}
    ./${0##*/} [option]

  ${accent}Default switch${reset}  (no option)
    ${red}vfio-pci${reset}            →  ${green}NVIDIA${reset} on Arch
    ${green}NVIDIA${reset} or ${blue}unbound${reset}   →  VFIO for $vm

  ${accent}Options${reset}
    ${green}--arch${reset}       Load the ${green}NVIDIA${reset} driver for Arch
    ${red}--vfio${reset}       Bind the GPU to ${red}vfio-pci${reset} for $vm
    ${blue}--unbind${reset}     Leave the GPU ${blue}unbound${reset}
    ${bold}--status${reset}     Show the current driver and VM state
    ${bold}-h, --help${reset}   Show this menu

  Before switching, shut down $vm and close apps using the GPU.

HELP
}

case "$#:${1-}" in
    0:|1:--status|1:--arch|1:--vfio|1:--unbind) ;;
    1:--help|1:-h) show_help; exit 0 ;;
    *) die "Invalid arguments. Run ./${0##*/} --help for usage." ;;
esac
if (( EUID != 0 )) && [[ ${1-} != --status ]]; then
    exec doas /usr/bin/bash "$(realpath -- "$0")" "$@"
fi
[[ -d $dev ]] || die "$pci is missing."
[[ $(<"$dev/vendor") == 0x10de && $(<"$dev/device") == 0x25ac ]] ||
    die "$pci is not the expected NVIDIA GPU."

driver() {
    if [[ -L $dev/driver ]]; then
        basename "$(readlink -e "$dev/driver")" || return 1
    else
        echo unbound
    fi
}
state() { virsh -c qemu:///system domstate "$vm"; }
require_off() {
    local s
    s=$(state) || die "Cannot verify VM state. Refusing to toggle."
    [[ $s == 'shut off' ]] || die "$vm is '$s'. Shut it off completely first."
}
if [[ ${1-} == --status ]]; then
    printf '%s driver: %s\n' "$pci" "$(driver_label "$(driver)")"
    s=$(state) || die "Cannot read VM state. Try doas bash $0 --status"
    printf '%s: %s\n' "$vm" "$s"
    exit 0
fi

exec 9>/run/gpu-toggle-win11.lock
flock -n 9 || die "Another toggle is in progress."
require_off
before=$(driver)
group=$(readlink -e "$dev/iommu_group") || die "Missing IOMMU group."
shopt -s nullglob
members=("$group"/devices/*)
[[ ${#members[@]} == 1 && ${members[0]##*/} == "$pci" ]] ||
    die "GPU is no longer isolated in its IOMMU group."

check_users() {
    local rc
    (( $# )) || return 0
    command -v fuser >/dev/null || die "Install psmisc for fuser."
    if fuser -v "$@"; then
        die "GPU is in use. Close the listed processes first."
    else
        rc=$?
        [[ $rc == 1 ]] || die "GPU usage check failed."
    fi
}

finish_arch() {
    modprobe -a nvidia_modeset nvidia_uvm nvidia_drm ||
        die "NVIDIA attached, but additional modules failed to load."
    nvidia-smi -i "$pci" --query-gpu=name,driver_version --format=csv ||
        die "NVIDIA attached, but nvidia-smi could not verify the GPU."
}
case "${1-}" in
    --arch) target=nvidia ;;
    --vfio) target=vfio-pci ;;
    --unbind) target=unbound ;;
    '') if [[ $before == vfio-pci ]]; then target=nvidia; else target=vfio-pci; fi ;;
esac
if [[ $before == "$target" ]]; then
    printf '%s already %s\n' "$pci" "$(driver_label "$target")"
    if [[ $target == nvidia ]]; then finish_arch; fi
    exit 0
fi
override=$target
if [[ $target == unbound ]]; then override=none; fi
[[ $(<"$dev/boot_vga") == 0 ]] || die "Refusing to switch the boot GPU."
nodes=()
case "$before" in
    vfio-pci)
        [[ ! -e /dev/vfio/${group##*/} ]] || nodes+=("/dev/vfio/${group##*/}")
        for entry in "$dev"/vfio-dev/vfio*; do
            nodes+=("/dev/vfio/devices/${entry##*/}")
        done
        ;;
    unbound) ;;
    nvidia|nouveau)
        for node in /dev/nvidia[0-9]* /dev/nvidiactl /dev/nvidia-uvm* /dev/nvidia-modeset; do
            [[ -c $node ]] && nodes+=("$node")
        done
        for entry in "$dev"/drm/card[0-9]* "$dev"/drm/renderD*; do
            [[ -c /dev/dri/${entry##*/} ]] && nodes+=("/dev/dri/${entry##*/}")
        done
        ;;
    *) die "Unexpected driver '$before'. Leaving it alone." ;;
esac

# Restore the original override if a step fails. Never force a second detach.
old=$(<"$dev/driver_override")
[[ $old != '(null)' ]] || old=''
on_failure() {
    local rc=$?
    if (( rc != 0 )); then
        printf '%s\n' "$old" > "$dev/driver_override" || echo "Override restore failed." >&2
        printf 'Toggle incomplete. Current driver: %s\n' "$(driver)" >&2
    fi
}
check_users "${nodes[@]}"
if [[ $target != unbound ]]; then
    modprobe -n "$target" || die "Missing module $target."
fi
require_off
[[ $(driver) == "$before" ]] || die "Driver changed during checks. Try again."
trap on_failure EXIT
printf '%s\n' "$override" > "$dev/driver_override"
if [[ $before != unbound ]]; then
    printf '%s\n' "$pci" > "$dev/driver/unbind"
fi
if [[ $target != unbound ]]; then
    modprobe "$target"
fi
if [[ $target != unbound && $(driver) == unbound ]]; then
    printf '%s\n' "$pci" > /sys/bus/pci/drivers_probe
fi
after=$(driver)
[[ $after == "$target" ]] || die "Expected $target, found $after."
trap - EXIT
printf '%s: %s -> %s\n' "$pci" "$(driver_label "$before")" "$(driver_label "$after")"
if [[ $after == nvidia ]]; then finish_arch; fi
