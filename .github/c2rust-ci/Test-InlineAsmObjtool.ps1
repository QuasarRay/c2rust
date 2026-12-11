param(
    [Parameter(Mandatory)][string] $LinuxSource,
    [Parameter(Mandatory)][string] $Compiler,
    [Parameter(Mandatory)][string] $Clang,
    [Parameter(Mandatory)][string] $Evidence
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$LinuxSource = (Resolve-Path -LiteralPath $LinuxSource).Path
$Compiler = (Resolve-Path -LiteralPath $Compiler).Path
$Evidence = [IO.Path]::GetFullPath($Evidence)
$Work = Join-Path $Evidence 'work'
$HostBuild = Join-Path $Work 'objtool'
New-Item -ItemType Directory -Force $HostBuild | Out-Null
if (Test-Path -LiteralPath "$HostBuild/objtool") {
    throw 'Use an isolated directory for the original Objtool build'
}

$MakeArgs = @('-C',"$LinuxSource/tools/objtool",'-j4',"O=$HostBuild",
              "srctree=$LinuxSource",'ARCH=x86_64','SHELL=/bin/sh','CONFIG_SHELL=/bin/sh')
foreach ($Name in @('HOSTCFLAGS','HOSTLDFLAGS')) {
    $Value = [Environment]::GetEnvironmentVariable("KBUILD_$Name")
    if ($Value) { $MakeArgs += "$Name=$Value" }
}
& make @MakeArgs *> "$Evidence/objtool-build.log"
$Tool = "$HostBuild/objtool"
$Original = "$PSScriptRoot/inline-asm-smoke.c"
$Harness = "$PSScriptRoot/inline-asm-smoke-check.c"
$Flags = @('-O2','-ffreestanding','-fno-pic','-fno-pie','-mcmodel=kernel')
$CompileArgs = @($Clang) + $Flags + @('-c',$Original)
$Db = @(@{ directory = $Work; file = $Original; arguments = $CompileArgs })
ConvertTo-Json -InputObject $Db -Depth 4 | Set-Content -LiteralPath "$Work/compile_commands.json"

& $Compiler --emit-no-std --fail-on-error --overwrite-existing -o "$Work/generated" "$Work/compile_commands.json" *> "$Evidence/translate.log"
$Generated = "$Work/generated/src/inline_asm_smoke.rs"
if (-not (Select-String -Quiet -LiteralPath $Generated -Pattern '\basm!\s*\(')) {
    throw 'The assembly in the C fixture is missing from emitted Rust'
}
$Before = (Get-FileHash -LiteralPath $Generated -Algorithm SHA256).Hash
$PreviousBootstrap = $env:RUSTC_BOOTSTRAP
try {
    $env:RUSTC_BOOTSTRAP = '1'
    $Rustc = if ($env:RUSTC) { $env:RUSTC } else { (Get-Command rustc).Source }
    $AsmCasts = "$PSScriptRoot/../../vendor/c2rust/c2rust-asm-casts/src/lib.rs"
    & $Rustc --edition=2021 --crate-type=rlib --crate-name c2rust_asm_casts $AsmCasts -o "$Work/libc2rust_asm_casts.rlib"
    & $Rustc --edition=2021 --crate-type=lib --emit=obj -Awarnings -Copt-level=2 -Crelocation-model=static -Ccode-model=kernel -Cforce-frame-pointers=yes --extern "c2rust_asm_casts=$Work/libc2rust_asm_casts.rlib" $Generated -o "$Work/generated.o"
} finally {
    $env:RUSTC_BOOTSTRAP = $PreviousBootstrap
}
& $Clang @Flags -c $Original -o "$Work/native.o"
$Checks = @('--stackval','--static-call','--uaccess','--werror')
foreach ($Variant in @('native','generated')) {
    & $Tool @Checks "$Work/$Variant.o" *> "$Evidence/objtool-$Variant.log"
    & objdump '--disassemble=c2rust_objtool_asm' "$Work/$Variant.o" > "$Evidence/$Variant.disassembly.log"
    if (-not (Select-String -Quiet -LiteralPath "$Evidence/$Variant.disassembly.log" -Pattern '\badc[q]?\b')) {
        throw "$Variant object did not retain the ADC instruction"
    }
    & $Clang -no-pie $Harness "$Work/$Variant.o" -o "$Work/$Variant-check"
    & "$Work/$Variant-check"
}
if ($Before -ne (Get-FileHash -LiteralPath $Generated -Algorithm SHA256).Hash) {
    throw 'Generated Rust changed during validation'
}
"$Before  inline_asm_smoke.rs" | Set-Content "$Evidence/generated.sha256"
'Original Linux Objtool: native C and unedited generated Rust passed stack, static-call and uaccess checks; linked C oracle passed for both.' |
    Tee-Object -FilePath "$Evidence/objtool-result.log"
