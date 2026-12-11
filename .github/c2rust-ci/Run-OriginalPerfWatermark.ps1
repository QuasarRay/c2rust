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

# Use a separate guest boot and log for the original threaded SIGTRAP suite.
# The same generated object and strict Objtool checks apply to both selftests.
$SignalRootfs = "$Work/sigtrap-rootfs"
New-Item -ItemType Directory -Force $SignalRootfs | Out-Null
if (Test-Path -LiteralPath "$SignalRootfs/init") { throw 'Use an empty perf SIGTRAP selftest rootfs' }
& make -C $Original "OUTPUT=$SignalRootfs" "KHDR_INCLUDES=-isystem $Work/uapi/include" 'LDFLAGS=-static -pthread' "$SignalRootfs/sigtrap_threads" *> "$Evidence/perf-sigtrap-threads-build.log"
foreach ($File in @("$Original/sigtrap_threads.c","$Original/Makefile","$Original/../kselftest_harness.h","$SignalRootfs/sigtrap_threads")) {
    "$((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash)  $File" | Add-Content -LiteralPath "$Evidence/original-perf-sigtrap-threads.sha256"
}
Copy-Item -LiteralPath "$Rootfs/busybox" -Destination "$SignalRootfs/busybox"
@'
#!/busybox sh
/sigtrap_threads
result=$?
echo "PERF_SIGTRAP_THREADS_GUEST_EXIT=$result"
/busybox reboot -f
'@ | Set-Content -LiteralPath "$SignalRootfs/init"
& chmod 755 "$SignalRootfs/init" "$SignalRootfs/busybox" "$SignalRootfs/sigtrap_threads"
$SignalArchive = "$Work/perf-sigtrap-initramfs.cpio"
Push-Location $SignalRootfs
try {
    @('init','busybox','sigtrap_threads') | & cpio --quiet -o -H newc -F $SignalArchive
} finally { Pop-Location }

$Cases = @('remain_disabled','enable_event','modify_and_enable_event','signal_stress','signal_stress_with_disable')
$SignalFailures = @()
foreach ($Variant in @('native','mixed')) {
    $Guest = @('-machine','accel=tcg','-cpu','max','-nographic','-vga','none','-monitor','none',
        '-nic','none','-m','2048','-smp','2','-kernel',"$Evidence/$Variant.bzImage",'-initrd',$SignalArchive,
        '-no-reboot','-append','console=ttyS0 rdinit=/init kunit.enable=0 panic=1 nokaslr')
    $Log = "$Evidence/$Variant-perf-sigtrap-threads.ktap"
    try {
        & timeout $Timeout $Qemu @QemuOptions @Guest *> $Log
        $Results = @(Select-String -LiteralPath $Log -CaseSensitive -Pattern '^ok\s+([1-5])\s+sigtrap_threads\.([a-z_]+)\s*$')
        $Numbers = @($Results | ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique)
        $Names = @($Results | ForEach-Object { $_.Matches[0].Groups[2].Value } | Sort-Object -Unique)
        if ($Results.Count -ne $Cases.Count -or $Numbers.Count -ne $Cases.Count -or
            ($Names -join ',') -cne (($Cases | Sort-Object) -join ',') -or
            -not (Select-String -Quiet -LiteralPath $Log -Pattern '^PERF_SIGTRAP_THREADS_GUEST_EXIT=0\s*$') -or
            -not (Select-String -Quiet -LiteralPath $Log -Pattern '^# Totals: pass:5 fail:0 xfail:0 xpass:0 skip:0 error:0\s*$') -or
            (Select-String -Quiet -LiteralPath $Log -Pattern '^not ok\b|^ok\s+.*#\s*(?:SKIP|XFAIL|XPASS)\b|Kernel panic')) {
            throw 'Did not receive five original passing cases without skips'
        }
        "Original perf_events/sigtrap_threads passed on $Variant (5 cases, no skips)." |
            Set-Content -LiteralPath "$Evidence/$Variant-perf-sigtrap-threads.log"
    } catch {
        $SignalFailures += "${Variant}: $($_.Exception.Message); see $Log"
    }
}
if ($SignalFailures.Count) {
    throw "Original perf SIGTRAP selftest did not pass on all guests: $($SignalFailures -join '; ')"
}

