param(
    [Parameter(Mandatory)][string] $LinuxSource,
    [Parameter(Mandatory)][string] $Evidence
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$LinuxSource = (Resolve-Path $LinuxSource).Path
$Evidence = (Resolve-Path $Evidence).Path
$Original = "$LinuxSource/tools/testing/selftests/perf_events"
$Work = "$Evidence/perf-selftest"
$Rootfs = "$Work/rootfs"
New-Item -ItemType Directory -Force $Rootfs | Out-Null
if (Test-Path -LiteralPath "$Rootfs/init") { throw 'Use an empty perf selftest rootfs' }

# Build the original selftest with the pinned kernel UAPI headers.
New-Item -ItemType Directory -Force "$Work/kbuild" | Out-Null
& make -C $LinuxSource "O=$Work/kbuild" ARCH=x86 SHELL=/bin/sh "INSTALL_HDR_PATH=$Work/uapi" headers_install *> "$Evidence/perf-headers.log"
& make -C $Original "OUTPUT=$Rootfs" "KHDR_INCLUDES=-isystem $Work/uapi/include" 'LDFLAGS=-static -pthread' "$Rootfs/watermark_signal" *> "$Evidence/perf-selftest-build.log"
foreach ($File in @("$Original/watermark_signal.c","$Original/Makefile","$Original/../kselftest_harness.h","$Rootfs/watermark_signal")) {
    "$((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash)  $File" | Add-Content -LiteralPath "$Evidence/original-perf-watermark.sha256"
}
Copy-Item -LiteralPath (Get-Command busybox -CommandType Application).Source -Destination "$Rootfs/busybox"
# The guest's minimal init invokes the unchanged binary once and reports its
# exit status over the serial console. It does not interpret or alter results.
# The hosted guest halts if ACPI power-off is unavailable. Reboot so that
# QEMU -no-reboot exits, as it does for the KUnit boots.
@'
#!/busybox sh
/watermark_signal
result=$?
echo "PERF_WATERMARK_GUEST_EXIT=$result"
/busybox reboot -f
'@ | Set-Content -LiteralPath "$Rootfs/init"
& chmod 755 "$Rootfs/init" "$Rootfs/busybox" "$Rootfs/watermark_signal"
$Archive = "$Work/perf-initramfs.cpio"
Push-Location $Rootfs
try {
    @('init','busybox','watermark_signal') | & cpio --quiet -o -H newc -F $Archive
} finally { Pop-Location }

$Qemu = $env:QEMU_BIN
if (-not $Qemu) { $Qemu = 'qemu-system-x86_64' }
$Timeout = $env:QEMU_TIMEOUT
if (-not $Timeout) { $Timeout = '420' }
$QemuOptions = @()
if ($env:QEMU_BIOS_DIR) { $QemuOptions += @('-L',$env:QEMU_BIOS_DIR) }
if ($env:QEMU_BIOS_ROM) { $QemuOptions += @('-bios',$env:QEMU_BIOS_ROM) }
foreach ($Variant in @('native','mixed')) {
    $Guest = @('-machine','accel=tcg','-cpu','max','-nographic','-vga','none','-monitor','none',
        '-nic','none','-m','2048','-smp','2','-kernel',"$Evidence/$Variant.bzImage",'-initrd',$Archive,
        '-no-reboot','-append','console=ttyS0 rdinit=/init kunit.enable=0 panic=1 nokaslr')
    $Log = "$Evidence/$Variant-perf-watermark.ktap"
    & timeout $Timeout $Qemu @QemuOptions @Guest *> $Log
    if (-not (Select-String -Quiet -LiteralPath $Log -Pattern '^PERF_WATERMARK_GUEST_EXIT=0\s*$') -or
        -not (Select-String -Quiet -LiteralPath $Log -Pattern '^ok\s+1\s+(?:global\.)?watermark_signal\s*$') -or
        (Select-String -Quiet -LiteralPath $Log -Pattern '^not ok\b|failed opening event|failed to synchronize with child|^(fork\(\)|F_SETFL FASYNC|F_SETOWN getpid\(\)|F_SETSIG SIGIO|mmap|PERF_EVENT_IOC_ENABLE|SIGCONT):|Kernel panic')) {
        throw "$Variant did not pass the original perf watermark selftest; see $Log"
    }
    "Original perf_events/watermark_signal passed on $Variant (1 case, no skips)." |
        Set-Content -LiteralPath "$Evidence/$Variant-perf-watermark.log"
}
