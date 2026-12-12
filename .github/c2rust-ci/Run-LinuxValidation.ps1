param(
    [Parameter(Mandatory)]
    [ValidateSet('printf', 'sysctl', 'uuid', 'uuid-fortified', 'string', 'string-fortified', 'base64', 'base64-fortified', 'glob', 'kfifo', 'string-helpers', 'seq-buf', 'sort', 'gcd', 'int-pow', 'int-sqrt', 'rational', 'list-sort', 'int-log', 'cmdline', 'polynomial', 'prime-numbers', 'linear-ranges', 'ratelimit', 'hexdump-builtin', 'hexdump-builtin-fortified', 'bitmap-builtin', 'bitmap-str-builtin', 'kstrtox-builtin', 'xarray-builtin', 'rbtree-builtin', 'xarray-multi-builtin', 'interval-tree-builtin', 'crc16', 'crc32', 'crc32-scalar', 'memcat-p-builtin', 'objagg-builtin', 'parman-builtin', 'cpumask-wide', 'prandom', 'checksum', 'kernel-entry', 'kernel-init-task', 'alloc-format', 'workqueue', 'workqueue-ww-mutex', 'curve25519', 'perf-watermark')]
    [string] $Suite
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:LC_ALL = 'C'
$Profile = $Suite
$FortifiedString = $Profile -eq 'string-fortified'
$FortifiedUuid = $Profile -eq 'uuid-fortified'
$FortifiedHexdump = $Profile -eq 'hexdump-builtin-fortified'
$FortifiedBase64 = $Profile -eq 'base64-fortified'
$RequireFortify = $FortifiedString -or $FortifiedUuid -or $FortifiedHexdump -or $FortifiedBase64
if ($RequireFortify) { $Suite = $Profile -replace '-fortified$', '' }

function Value-OrDefault([string] $Name, [string] $Default) {
    $Value = [Environment]::GetEnvironmentVariable($Name)
    if ($Value) { return $Value }
    return $Default
}
function Invoke-Checked {
    param([string] $Executable, [string[]] $ArgumentList, [string] $Log)
    if ($Log) {
        & $Executable @ArgumentList *> $Log
        if ($LASTEXITCODE -ne 0) {
            $Code = $LASTEXITCODE
            Get-Content -LiteralPath $Log -Tail 80 | Write-Host
            throw "$Executable exited $Code; see $Log"
        }
    } else {
        & $Executable @ArgumentList
        if ($LASTEXITCODE -ne 0) { throw "$Executable exited $LASTEXITCODE" }
    }
}
function File-Hash([string] $Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Assert-Same([string] $First, [string] $Second) {
    if ((File-Hash $First) -ne (File-Hash $Second)) { throw "Files differ: $First and $Second" }
}
function Assert-Match([string] $File, [string] $Pattern) {
    if (-not (Select-String -Quiet -Path $File -Pattern $Pattern)) {
        throw "$File missing expected pattern: $Pattern"
    }
}

function Assert-Curve25519Trace([string] $Trace) {
    $Decoded = [IO.Path]::ChangeExtension($Trace, 'decoded.log')
    $Instruction = '^\s*(?:0x)?[0-9a-f]+:\s*(?:(?:[0-9a-f]{2})\s+)*'
    # Some QEMU builds omit an embedded disassembler. Their trace records the
    # guest instruction bytes instead, wrapped across OBJD-T lines. Decode
    # each translation block independently, never across block boundaries.
    $InputLog = $Trace
    if (Select-String -Quiet -LiteralPath $Trace -Pattern '^\s*OBJD-T:') {
        $Binary = [IO.Path]::GetTempFileName()
        $Blocks = 0
        $Bytes = [Text.StringBuilder]::new()
        $Address = $null
        try {
            Set-Content -LiteralPath $Decoded -Value 'QEMU guest translation blocks decoded as x86-64'
            foreach ($Line in @((Get-Content -LiteralPath $Trace)) + '----------------') {
                if ($Line -match '^\s*-{8,}\s*$') {
                    if ($Bytes.Length -gt 0) {
                        [IO.File]::WriteAllBytes($Binary, [Convert]::FromHexString($Bytes.ToString()))
                        "QEMU block 0x${Address}:" | Add-Content -LiteralPath $Decoded
                        Invoke-Checked objdump @('-D','-z','--no-show-raw-insn','-b','binary','-m','i386:x86-64',"--adjust-vma=0x$Address",$Binary) |
                            Add-Content -LiteralPath $Decoded
                        $Blocks += 1
                        [void] $Bytes.Clear()
                    }
                    $Address = $null
                } elseif ($Line -match '^\s*0x([0-9a-f]+):\s*$') {
                    if ($null -ne $Address) { throw "Multiple raw addresses in one QEMU block: $Trace" }
                    $Address = $Matches[1]
                } elseif ($Line -match '^\s*OBJD-T:\s*((?:[0-9a-f]{2})+)\s*$') {
                    if ($null -eq $Address) { throw "QEMU trace bytes lack a block address: $Trace" }
                    [void] $Bytes.Append($Matches[1])
                } elseif ($Line -match '^\s*OBJD-T:') {
                    throw "Malformed QEMU trace bytes: $Trace"
                }
            }
        } finally {
            Remove-Item -LiteralPath $Binary -Force
        }
        if ($Blocks -eq 0) { throw "No QEMU translation blocks decoded: $Trace" }
        $InputLog = $Decoded
    }
    Assert-Match $InputLog ($Instruction + 'mulxq?\s')
    Assert-Match $InputLog ($Instruction + '(?:adcx|adox)q?\s')
}

$Root = (Resolve-Path (Value-OrDefault 'KERNEL_SOURCE' "$PSScriptRoot/../..")).Path
$Vendor = (Resolve-Path (Value-OrDefault 'C2RUST_VENDOR' "$Root/vendor/c2rust")).Path
$Pin = '5c986616994475d0e5f56f22dfddd2fadcd2c07b'
$Build = [IO.Path]::GetFullPath((Value-OrDefault 'KBUILD_OUTPUT' "$Root/.c2rust-work/$Profile/kbuild"))
$Evidence = [IO.Path]::GetFullPath((Value-OrDefault 'C2RUST_EVIDENCE' "$Root/.c2rust-work/$Profile/evidence"))
$Support = "$Evidence/translator-support"
if ($Build -eq $Root -or $Build -eq $Evidence) { throw 'Use an isolated Kbuild output directory' }
New-Item -ItemType Directory -Force -Path $Build, $Evidence, $Support | Out-Null
# Refuse legacy caches that could already contain a Rust-linked image or object.
# Publish no native baseline after an interrupted object swap.
$NativeCache = "$Build/.c2rust-native-cache-v1"
$PendingSwap = "$Build/.c2rust-object-swap-in-progress"
if (Test-Path -LiteralPath $PendingSwap) {
    throw 'Previous object replacement was interrupted. Use a fresh Kbuild output directory.'
}
if (-not (Test-Path -LiteralPath $NativeCache)) {
    if (Get-ChildItem -LiteralPath $Build -Force | Select-Object -First 1) {
        throw 'Unverified Kbuild cache. Use a fresh Kbuild output directory.'
    }
    New-Item -ItemType File -Path $NativeCache | Out-Null
}

function Invalidate-KernelLink {
    # Kbuild can otherwise keep vmlinux.o from before a copied object was
    # restored because Copy-Item preserves the original object's timestamp.
    foreach ($File in @('vmlinux.a','vmlinux.o','vmlinux.unstripped','vmlinux','arch/x86/boot/bzImage')) {
        $Output = Join-Path $Build $File
        if (Test-Path -LiteralPath $Output) { Remove-Item -LiteralPath $Output -Force }
    }
}

function Read-ConfigAssignments([string] $File, [bool] $DotConfig) {
    $Options = @{}
    foreach ($Line in (Get-Content -LiteralPath $File)) {
        if ($Line -match '^(CONFIG_[A-Z0-9_]+)=(.*)$') {
            $Key = $Matches[1]
            $Value = $Matches[2]
            # Kconfig quotes strings and escapes quotes/backslashes in .config,
            # but writes unescaped values in include/config/auto.conf.
            if ($DotConfig -and $Value.Length -ge 2 -and $Value.StartsWith('"') -and $Value.EndsWith('"')) {
                $Value = $Value.Substring(1, $Value.Length - 2) -replace '\\(["\\])', '$1'
            }
            $Options.Add($Key, $Value)
        }
    }
    return $Options
}

function Assert-CompiledConfig {
    $Requested = Read-ConfigAssignments "$Build/.config" $true
    $Compiled = Read-ConfigAssignments "$Build/include/config/auto.conf" $false
    if ($Requested.Count -eq 0 -or $Requested.Count -ne $Compiled.Count) {
        throw 'Kbuild compiled a different set of Kconfig options'
    }
    foreach ($Key in $Requested.Keys) {
        if (-not $Compiled.ContainsKey($Key) -or $Requested[$Key] -cne $Compiled[$Key]) {
            throw "Kbuild compiled a different value for $Key"
        }
    }
}

$AdditionalTest = $null
$Configuration = $Suite
switch ($Suite) {
    'printf' {
        $Unit = 'lib/vsprintf'; $Test = 'lib/tests/printf_kunit'; $AdditionalTest = 'lib/tests/scanf_kunit'
        $Symbols = @('vsnprintf','snprintf','vsscanf')
        $Kconfig = 'PRINTF_KUNIT_TEST'; $Filter = 'printf'; $Expected = 28
    }
    'alloc-format' {
        $Unit = 'lib/kasprintf'; $Test = 'lib/tests/printf_kunit'
        $Symbols = @('kvasprintf')
        $Kconfig = 'PRINTF_KUNIT_TEST'; $Filter = 'printf'; $Expected = 28
        $Configuration = 'printf'
    }
    'workqueue' {
        $Unit = 'kernel/workqueue'; $Test = 'fs/exec'
        $Symbols = @('queue_work_on','__flush_workqueue')
        $Kconfig = 'EXEC_KUNIT_TEST'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'workqueue-ww-mutex' {
        $Unit = 'kernel/workqueue'; $Test = 'kernel/locking/test-ww_mutex'
        $Symbols = @('queue_work_on','__flush_workqueue')
        $Kconfig = 'WW_MUTEX_SELFTEST'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'kernel-init-task' {
        $Unit = 'init/init_task'; $Test = 'fs/exec'
        $Symbols = @()
        $Kconfig = 'EXEC_KUNIT_TEST'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'kernel-entry' {
        $Unit = 'init/main'; $Test = 'fs/exec'
        $Symbols = @('start_kernel')
        $Kconfig = 'EXEC_KUNIT_TEST'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'perf-watermark' {
        $Unit = 'kernel/events/core'; $Test = 'fs/exec'
        $Symbols = @('__x64_sys_perf_event_open')
        $Kconfig = 'EXEC_KUNIT_TEST'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'sysctl'
    }
    'sysctl' {
        $Unit = 'kernel/sysctl'; $Test = 'kernel/sysctl-test'
        $Symbols = @('proc_dointvec')
        $Kconfig = 'SYSCTL_KUNIT_TEST'; $Filter = 'sysctl_test'; $Expected = 10
    }
    'uuid' {
        $Unit = 'lib/uuid'; $Test = 'lib/tests/uuid_kunit'
        $Symbols = @('uuid_parse','guid_parse','generate_random_uuid','generate_random_guid','uuid_gen','guid_gen')
        $Kconfig = 'UUID_KUNIT_TEST'; $Filter = 'uuid'; $Expected = 8
        $Configuration = 'printf'
    }
    'string' {
        $Unit = 'lib/string'; $Test = 'lib/tests/string_kunit'
        $Symbols = @('strlcat','sized_strscpy','strcasecmp','strncasecmp','strnchr','strnlen','strrchr','strspn')
        $Kconfig = 'STRING_KUNIT_TEST'; $Filter = 'string'; $Expected = 28
        $Configuration = 'string'
    }
    'base64' {
        $Unit = 'lib/base64'; $Test = 'lib/tests/base64_kunit'
        $Symbols = @('base64_encode','base64_decode')
        $Kconfig = 'BASE64_KUNIT'; $Filter = 'base64'; $Expected = 4
        $Configuration = 'printf'
    }
    'glob' {
        $Unit = 'lib/glob'; $Test = 'lib/tests/glob_kunit'
        $Symbols = @('glob_match')
        $Kconfig = 'GLOB_KUNIT_TEST'; $Filter = 'glob'; $Expected = 64
        $Configuration = 'printf'
    }
    'kfifo' {
        $Unit = 'lib/kfifo'; $Test = 'lib/tests/kfifo_kunit'
        $Symbols = @('__kfifo_alloc_node','__kfifo_free','__kfifo_in','__kfifo_out')
        $Kconfig = 'KFIFO_KUNIT_TEST'; $Filter = 'kfifo'; $Expected = 10
        $Configuration = 'printf'
    }
    'string-helpers' {
        $Unit = 'lib/string_helpers'; $Test = 'lib/tests/string_helpers_kunit'
        $Symbols = @('string_escape_mem','string_get_size','string_unescape')
        $Kconfig = 'STRING_HELPERS_KUNIT_TEST'; $Filter = 'string_helpers'; $Expected = 4
        $Configuration = 'printf'
    }
    'gcd' {
        $Unit = 'lib/math/gcd'; $Test = 'lib/math/tests/gcd_kunit'
        $Symbols = @('gcd')
        $Kconfig = 'GCD_KUNIT_TEST'; $Filter = 'math-gcd'; $Expected = 11
        $Configuration = 'printf'
    }
    'int-pow' {
        $Unit = 'lib/math/int_pow'; $Test = 'lib/math/tests/int_pow_kunit'
        $Symbols = @('int_pow')
        $Kconfig = 'INT_POW_KUNIT_TEST'; $Filter = 'math-int_pow'; $Expected = 9
        $Configuration = 'printf'
    }
    'int-sqrt' {
        $Unit = 'lib/math/int_sqrt'; $Test = 'lib/math/tests/int_sqrt_kunit'
        $Symbols = @('int_sqrt')
        $Kconfig = 'INT_SQRT_KUNIT_TEST'; $Filter = 'math-int_sqrt'; $Expected = 21
        $Configuration = 'printf'
    }
    'rational' {
        $Unit = 'lib/math/rational'; $Test = 'lib/math/tests/rational_kunit'
        $Symbols = @('rational_best_approximation')
        $Kconfig = 'RATIONAL_KUNIT_TEST'; $Filter = 'rational'; $Expected = 8
        $Configuration = 'printf'
    }
    'cmdline' {
        $Unit = 'lib/cmdline'; $Test = 'lib/tests/cmdline_kunit'
        $Symbols = @('get_options','get_option','memparse','next_arg')
        $Kconfig = 'CMDLINE_KUNIT_TEST'; $Filter = 'cmdline'; $Expected = 9
        $Configuration = 'printf'
    }
    'polynomial' {
        $Unit = 'lib/math/polynomial'; $Test = 'lib/math/tests/polynomial_kunit'
        $Symbols = @('polynomial_calc')
        $Kconfig = 'POLYNOMIAL_KUNIT_TEST'; $Filter = 'math-polynomial'; $Expected = 16
        $Configuration = 'printf'
    }
    'prime-numbers' {
        $Unit = 'lib/math/prime_numbers'; $Test = 'lib/math/tests/prime_numbers_kunit'
        $Symbols = @('is_prime_number','next_prime_number','slow_is_prime_number','with_primes')
        $Kconfig = 'PRIME_NUMBERS_KUNIT_TEST'; $Filter = 'math-prime_numbers'; $Expected = 1
        $Configuration = 'printf'
    }
    'linear-ranges' {
        $Unit = 'lib/linear_ranges'; $Test = 'lib/tests/test_linear_ranges'
        $Symbols = @('linear_range_get_selector_high','linear_range_get_selector_low_array',
                      'linear_range_get_value_array','linear_range_values_in_range_array')
        $Kconfig = 'LINEAR_RANGES_TEST'; $Filter = 'linear-ranges-test'; $Expected = 4
        $Configuration = 'printf'
    }
    'ratelimit' {
        $Unit = 'lib/ratelimit'; $Test = 'lib/tests/test_ratelimit'
        $Symbols = @('___ratelimit')
        $Kconfig = 'RATELIMIT_KUNIT_TEST'; $Filter = 'lib_ratelimit'; $Expected = 2
        $Configuration = 'printf'
    }
    'hexdump-builtin' {
        $Unit = 'lib/hexdump'; $Test = 'lib/test_hexdump'
        $Symbols = @('hex_dump_to_buffer')
        $Kconfig = 'TEST_HEXDUMP'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'bitmap-builtin' {
        $Unit = 'lib/bitmap'; $Test = 'lib/test_bitmap'
        $Symbols = @('__bitmap_and','__bitmap_set','__bitmap_clear','bitmap_cut')
        $Kconfig = 'TEST_BITMAP'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'bitmap-str-builtin' {
        $Unit = 'lib/bitmap-str'; $Test = 'lib/test_bitmap'
        $Symbols = @('bitmap_parse','bitmap_parselist','bitmap_print_list_to_buf')
        $Kconfig = 'TEST_BITMAP'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'kstrtox-builtin' {
        $Unit = 'lib/kstrtox'; $Test = 'lib/test-kstrtox'
        $Symbols = @('kstrtoull','kstrtoll','kstrtouint','kstrtoint','kstrtou16','kstrtos16',
                     'kstrtou8','kstrtos8','kstrtoudec64','kstrtodec64')
        $Kconfig = 'TEST_KSTRTOX'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'xarray-builtin' {
        $Unit = 'lib/xarray'; $Test = 'lib/test_xarray'
        $Symbols = @('xa_load','xa_store','xa_destroy','xa_find','xas_load','xas_store')
        $Kconfig = 'TEST_XARRAY'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'rbtree-builtin' {
        $Unit = 'lib/rbtree'; $Test = 'lib/rbtree_test'
        $Symbols = @('rb_insert_color','rb_erase','rb_next','rb_first_postorder','rb_next_postorder','__rb_insert_augmented','__rb_erase_color')
        $Kconfig = 'RBTREE_TEST'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'xarray-multi-builtin' {
        $Unit = 'lib/xarray'; $Test = 'lib/test_xarray'
        $Symbols = @('xa_load','xa_store','xa_destroy','xa_find','xas_load','xas_store','xa_store_range')
        $Kconfig = 'TEST_XARRAY'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'interval-tree-builtin' {
        $Unit = 'lib/interval_tree'; $Test = 'lib/interval_tree_test'
        $Symbols = @('interval_tree_insert','interval_tree_remove','interval_tree_iter_first','interval_tree_iter_next')
        $Kconfig = 'INTERVAL_TREE_TEST'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'crc16' {
        $Unit = 'lib/crc/crc16'; $Test = 'lib/crc/tests/crc_kunit'
        $Symbols = @('crc16')
        $Kconfig = 'CRC_KUNIT_TEST'; $Filter = 'crc'; $Expected = 16
        $Configuration = 'printf'
    }
    'crc32' {
        $Unit = 'lib/crc/crc32-main'; $Test = 'lib/crc/tests/crc_kunit'
        $Symbols = @('crc32_le','crc32_be','crc32c')
        $Kconfig = 'CRC_KUNIT_TEST'; $Filter = 'crc'; $Expected = 16
        $Configuration = 'printf'
    }
    'crc32-scalar' {
        $Unit = 'lib/crc/crc32-main'; $Test = 'lib/crc/tests/crc_kunit'
        $Symbols = @('crc32_le','crc32_be','crc32c')
        $Kconfig = 'CRC_KUNIT_TEST'; $Filter = 'crc'; $Expected = 16
        $Configuration = 'printf'
    }
    'memcat-p-builtin' {
        $Unit = 'lib/memcat_p'; $Test = 'lib/test_memcat_p'
        $Symbols = @('__memcat_p')
        $Kconfig = 'TEST_MEMCAT_P'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'objagg-builtin' {
        $Unit = 'lib/objagg'; $Test = 'lib/test_objagg'
        $Symbols = @('objagg_create','objagg_destroy','objagg_obj_get','objagg_obj_put','objagg_stats_get','objagg_hints_get')
        $Kconfig = 'TEST_OBJAGG'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'parman-builtin' {
        $Unit = 'lib/parman'; $Test = 'lib/test_parman'
        $Symbols = @('parman_create','parman_destroy','parman_prio_init','parman_prio_fini','parman_item_add','parman_item_remove')
        $Kconfig = 'TEST_PARMAN'; $Filter = 'exec'; $Expected = 1
        $Configuration = 'printf'
    }
    'cpumask-wide' {
        $Unit = 'lib/find_bit'; $Test = 'lib/tests/cpumask_kunit'
        $Symbols = @('_find_first_bit','_find_first_zero_bit','_find_next_bit','_find_next_zero_bit',
                     '_find_last_bit','_find_next_and_bit','_find_next_andnot_bit')
        $Kconfig = 'CPUMASK_KUNIT_TEST'; $Filter = 'cpumask'; $Expected = 6
        $Configuration = 'printf'
    }
    'curve25519' {
        $Unit = 'lib/crypto/curve25519'; $Test = 'lib/crypto/tests/curve25519_kunit'
        $Symbols = @('curve25519','curve25519_generate_public')
        $Kconfig = 'CRYPTO_LIB_CURVE25519_KUNIT_TEST'; $Filter = 'curve25519'; $Expected = 3
        $Configuration = 'string'
    }
    'checksum' {
        $Unit = 'arch/x86/lib/csum-partial_64'; $Test = 'lib/tests/checksum_kunit'
        $Symbols = @('csum_partial')
        $Kconfig = 'CHECKSUM_KUNIT'; $Filter = 'checksum'; $Expected = 5
        $Configuration = 'printf'
    }
    'prandom' {
        $Unit = 'lib/random32'; $Test = 'lib/tests/random32_kunit'
        $Symbols = @('prandom_u32_state','prandom_warmup')
        $Kconfig = 'PRANDOM_KUNIT_TEST'; $Filter = 'prandom'; $Expected = 2
        $Configuration = 'printf'
    }
    'list-sort' {
        $Unit = 'lib/list_sort'; $Test = 'lib/tests/test_list_sort'
        $Symbols = @('list_sort')
        $Kconfig = 'TEST_LIST_SORT'; $Filter = 'list_sort'; $Expected = 1
        $Configuration = 'printf'
    }
    'int-log' {
        $Unit = 'lib/math/int_log'; $Test = 'lib/math/tests/int_log_kunit'
        $Symbols = @('intlog2','intlog10')
        $Kconfig = 'INT_LOG_KUNIT_TEST'; $Filter = 'math-int_log'; $Expected = 17
        $Configuration = 'printf'
    }
    'sort' {
        $Unit = 'lib/sort'; $Test = 'lib/tests/test_sort'
        $Symbols = @('sort')
        $Kconfig = 'TEST_SORT'; $Filter = 'lib_sort'; $Expected = 1
        $Configuration = 'printf'
    }
    'seq-buf' {
        $Unit = 'lib/seq_buf'; $Test = 'lib/tests/seq_buf_kunit'
        $Symbols = @('seq_buf_do_printk','seq_buf_printf','seq_buf_putc','seq_buf_putmem_hex','seq_buf_puts')
        $Kconfig = 'SEQ_BUF_KUNIT_TEST'; $Filter = 'seq_buf'; $Expected = 13
        $Configuration = 'printf'
    }
}

$sourceCheck = @('--exit-code', '--', '.', ':!.github/c2rust-ci',
                 ':!.github/workflows/c2rust-linux.yml', ':!vendor/c2rust')
Invoke-Checked git (@('-C', $Root, 'diff', $Pin, 'HEAD') + $sourceCheck) "$Evidence/source-diff.log"
Invoke-Checked git (@('-C', $Root, 'diff', 'HEAD') + $sourceCheck)
if ((Invoke-Checked readlink @('-f','/bin/sh')) -match '/bash$') {
    throw 'Kbuild requires a POSIX sh that is not Bash (the Ubuntu runner uses dash)'
}

$CC = Value-OrDefault 'CC' 'clang-19'
$Rustc = Value-OrDefault 'RUSTC' 'rustc'
$Bindgen = Value-OrDefault 'BINDGEN' 'bindgen'
$LlvmAr = Value-OrDefault 'LLVM_AR_BIN' 'llvm-ar-19'
$Qemu = Value-OrDefault 'QEMU_BIN' 'qemu-system-x86_64'
$Jobs = Value-OrDefault 'JOBS' '4'
$Compiler = (Resolve-Path (Value-OrDefault 'C2RUST_BIN' "$Root/.c2rust-work/cargo/debug/c2rust-transpile")).Path
Copy-Item -LiteralPath $env:C2RUST_BITFIELDS_DERIVE -Destination "$Support/libc2rust_bitfields_derive.so" -Force
$Base = $Unit.Split('/')[-1]
$Make = @('-C', $Root, "-j$Jobs", "O=$Build", 'ARCH=x86_64', 'SHELL=/bin/sh', "CC=$CC", 'LD=ld',
          "RUSTC=$Rustc", "BINDGEN=$Bindgen")
foreach ($Name in @('HOSTCFLAGS','HOSTLDFLAGS')) {
    $Value = [Environment]::GetEnvironmentVariable("KBUILD_$Name")
    if ($Value) { $Make += "$Name=$Value" }
}
$Make += 'bzImage'
$WarnOracle = $Suite -in @('kstrtox-builtin','rbtree-builtin','interval-tree-builtin')
if ($RequireFortify) {
    $Config = Get-Content -Raw -LiteralPath "$PSScriptRoot/configs/$Configuration.config"
    if ($Config -notmatch '(?m)^# CONFIG_FORTIFY_SOURCE is not set$') {
        throw 'Expected an explicit disabled FORTIFY_SOURCE setting in the base config'
    }
    $Config = $Config -replace '(?m)^# CONFIG_FORTIFY_SOURCE is not set$', 'CONFIG_FORTIFY_SOURCE=y'
    if ($FortifiedHexdump) {
        if ($Config -notmatch '(?m)^# CONFIG_TEST_HEXDUMP is not set$') {
            throw 'Expected an explicit disabled TEST_HEXDUMP setting in the base config'
        }
        $Config = $Config -replace '(?m)^# CONFIG_TEST_HEXDUMP is not set$', 'CONFIG_TEST_HEXDUMP=y'
    }
    $Config | Set-Content -NoNewline -LiteralPath "$Build/.config"
} elseif ($Suite -eq 'cpumask-wide') {
    $Config = Get-Content -Raw -LiteralPath "$PSScriptRoot/configs/$Configuration.config"
    if ($Config -notmatch '(?m)^CONFIG_NR_CPUS=4$') { throw 'Expected a four-CPU base configuration' }
    $Config -replace '(?m)^CONFIG_NR_CPUS=4$', 'CONFIG_NR_CPUS=128' |
        Set-Content -NoNewline -LiteralPath "$Build/.config"
} elseif ($Suite -eq 'perf-watermark') {
    # The original SIGTRAP selftest uses pthread barriers and joins in the guest.
    $Config = Get-Content -Raw -LiteralPath "$PSScriptRoot/configs/$Configuration.config"
    if ($Config -notmatch '(?m)^# CONFIG_FUTEX is not set$') {
        throw 'Expected an explicit disabled CONFIG_FUTEX setting in the perf base config'
    }
    $Config -replace '(?m)^# CONFIG_FUTEX is not set$', 'CONFIG_FUTEX=y' |
        Set-Content -NoNewline -LiteralPath "$Build/.config"
} elseif ($Suite -eq 'curve25519') {
    $Config = Get-Content -Raw -LiteralPath "$PSScriptRoot/configs/$Configuration.config"
    $Config = $Config -replace '(?m)^CONFIG_KUNIT_ALL_TESTS=y$', '# CONFIG_KUNIT_ALL_TESTS is not set'
    foreach ($Option in @('CRYPTO_LIB_ENABLE_ALL_FOR_KUNIT',$Kconfig,'CRYPTO_LIB_BENCHMARK')) {
        $Pattern = "(?m)^(# CONFIG_${Option} is not set|CONFIG_${Option}=.*)$"
        if ($Config -match $Pattern) {
            $Config = $Config -replace $Pattern, "CONFIG_${Option}=y"
        } else {
            $Config += "`nCONFIG_${Option}=y`n"
        }
    }
    $Config | Set-Content -NoNewline -LiteralPath "$Build/.config"
} elseif ($Suite -in @('objagg-builtin','parman-builtin')) {
    # The original Kconfig exposes these generic libraries with COMPILE_TEST.
    $Config = Get-Content -Raw -LiteralPath "$PSScriptRoot/configs/$Configuration.config"
    foreach ($Option in @('COMPILE_TEST','OBJAGG','TEST_OBJAGG','PARMAN','TEST_PARMAN')) {
        $Pattern = "(?m)^(# CONFIG_${Option} is not set|CONFIG_${Option}=.*)$"
        if ($Config -match $Pattern) {
            $Config = $Config -replace $Pattern, "CONFIG_${Option}=y"
        } else {
            $Config += "`nCONFIG_${Option}=y`n"
        }
    }
    $Config | Set-Content -NoNewline -LiteralPath "$Build/.config"
} elseif ($Suite -in @('hexdump-builtin','bitmap-builtin','bitmap-str-builtin','kstrtox-builtin','xarray-builtin','rbtree-builtin','xarray-multi-builtin','interval-tree-builtin','memcat-p-builtin','workqueue-ww-mutex')) {
    # The original module-init test is built in; KUnit exec only reboots the guest.
    $Config = Get-Content -Raw -LiteralPath "$PSScriptRoot/configs/$Configuration.config"
    if ($Config -notmatch "(?m)^# CONFIG_${Kconfig} is not set$") {
        throw "Expected an explicit disabled $Kconfig setting in the base config"
    }
    if ($Suite -eq 'xarray-multi-builtin') {
        if ($Config -notmatch '(?m)^# CONFIG_HUGETLBFS is not set$') {
            throw 'Expected an explicit disabled HUGETLBFS setting in the base config'
        }
        $Config = $Config -replace '(?m)^# CONFIG_HUGETLBFS is not set$', 'CONFIG_HUGETLBFS=y'
    }
    if ($WarnOracle) {
        # The original assertions use WARN; in a CONFIG_BUG=n kernel they cannot report.
        if ($Config -notmatch '(?m)^# CONFIG_BUG is not set$') {
            throw 'Expected an explicit disabled CONFIG_BUG setting in the base config'
        }
        $Config = $Config -replace '(?m)^# CONFIG_BUG is not set$', 'CONFIG_BUG=y'
    }
    $Config -replace "(?m)^# CONFIG_${Kconfig} is not set$", "CONFIG_${Kconfig}=y" |
        Set-Content -NoNewline -LiteralPath "$Build/.config"
} else {
    Copy-Item -LiteralPath "$PSScriptRoot/configs/$Configuration.config" -Destination "$Build/.config" -Force
}
$RequireX86Decoder = $Suite -in @('checksum','perf-watermark')
if ($RequireX86Decoder) {
    # Kbuild's original posttest checks each linked vmlinux independently.
    $Config = Get-Content -Raw -LiteralPath "$Build/.config"
    if ($Config -notmatch '(?m)^# CONFIG_X86_DECODER_SELFTEST is not set$') {
        throw 'Expected an explicit disabled CONFIG_X86_DECODER_SELFTEST in the base config'
    }
    $Config -replace '(?m)^# CONFIG_X86_DECODER_SELFTEST is not set$', 'CONFIG_X86_DECODER_SELFTEST=y' |
        Set-Content -NoNewline -LiteralPath "$Build/.config"
}
# Copy-Item can preserve an older profile timestamp. Force Kconfig to
# regenerate the values used by the build when switching cached profiles.
[IO.File]::SetLastWriteTimeUtc("$Build/.config", [DateTime]::UtcNow)
if ($WarnOracle -or $Suite -in @('xarray-multi-builtin','objagg-builtin','parman-builtin','cpumask-wide','workqueue-ww-mutex','curve25519','perf-watermark','checksum')) {
    # Apply defaults for options revealed by the copied Kconfig options without a prompt.
    $Olddefconfig = $Make[0..($Make.Count - 2)] + @('olddefconfig')
    Invoke-Checked make $Olddefconfig "$Evidence/olddefconfig.log"
}
Invalidate-KernelLink
Invoke-Checked make $Make "$Evidence/kbuild-native.log"
Assert-Match "$Evidence/kbuild-native.log" 'LD\s+vmlinux[.]o$'
Assert-CompiledConfig
function Assert-X86DecoderPosttest([string] $Log) {
    # The stock decoder comparison can print failures and still return zero.
    Assert-Match $Log 'insn_decoder_test: success: Decoded and checked [1-9][0-9]* instructions'
    Assert-Match $Log 'insn_sanity: success: Decoded and checked 1000000 random instructions with 0 errors'
}
if ($RequireX86Decoder) {
    Assert-Match "$Build/include/config/auto.conf" '^CONFIG_X86_DECODER_SELFTEST=y$'
    Assert-X86DecoderPosttest "$Evidence/kbuild-native.log"
}
Copy-Item "$Build/.config" "$Evidence/effective.config"
Copy-Item "$Build/include/config/auto.conf" "$Evidence/kbuild-compiled.config"
foreach ($Option in @('RUST','KUNIT',$Kconfig)) { Assert-Match "$Build/.config" "^CONFIG_${Option}=y$" }
if ($Suite -eq 'perf-watermark') {
    Assert-Match "$Evidence/kbuild-compiled.config" '^CONFIG_FUTEX=y$'
}
if ($RequireFortify) {
    Assert-Match "$Evidence/kbuild-compiled.config" '^CONFIG_FORTIFY_SOURCE=y$'
}
if ($FortifiedString) {
    Assert-Match "$Evidence/kbuild-compiled.config" '^CONFIG_STRING_KUNIT_BENCH=y$'
}
if ($FortifiedHexdump) {
    Assert-Match "$Evidence/kbuild-compiled.config" '^CONFIG_TEST_HEXDUMP=y$'
}
if ($FortifiedBase64) {
    Assert-Match "$Evidence/kbuild-compiled.config" '^CONFIG_BASE64_KUNIT=y$'
}
if ($Suite -eq 'curve25519') {
    foreach ($Option in @('CRYPTO_LIB_CURVE25519_ARCH','CRYPTO_LIB_BENCHMARK')) {
        Assert-Match "$Build/.config" "^CONFIG_${Option}=y$"
    }
}
if ($Suite -eq 'xarray-multi-builtin') {
    Assert-Match "$Build/.config" '^CONFIG_HUGETLBFS=y$'
    Assert-Match "$Build/.config" '^CONFIG_XARRAY_MULTI=y$'
}
if ($Suite -in @('objagg-builtin','parman-builtin')) {
    foreach ($Required in @('COMPILE_TEST','OBJAGG','TEST_OBJAGG','PARMAN','TEST_PARMAN')) {
        Assert-Match "$Build/.config" "^CONFIG_${Required}=y$"
    }
}
if ($WarnOracle) {
    Assert-Match "$Build/.config" '^CONFIG_BUG=y$'
    Assert-Match "$Build/.config" '^CONFIG_GENERIC_BUG=y$'
}
if ($Suite -eq 'cpumask-wide') {
    Assert-Match "$Build/.config" '^CONFIG_NR_CPUS=128$'
}
Copy-Item "$Build/$Unit.o" "$Evidence/$Base.native.o"
Copy-Item "$Build/$Test.o" "$Evidence/test.native.o"
if ($WarnOracle) {
    Invoke-Checked readelf @('-SW',"$Evidence/test.native.o") |
        Set-Content -LiteralPath "$Evidence/original-test-sections.log"
    Assert-Match "$Evidence/original-test-sections.log" '\s__bug_table\s+PROGBITS\s+\S+\s+\S+\s+[0-9a-f]*[1-9a-f][0-9a-f]*\s'
}
if ($FortifiedUuid -or $Suite -in @('base64','glob','kfifo','string-helpers','seq-buf','gcd','int-pow','int-sqrt','rational','sort','list-sort','int-log','cmdline','polynomial','prime-numbers','linear-ranges','ratelimit','hexdump-builtin','bitmap-builtin','bitmap-str-builtin','kstrtox-builtin','xarray-builtin','rbtree-builtin','xarray-multi-builtin','interval-tree-builtin','crc16','crc32','crc32-scalar','memcat-p-builtin','objagg-builtin','parman-builtin','cpumask-wide','prandom','checksum','alloc-format','workqueue-ww-mutex','curve25519')) {
    $OriginalImports = Invoke-Checked nm @('-u',"$Evidence/test.native.o")
    $OriginalImports | Set-Content "$Evidence/original-test-imports.log"
    foreach ($Symbol in $Symbols) {
        Assert-Match "$Evidence/original-test-imports.log" "\bU $([regex]::Escape($Symbol))$"
    }
}
if ($FortifiedString) {
    $StringImports = Invoke-Checked nm @('-u',"$Evidence/test.native.o")
    $StringImports | Set-Content "$Evidence/original-test-imports.log"
    foreach ($Symbol in @('__fortify_panic','sized_strscpy','strcasecmp','strncasecmp',
                          'strnchr','strnlen','strrchr','strspn')) {
        Assert-Match "$Evidence/original-test-imports.log" "\bU $([regex]::Escape($Symbol))$"
    }
}
if ($AdditionalTest) {
    Assert-Match "$Build/.config" '^CONFIG_SCANF_KUNIT_TEST=y$'
    Copy-Item "$Build/$AdditionalTest.o" "$Evidence/test-scanf.native.o"
}
Copy-Item "$Build/arch/x86/boot/bzImage" "$Evidence/native.bzImage"
Copy-Item "$Build/vmlinux" "$Evidence/native.vmlinux"
@(
    "Pinned Linux: $Pin", (Invoke-Checked git @('-C',$Root,'rev-parse','HEAD')),
    (Invoke-Checked $CC @('--version')), (Invoke-Checked $Rustc @('--version')),
    (Invoke-Checked $Qemu @('--version')), "C2Rust SHA256: $(File-Hash $Compiler)"
) | Set-Content "$Evidence/build-source.txt"

$UnitDirectory = [IO.Path]::GetDirectoryName($Unit)
Invoke-Checked python3 @("$Root/scripts/clang-tools/gen_compile_commands.py", '-d', $Build,
    '-o', "$Evidence/compile_commands.json", "$Build/$UnitDirectory")
$FilterPath = '^.*/' + [regex]::Escape($Unit) + '\.c$'
$Translation = @('--fail-on-error','--emit-no-std','--overwrite-existing','-f',$FilterPath,
    '-o',"$Evidence/generated","$Evidence/compile_commands.json")
if ($Suite -in @('printf','seq-buf','alloc-format','workqueue','workqueue-ww-mutex')) {
    $Translation = @('--modern-x86-va-list') + $Translation
}
$GeneratedDir = "$Evidence/generated"
if (Test-Path -LiteralPath $GeneratedDir) { Remove-Item -LiteralPath $GeneratedDir -Recurse -Force }
Invoke-Checked $Compiler $Translation "$Evidence/translate.log"

function Get-GeneratedManifest {
    $Files = @(Get-ChildItem -LiteralPath $GeneratedDir -Recurse -File -Force |
        Sort-Object -Property FullName -CaseSensitive)
    if ($Files.Count -eq 0) { throw 'C2Rust emitted no files' }
    foreach ($File in $Files) {
        if ($File.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Unexpected linked output: $($File.FullName)"
        }
        "$(File-Hash $File.FullName)  $([IO.Path]::GetRelativePath($GeneratedDir, $File.FullName))"
    }
}
function Assert-GeneratedUnchanged([string] $Phase) {
    $After = @(Get-GeneratedManifest)
    $After | Set-Content -LiteralPath "$Evidence/generated-$Phase.sha256"
    if (($GeneratedBefore -join "`n") -cne ($After -join "`n")) {
        throw "C2Rust output bytes or file set changed: $Phase"
    }
}
$GeneratedBefore = @(Get-GeneratedManifest)
$GeneratedBefore | Set-Content -LiteralPath "$Evidence/generated-before.sha256"
$GeneratedBase = $Base.Replace('-', '_')
$Generated = "$Evidence/generated/src/$GeneratedBase.rs"
$GeneratedHash = File-Hash $Generated
"$GeneratedHash  $Generated" | Set-Content "$Evidence/generated.sha256"

$env:RUSTC_BOOTSTRAP = '1'
$Common = @('--edition=2021','-Zunstable-options','--sysroot=/dev/null','--target',"$Build/scripts/target.json",
    '-L',"dependency=$Build/rust",'--extern',"core=$Build/rust/libcore.rmeta",
    '--extern',"compiler_builtins=$Build/rust/libcompiler_builtins.rmeta",
    '-Cpanic=abort','-Cembed-bitcode=no','-Copt-level=s','-Coverflow-checks=no','-Cforce-unwind-tables=no',
    '-Crelocation-model=static','-Cno-redzone=yes','-Ccode-model=kernel','-Csymbol-mangling-version=v0',
    '-Ctarget-feature=-sse,-sse2,-sse3,-ssse3,-sse4.1,-sse4.2,-avx,-avx2','-Zfunction-sections=y')
Invoke-Checked $Rustc ($Common + @('--crate-name','c2rust_bitfields','--crate-type=rlib','--cfg','feature="no_std"',
    '--extern',"c2rust_bitfields_derive=$Support/libc2rust_bitfields_derive.so",
    "$Vendor/c2rust-bitfields/src/lib.rs",'-o',"$Support/libc2rust_bitfields.rlib")) "$Evidence/support-bitfields.log"
Invoke-Checked $Rustc ($Common + @('--crate-name','c2rust_asm_casts','--crate-type=rlib',
    "$Vendor/c2rust-asm-casts/src/lib.rs",'-o',"$Support/libc2rust_asm_casts.rlib")) "$Evidence/support-asm.log"
# rustc would otherwise infer the crate name from the generated filename.
# kernel/events/core.c emits core.rs, which must not shadow the kernel's core rmeta.
$TranslationCrate = @()
if ($GeneratedBase -eq 'core') { $TranslationCrate = @('--crate-name','c2rust_kernel_events_core') }
Invoke-Checked $Rustc ($Common + $TranslationCrate + @('-L',"dependency=$Support",
    '--extern',"c2rust_bitfields=$Support/libc2rust_bitfields.rlib",
    '--extern',"c2rust_asm_casts=$Support/libc2rust_asm_casts.rlib",
    '--crate-type','lib','--emit=obj',$Generated,'-o',"$Evidence/$Base.rust.o")) "$Evidence/rustc.log"
if ((File-Hash $Generated) -ne $GeneratedHash) { throw 'Generated Rust was modified' }
Assert-GeneratedUnchanged 'after-rustc'
Write-Host 'Generated output manifest unchanged after Rust compilation.' 
if ($Suite -in @('workqueue','workqueue-ww-mutex')) {
    $Undefined = Invoke-Checked nm @('-u',"$Evidence/$Base.rust.o")
    $Undefined | Set-Content "$Evidence/workqueue-original-assertions.log"
    if ($Undefined -match '__compiletime_assert_') {
        throw 'Generated workqueue retained a compile-time assertion call'
    }
}

$Stage = "$Evidence/$Base.stage.o"
Copy-Item "$Evidence/$Base.rust.o" $Stage
foreach ($Variant in @('native','rust')) {
    $Stem = "$Evidence/$Base.$Variant"
    Invoke-Checked objcopy @('--dump-section',".export_symbol=$Stem.export","$Stem.o","$Stem.tmp.o")
    $InExport = $false
    $Relocations = foreach ($Line in (Invoke-Checked readelf @('-rW',"$Stem.o"))) {
        if ($Line -match '^Relocation section') {
            $InExport = $Line -match "\.rela\.export_symbol'"
        }
        if ($InExport) { $Line }
    }
    $Relocations | Set-Content "$Stem.reloc"
}
Invoke-Checked python3 @("$PSScriptRoot/verify-exports.py","$Evidence/$Base") "$Evidence/exports.log"
$Sections = Invoke-Checked readelf @('-SW',$Stage)
$SymbolsRaw = Invoke-Checked nm @('-a',$Stage)
$Sections + $SymbolsRaw | Set-Content "$Evidence/object-layout.log"
if (($Sections + $SymbolsRaw) -match '\.init_array|run_static_initializers') {
    throw 'Freestanding object requires a hosted static constructor'
}

function Run-ObjTool([string] $Object) {
    Push-Location $Build
    try {
        $ObjtoolLog = "$Evidence/objtool-$([IO.Path]::GetFileName($Object)).log"
        Invoke-Checked "$Build/tools/objtool/objtool" @('--hacks=jump_label','--hacks=noinstr','--static-call','--uaccess','--werror',$Object) $ObjtoolLog
        "Objtool passed with --werror: $([IO.Path]::GetFileName($Object))" | Add-Content -LiteralPath $ObjtoolLog
    } finally { Pop-Location }
}
Run-ObjTool $Stage
if ((Invoke-Checked nm @('-u',"$Evidence/$Base.rust.o")) -match 'c2rust_bitfields') {
    New-Item -ItemType Directory -Force "$Support/objects" | Out-Null
    Push-Location "$Support/objects"
    try { Invoke-Checked $LlvmAr @('x',"$Support/libc2rust_bitfields.rlib") } finally { Pop-Location }
    $Objects = @(Get-ChildItem "$Support/objects" -Filter '*.o' -File | ForEach-Object FullName)
    if ($Objects.Count -eq 0) { throw 'No compiled bitfield support was extracted' }
    foreach ($Object in $Objects) { Run-ObjTool $Object }
    Invoke-Checked ld (@('-r','-o',"$Evidence/$Base.complete.o",$Stage) + $Objects)
    Move-Item "$Evidence/$Base.complete.o" $Stage -Force
}
New-Item -ItemType File -Path $PendingSwap | Out-Null
try {
    Copy-Item -LiteralPath $Stage -Destination "$Build/$Unit.o" -Force
    [IO.File]::SetLastWriteTimeUtc("$Build/$Unit.o", [DateTime]::UtcNow)
    Invalidate-KernelLink
    Invoke-Checked make $Make "$Evidence/kbuild-mixed.log"
    Assert-Match "$Evidence/kbuild-mixed.log" 'LD\s+vmlinux[.]o$'
    if ($RequireX86Decoder) { Assert-X86DecoderPosttest "$Evidence/kbuild-mixed.log" }
    Assert-Same $Stage "$Build/$Unit.o"
    Assert-Same "$Evidence/test.native.o" "$Build/$Test.o"
    if ($AdditionalTest) { Assert-Same "$Evidence/test-scanf.native.o" "$Build/$AdditionalTest.o" }
    Assert-Same "$Evidence/effective.config" "$Build/.config"
    Assert-Same "$Evidence/kbuild-compiled.config" "$Build/include/config/auto.conf"
    Copy-Item "$Build/arch/x86/boot/bzImage" "$Evidence/mixed.bzImage"
    Copy-Item "$Build/vmlinux" "$Evidence/mixed.vmlinux"
} finally {
    Copy-Item -LiteralPath "$Evidence/$Base.native.o" -Destination "$Build/$Unit.o" -Force
    Assert-Same "$Evidence/$Base.native.o" "$Build/$Unit.o"
    [IO.File]::SetLastWriteTimeUtc("$Build/$Unit.o", [DateTime]::UtcNow)
    Invalidate-KernelLink
    Remove-Item -LiteralPath $PendingSwap -Force
}
if ((File-Hash "$Evidence/native.bzImage") -eq (File-Hash "$Evidence/mixed.bzImage")) {
    throw 'The mixed image is not distinct from native'
}
foreach ($Name in @('native.bzImage','mixed.bzImage','test.native.o')) {
    "$(File-Hash "$Evidence/$Name")  $Name" | Add-Content "$Evidence/image-and-test.sha256"
}
foreach ($Symbol in $Symbols) {
    foreach ($Variant in @('native','mixed')) {
        Invoke-Checked objdump @("--disassemble=$Symbol","$Evidence/$Variant.vmlinux") "$Evidence/$Symbol.$Variant-vmlinux.dis"
    }
    Invoke-Checked objdump @("--disassemble=$Symbol",$Stage) "$Evidence/$Symbol.rust.dis"
    Copy-Item $Stage "$Evidence/$Symbol.rust-objtool.o"
    if ($Suite -in @('kernel-entry','workqueue','workqueue-ww-mutex','curve25519','perf-watermark')) {
        # Compare functions using section-relative offsets, even for
        # shared sections, and require that the Rust body differs from C.
        Invoke-Checked python3 @("$PSScriptRoot/verify-linked-elf-function.py",$Stage,
            "$Evidence/mixed.vmlinux","$Evidence/native.vmlinux",$Symbol) |
            Tee-Object -FilePath "$Evidence/linked.log" -Append
    } else {
        Invoke-Checked python3 @("$PSScriptRoot/verify-linked-functions-may-coincide.py",$Evidence,$Symbol) |
            Tee-Object -FilePath "$Evidence/linked.log" -Append
    }
}
if ($Suite -eq 'kernel-init-task') {
    Invoke-Checked python3 @("$PSScriptRoot/verify-linked-init-task.py",
        "$Evidence/$Base.native.o",$Stage,"$Evidence/native.vmlinux","$Evidence/mixed.vmlinux") |
        Tee-Object -FilePath "$Evidence/linked.log" -Append
} else {
    Assert-Match "$Evidence/linked.log" 'differs from native'
}

function Boot-KUnit([string] $Variant, [string] $Suffix, [string] $Pattern, [int] $RequiredCases = $Expected) {
    $QemuOptions = @()
    if ($env:QEMU_BIOS_DIR) { $QemuOptions += @('-L',$env:QEMU_BIOS_DIR) }
    $Bios = $env:QEMU_BIOS_ROM
    if ($Suite -eq 'cpumask-wide') {
        $Bios = Value-OrDefault 'C2RUST_CPUMASK_BIOS_ROM' '/usr/share/seabios/bios-256k.bin'
        if (-not (Test-Path -LiteralPath $Bios -PathType Leaf)) { throw 'SeaBIOS required for the wide cpumask profile' }
    }
    if ($Bios) { $QemuOptions += @('-bios',$Bios) }
    $Cmdline = 'console=ttyS0 earlycon=uart8250,io,0x3f8 panic=1 nokaslr kunit.enable=1 kunit_shutdown=reboot'
    if ($Pattern) {
        # The focused suites do not need PS/2 input. Its async probe can
        # interleave console messages with the original parser's KTAP header.
        $Cmdline += " i8042.nokbd i8042.noaux kunit.filter_glob=$Pattern"
    }
    if ($Suite -in @('kstrtox-builtin','rbtree-builtin','interval-tree-builtin','memcat-p-builtin','objagg-builtin','parman-builtin','workqueue-ww-mutex')) {
        # Observe each original built-in initcall and halt on assertion warnings.
        $Cmdline += ' initcall_debug loglevel=8 panic_on_warn=1'
    }
    $Smp = '2'
    $Machine = @('-machine','accel=tcg')
    if ($Suite -eq 'cpumask-wide') {
        # Cross the 64-bit mask boundary while starting only two guest CPUs.
        $Smp = '65,maxcpus=65'
        $Machine = @('-machine','pc','-accel','tcg,thread=single')
        $Cmdline += ' maxcpus=2'
    }
    $Cpu = 'max'
    if ($Suite -eq 'crc32-scalar') {
        # The original dispatch tests require SSE4.2 (CRC32) and PCLMULQDQ.
        # Mask those features in the emulated CPU without editing the test or arch code.
        $Cpu = 'max,-sse4.2,-pclmulqdq,-vpclmulqdq'
    }
    if ($Suite -eq 'curve25519') {
        $Cpu = 'max,+bmi2,+adx'
        $Ranges = @(Invoke-Checked nm @('-S','--defined-only',"$Evidence/$Variant.vmlinux") |
            ForEach-Object {
                if ($_ -match '^([a-f0-9]+) ([a-f0-9]+) [tT] (curve25519|curve25519_generate_public)$') {
                    "0x$($Matches[1])+0x$($Matches[2])"
                }
            })
        if ($Ranges.Count -ne 2) { throw 'Expected two linked Curve25519 function ranges' }
        $QemuOptions += @('-d','in_asm','-dfilter',($Ranges -join ','),'-D',"$Evidence/$Variant-curve25519-isa.log")
    }
    "QEMU CPU for $Variant${Suffix}: $Cpu" | Add-Content "$Evidence/qemu-cpu.log"
    $Log = "$Evidence/$Variant$Suffix.ktap"
    $Parse = "$Evidence/$Variant$Suffix-parser.log"
    Invoke-Checked timeout (@((Value-OrDefault 'QEMU_TIMEOUT' '420'),$Qemu) + $QemuOptions + $Machine +
        @('-cpu',$Cpu,'-nographic','-vga','none','-monitor','none','-nic','none','-m','2048','-smp',$Smp,
          '-kernel',"$Evidence/$Variant.bzImage",'-no-reboot','-append',$Cmdline)) $Log
    Invoke-Checked python3 @("$Root/tools/testing/kunit/kunit.py",'parse',$Log) $Parse
    Get-Content $Parse | Select-String 'Testing complete[.] Ran' | Write-Host
    if ($Pattern) {
        Assert-Match $Parse "Testing complete[.] Ran $RequiredCases tests: passed: $RequiredCases$"
    } else {
        Assert-Match $Parse 'Testing complete[.] Ran [0-9]+ tests: passed: [0-9]+(, skipped: [0-9]+)?$'
    }
}
foreach ($Variant in @('native','mixed')) { Boot-KUnit $Variant '' $Filter }
if ($Suite -eq 'curve25519') {
    foreach ($Variant in @('native','mixed')) {
        Assert-Curve25519Trace "$Evidence/$Variant-curve25519-isa.log"
    }
}
Invoke-Checked python3 @("$PSScriptRoot/compare-original-ktap.py","$Evidence/native.ktap","$Evidence/mixed.ktap") |
    Tee-Object -FilePath "$Evidence/ktap-parity.log"
if ($Suite -eq 'workqueue-ww-mutex') {
    $FailedStressImages = @()
    foreach ($Variant in @('native','mixed')) {
        $Init = @(Invoke-Checked nm @('--defined-only',"$Evidence/$Variant.vmlinux") |
            Select-String -Pattern '^([0-9a-f]+) [tT] test_ww_mutex_init$')
        if ($Init.Count -ne 1) { throw "Expected one linked test_ww_mutex_init for $Variant" }
        $Addr = $Init[0].Matches[0].Groups[1].Value
        $Log = "$Evidence/$Variant.ktap"
        Assert-Match $Log "(calling\s+0x${Addr}\s+@|calling\s+test_ww_mutex_init\b)"
        Assert-Match $Log "(initcall\s+0x${Addr}\s+returned 0 after|initcall\s+test_ww_mutex_init\S*\s+returned 0 after)"
        Assert-Match $Log 'Beginning ww \(wound\) mutex selftests'
        Assert-Match $Log 'Beginning ww \(die\) mutex selftests'
        Assert-Match $Log 'All ww mutex selftests passed\s*$'
        # A stress worker can log an error without propagating it to
        # run_test_classes(). The success banner alone is not a pass.
        $StressFailure = Select-String -Path $Log -Pattern 'stress \(stress_[a-z_]+\) failed with -?[0-9]+'
        if ($StressFailure) {
            $StressFailure | ForEach-Object Line | Set-Content "$Evidence/$Variant-ww-stress-failure.log"
            $FailedStressImages += $Variant
            continue
        }
        Select-String -LiteralPath $Log -Pattern 'Beginning ww|All ww mutex selftests passed' |
            ForEach-Object Line | Set-Content "$Evidence/$Variant-ww-mutex.log"
    }
    if ($FailedStressImages.Count) {
        throw "Original ww_mutex stress failed despite the aggregate success banner in: $($FailedStressImages -join ', ')"
    }
    'The original wound and wait-die mutex classes passed in both images.' |
        Tee-Object -FilePath "$Evidence/ww-mutex-parity.log"
}
if ($Suite -eq 'hexdump-builtin') {
    foreach ($Variant in @('native','mixed')) {
        Assert-Match "$Evidence/$Variant.ktap" 'test_hexdump: all 1184 tests passed\s*$'
        if (Select-String -Quiet -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'test_hexdump: failed') {
            throw "Original hexdump test failed on the $Variant image"
        }
    }
    'Original built-in hexdump: 1184 checks passed on both images.' |
        Tee-Object -FilePath "$Evidence/hexdump-parity.log"
}
if ($Suite -in @('bitmap-builtin','bitmap-str-builtin')) {
    foreach ($Variant in @('native','mixed')) {
        Assert-Match "$Evidence/$Variant.ktap" 'test_bitmap: all 391544 tests passed\s*$'
        if (Select-String -Quiet -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'test_bitmap:.*failed') {
            throw "Original bitmap test failed on the $Variant image"
        }
    }
    'Original built-in bitmap: 391544 checks passed on both images.' |
        Tee-Object -FilePath "$Evidence/bitmap-parity.log"
}
if ($Suite -eq 'kstrtox-builtin') {
    foreach ($Variant in @('native','mixed')) {
        # The base configuration omits KALLSYMS. Use the linked init
        # address from each image to prove the original test ran to completion.
        $Init = @(Invoke-Checked nm @('--defined-only',"$Evidence/$Variant.vmlinux") |
            Select-String -Pattern '^([0-9a-f]+) [tT] test_kstrtox_init$')
        if ($Init.Count -ne 1) { throw "Expected one linked test_kstrtox_init for $Variant" }
        $Addr = $Init[0].Matches[0].Groups[1].Value
        "test_kstrtox_init $Variant address: 0x$Addr" | Write-Host
        Assert-Match "$Evidence/$Variant.ktap" "calling\s+0x${Addr}\s+@"
        Assert-Match "$Evidence/$Variant.ktap" "initcall 0x${Addr} returned -22 after"
        if (Select-String -Quiet -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'WARNING:|Kernel panic') {
            throw "Original kstrtox failed or produced an unexpected warning on the $Variant image"
        }
    }
    $OriginalTests = Get-Content -Raw -LiteralPath "$Root/lib/test-kstrtox.c"
    $Tables = [regex]::Matches($OriginalTests, '(?ms)^\s*static DEFINE_TEST_(?:OK|FAIL)\([^\r\n]*\) = \{\r?\n(.*?)^\s*\};')
    $Vectors = 0
    foreach ($Table in $Tables) {
        $Vectors += [regex]::Matches($Table.Groups[1].Value, '(?m)^\s*\{').Count
    }
    if ($Tables.Count -ne 24 -or $Vectors -ne 591) {
        throw 'Original kstrtox test table inventory does not match the pinned source'
    }
    "Original built-in kstrtox: $Vectors vectors across $($Tables.Count) groups completed without a WARN on both images." |
        Tee-Object -FilePath "$Evidence/kstrtox-parity.log"
}
if ($Suite -in @('xarray-builtin','xarray-multi-builtin')) {
    $Counts = @()
    foreach ($Variant in @('native','mixed')) {
        $Summary = @(Select-String -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'XArray: (\d+) of (\d+) tests passed\s*$')
        if ($Summary.Count -ne 1) { throw "Original XArray summary missing or ambiguous on $Variant" }
        $Pass = [long]$Summary[0].Matches[0].Groups[1].Value
        $Total = [long]$Summary[0].Matches[0].Groups[2].Value
        if (($Suite -eq 'xarray-builtin' -and $Pass -ne 6782383) -or
            ($Suite -eq 'xarray-multi-builtin' -and $Pass -ne 158825700) -or $Pass -ne $Total) { throw "Original XArray failed on $Variant" }
        $Counts += $Pass
    }
    if ($Counts[0] -ne $Counts[1]) { throw 'Original XArray native and mixed counts differ' }
    "Original built-in XArray: $($Counts[0]) tests passed on both images." |
        Tee-Object -FilePath "$Evidence/xarray-parity.log"
}
if ($Suite -eq 'rbtree-builtin') {
    foreach ($Variant in @('native','mixed')) {
        $Init = @(Invoke-Checked nm @('--defined-only',"$Evidence/$Variant.vmlinux") |
            Select-String -Pattern '^([0-9a-f]+) [tT] rbtree_test_init$')
        if ($Init.Count -ne 1) { throw "Expected one linked rbtree_test_init for $Variant" }
        $Addr = $Init[0].Matches[0].Groups[1].Value
        Assert-Match "$Evidence/$Variant.ktap" "calling\s+0x${Addr}\s+@"
        Assert-Match "$Evidence/$Variant.ktap" "initcall 0x${Addr} returned -11 after"
        Assert-Match "$Evidence/$Variant.ktap" 'augmented rbtree testing'
        if (Select-String -Quiet -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'WARNING:|Kernel panic') {
            throw "Original red-black tree suite warned on the $Variant image"
        }
    }
    'Original built-in red-black tree: basic and augmented checks completed without a WARN on both images.' |
        Tee-Object -FilePath "$Evidence/rbtree-parity.log"
}
if ($Suite -eq 'interval-tree-builtin') {
    foreach ($Variant in @('native','mixed')) {
        $Init = @(Invoke-Checked nm @('--defined-only',"$Evidence/$Variant.vmlinux") |
            Select-String -Pattern '^([0-9a-f]+) [tT] interval_tree_test_init$')
        if ($Init.Count -ne 1) { throw "Expected one linked interval_tree_test_init for $Variant" }
        $Addr = $Init[0].Matches[0].Groups[1].Value
        Assert-Match "$Evidence/$Variant.ktap" "calling\s+0x${Addr}\s+@"
        Assert-Match "$Evidence/$Variant.ktap" "initcall 0x${Addr} returned -11 after"
        Assert-Match "$Evidence/$Variant.ktap" 'interval tree iteration'
        if (Select-String -Quiet -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'WARNING:|Kernel panic') {
            throw "Original interval tree suite warned on the $Variant image"
        }
    }
    'Original built-in interval tree: default checks completed without a WARN on both images.' |
        Tee-Object -FilePath "$Evidence/interval-tree-parity.log"
}
if ($Suite -eq 'memcat-p-builtin') {
    foreach ($Variant in @('native','mixed')) {
        $Init = @(Invoke-Checked nm @('--defined-only',"$Evidence/$Variant.vmlinux") |
            Select-String -Pattern '^([0-9a-f]+) [tT] test_memcat_p_init$')
        if ($Init.Count -ne 1) { throw "Expected one linked test_memcat_p_init for $Variant" }
        $Addr = $Init[0].Matches[0].Groups[1].Value
        Assert-Match "$Evidence/$Variant.ktap" "calling\s+0x${Addr}\s+@"
        Assert-Match "$Evidence/$Variant.ktap" "initcall 0x${Addr} returned 0 after"
        Assert-Match "$Evidence/$Variant.ktap" 'test_memcat_p: test passed'
        if (Select-String -Quiet -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'test_memcat_p: test failed|WARNING:|Kernel panic') {
            throw "Original memcat_p suite failed on the $Variant image"
        }
    }
    'Original built-in memcat_p: passed on both images.' |
        Tee-Object -FilePath "$Evidence/memcat-p-parity.log"
}
if ($Suite -in @('objagg-builtin','parman-builtin')) {
    $Primary = if ($Suite -eq 'objagg-builtin') { 'test_objagg' } else { 'test_parman' }
    foreach ($Variant in @('native','mixed')) {
        foreach ($Name in @('test_objagg','test_parman')) {
            $Init = @(Invoke-Checked nm @('--defined-only',"$Evidence/$Variant.vmlinux") |
                Select-String -Pattern "^([0-9a-f]+) [tT] ${Name}_init$")
            if ($Init.Count -ne 1) { throw "Expected one linked ${Name}_init for $Variant" }
            $Addr = $Init[0].Matches[0].Groups[1].Value
            Assert-Match "$Evidence/$Variant.ktap" "calling\s+0x${Addr}\s+@"
            Assert-Match "$Evidence/$Variant.ktap" "initcall 0x${Addr} returned 0 after"
        }
        Assert-Match "$Evidence/$Variant.ktap" 'Priority array check successful'
        if (Select-String -Quiet -LiteralPath "$Evidence/$Variant.ktap" -Pattern 'WARNING:|Kernel panic') {
            throw "Original $Primary suite failed on $Variant"
        }
    }
    "Original built-in ${Primary}: passed on both images." |
        Tee-Object -FilePath "$Evidence/container-parity.log"
}
if ($Suite -eq 'cpumask-wide') {
    foreach ($Variant in @('native','mixed')) {
        Assert-Match "$Evidence/$Variant.ktap" 'NR_CPUS:128 nr_cpumask_bits:65 nr_cpu_ids:65(\s|$)'
    }
    'Original cpumask: 6 tests passed with 65 runtime mask bits (128 configured CPUs) on both images.' |
        Tee-Object -FilePath "$Evidence/cpumask-parity.log"
}
if ($Suite -eq 'perf-watermark') {
    foreach ($Option in @('PERF_EVENTS','BLK_DEV_INITRD','BINFMT_ELF','BINFMT_SCRIPT')) {
        Assert-Match "$Build/.config" "^CONFIG_${Option}=y$"
    }
    & "$PSScriptRoot/Run-OriginalPerfWatermark.ps1" -LinuxSource $Root -Evidence $Evidence
}
if ($Suite -eq 'sysctl') {
    Assert-Match "$Build/.config" '^CONFIG_TEST_SYSCTL=y$'
    Assert-Match "$Build/.config" '^CONFIG_BLK_DEV_INITRD=y$'
    & "$PSScriptRoot/Run-OriginalSysctl.ps1" -LinuxSource $Root -Evidence $Evidence
}
if ($Suite -eq 'printf') {
    foreach ($Variant in @('native','mixed')) { Boot-KUnit $Variant '-scanf' 'scanf' 22 }
    Invoke-Checked python3 @("$PSScriptRoot/compare-original-ktap.py","$Evidence/native-scanf.ktap","$Evidence/mixed-scanf.ktap") |
        Tee-Object -FilePath "$Evidence/ktap-scanf-parity.log"
}
if ($Suite -eq 'workqueue' -or ($Suite -eq 'printf' -and (Value-OrDefault 'C2RUST_RUN_UNFILTERED' '1') -eq '1')) {
    foreach ($Variant in @('native','mixed')) { Boot-KUnit $Variant '-all' '' }
    Invoke-Checked python3 @("$PSScriptRoot/compare-original-ktap.py","$Evidence/native-all.ktap","$Evidence/mixed-all.ktap") |
        Tee-Object -FilePath "$Evidence/ktap-all-parity.log"
}

Assert-GeneratedUnchanged 'after-tests'