# The current TCG guests expose software PMUs only. Exercise the original
# ring-buffer variant; AUX and other PMU-dependent cases are not covered here.
$MmapRootfs = "$Work/mmap-rootfs"
New-Item -ItemType Directory -Force "$MmapRootfs/sys" | Out-Null
if (Test-Path -LiteralPath "$MmapRootfs/init") { throw 'Use an empty perf mmap selftest rootfs' }
& make -C $Original "OUTPUT=$MmapRootfs" "KHDR_INCLUDES=-isystem $Work/uapi/include" 'LDFLAGS=-static -pthread' "$MmapRootfs/mmap" *> "$Evidence/perf-mmap-rb-build.log"
foreach ($File in @("$Original/mmap.c","$Original/Makefile","$Original/../kselftest_harness.h","$MmapRootfs/mmap")) {
    "$((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash)  $File" | Add-Content -LiteralPath "$Evidence/original-perf-mmap-rb.sha256"
}
Copy-Item -LiteralPath "$Rootfs/busybox" -Destination "$MmapRootfs/busybox"
@'
#!/busybox sh
if /busybox mount -t sysfs sysfs /sys; then
    /mmap -v rb
    echo "PERF_MMAP_RB_GUEST_EXIT=$?"
else
    echo "PERF_MMAP_SYSFS_MOUNT_FAILED"
fi
/busybox reboot -f
'@ | Set-Content -LiteralPath "$MmapRootfs/init"
& chmod 755 "$MmapRootfs/init" "$MmapRootfs/busybox" "$MmapRootfs/mmap"
$MmapArchive = "$Work/perf-mmap-initramfs.cpio"
Push-Location $MmapRootfs
try {
    @('init','busybox','mmap','sys') | & cpio --quiet -o -H newc -F $MmapArchive
} finally { Pop-Location }

$MmapFailures = @()
foreach ($Variant in @('native','mixed')) {
    $Guest = @('-machine','accel=tcg','-cpu','max','-nographic','-vga','none','-monitor','none',
        '-nic','none','-m','2048','-smp','2','-kernel',"$Evidence/$Variant.bzImage",'-initrd',$MmapArchive,
        '-no-reboot','-append','console=ttyS0 rdinit=/init kunit.enable=0 panic=1 nokaslr')
    $Log = "$Evidence/$Variant-perf-mmap-rb.ktap"
    try {
        & timeout $Timeout $Qemu @QemuOptions @Guest *> $Log
        $Results = @(Select-String -LiteralPath $Log -CaseSensitive -Pattern '^ok\s+([1-3])\s+perf_mmap\.rb\.(map|remap|unmap)\s*$')
        $Numbers = @($Results | ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique)
        $Names = @($Results | ForEach-Object { $_.Matches[0].Groups[2].Value } | Sort-Object -Unique)
        if ($Results.Count -ne 3 -or $Numbers.Count -ne 3 -or ($Names -join ',') -cne 'map,remap,unmap' -or
            -not (Select-String -Quiet -LiteralPath $Log -Pattern '^PERF_MMAP_RB_GUEST_EXIT=0\s*$') -or
            -not (Select-String -Quiet -LiteralPath $Log -Pattern '^# Totals: pass:3 fail:0 xfail:0 xpass:0 skip:0 error:0\s*$') -or
            (Select-String -Quiet -LiteralPath $Log -Pattern '^PERF_MMAP_SYSFS_MOUNT_FAILED|^not ok\b|^ok\s+.*#\s*(?:SKIP|XFAIL|XPASS)\b|Kernel panic')) {
            throw 'Did not receive three original ring-buffer cases passing without skips'
        }
        "Original perf_events/mmap (rb variant) passed on $Variant (3 cases, no skips; AUX not run)." |
            Set-Content -LiteralPath "$Evidence/$Variant-perf-mmap-rb.log"
    } catch {
        $MmapFailures += "${Variant}: $($_.Exception.Message); see $Log"
    }
}
if ($MmapFailures.Count) {
    throw "Original perf mmap ring-buffer selftest did not pass on all guests: $($MmapFailures -join '; ')"
}
