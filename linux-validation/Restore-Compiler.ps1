param([Parameter(Mandatory)][string] $LinuxSource)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$LinuxSource = (Resolve-Path -LiteralPath $LinuxSource).Path
$Pin = '5c986616994475d0e5f56f22dfddd2fadcd2c07b'
$Tip = & git -C $LinuxSource rev-parse HEAD
if ($Tip -ne $Pin) { throw "Expected Linux $Pin, got $Tip." }
if ((& git -C $LinuxSource status --porcelain)) { throw 'Linux checkout must start clean.' }
if (Test-Path -LiteralPath "$LinuxSource/vendor/c2rust") { throw 'A vendor tree already exists.' }
$Checkpoint = Join-Path $PSScriptRoot 'checkpoint'
$Parts = @(Get-ChildItem -LiteralPath $Checkpoint -Filter '*.part*' | Sort-Object Name)
if ($Parts.Count -ne 9) { throw 'Incomplete compiler checkpoint.' }
$Expected = (Get-Content -LiteralPath "$Checkpoint/compiler-2852ffed.patch.gz.sha256" -Raw).Trim()
$Temporary = Join-Path ([IO.Path]::GetTempPath()) "c2rust-checkpoint-$([Guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $Temporary | Out-Null
try {
    $Gzip = Join-Path $Temporary 'compiler.patch.gz'
    $Patch = Join-Path $Temporary 'compiler.patch'
    $Output = [IO.File]::Create($Gzip)
    try {
        foreach ($Part in $Parts) {
            $InputFile = [IO.File]::OpenRead($Part.FullName)
            try { $InputFile.CopyTo($Output) } finally { $InputFile.Dispose() }
        }
    } finally { $Output.Dispose() }
    if ((Get-FileHash -LiteralPath $Gzip -Algorithm SHA256).Hash -ine $Expected) {
        throw 'Compiler checkpoint SHA-256 mismatch.'
    }
    $InputFile = [IO.File]::OpenRead($Gzip)
    try {
        $Stream = [IO.Compression.GZipStream]::new($InputFile, [IO.Compression.CompressionMode]::Decompress)
        try {
            $Output = [IO.File]::Create($Patch)
            try { $Stream.CopyTo($Output) } finally { $Output.Dispose() }
        } finally { $Stream.Dispose() }
    } finally { $InputFile.Dispose() }
    & git -C $LinuxSource apply --check --whitespace=nowarn -- $Patch
    & git -C $LinuxSource apply --whitespace=nowarn -- $Patch
    $Series = @(Get-ChildItem -LiteralPath "$PSScriptRoot/patches" -Filter '*.patch' | Sort-Object Name)
    if (-not $Series.Count) { throw 'No incremental compiler patches found.' }
    foreach ($Change in $Series) {
        & git -C $LinuxSource apply --check --whitespace=nowarn -- $Change.FullName
        & git -C $LinuxSource apply --whitespace=nowarn -- $Change.FullName
    }
    & git -C $LinuxSource diff --exit-code HEAD -- .
    if (-not (Test-Path -LiteralPath "$LinuxSource/vendor/c2rust/Cargo.lock" -PathType Leaf)) {
        throw 'Missing lockfile in restored compiler.'
    }
} finally {
    Remove-Item -LiteralPath $Temporary -Recurse -Force
}
