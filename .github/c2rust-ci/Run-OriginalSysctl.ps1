param(
    [Parameter(Mandatory)][string] $LinuxSource,
    [Parameter(Mandatory)][string] $Evidence
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$LinuxSource = (Resolve-Path $LinuxSource).Path
$Evidence = (Resolve-Path $Evidence).Path
$Archive = "$Evidence/sysctl-initramfs.cpio.gz"
$Qemu = $env:QEMU_BIN
if (-not $Qemu) { $Qemu = 'qemu-system-x86_64' }
$Timeout = $env:QEMU_TIMEOUT
if (-not $Timeout) { $Timeout = '420' }
$QemuOptions = @()
if ($env:QEMU_BIOS_DIR) { $QemuOptions += @('-L',$env:QEMU_BIOS_DIR) }
if ($env:QEMU_BIOS_ROM) { $QemuOptions += @('-bios',$env:QEMU_BIOS_ROM) }

python3 "$PSScriptRoot/sysctl_guest.py" build $LinuxSource $Archive "$Evidence/original-sysctl-script.sha256"
foreach ($Variant in @('native','mixed')) {
    $Guest = @('-machine','accel=tcg','-cpu','max','-nographic','-vga','none','-monitor','none',
        '-nic','none','-m','2048','-smp','2','-kernel',"$Evidence/$Variant.bzImage",'-initrd',$Archive,
        '-no-reboot','-append','console=ttyS0 rdinit=/init kunit.enable=0 sysctl.debug.test_sysctl.boot_int=1')
    $Log = "$Evidence/$Variant-sysctl-userspace.ktap"
    & timeout $Timeout $Qemu @QemuOptions @Guest *> $Log
    python3 "$PSScriptRoot/sysctl_guest.py" verify $Log | Tee-Object "$Evidence/$Variant-sysctl-userspace.log"
}
