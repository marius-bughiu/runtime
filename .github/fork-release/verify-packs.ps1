param([Parameter(Mandatory)][string]$Packages)
$ErrorActionPreference = 'Stop'
$version = ([xml](Get-Content -Raw eng/Versions.props)).Project.PropertyGroup.ProductVersion | Where-Object { $_ }
# Published Microsoft reference packages used solely to compare CLR binding identities.
$baselines = @{
    'System.Formats.Cbor' = @('8.0.2', '8ac755bccc5dd6e8f43efea2e32eebc28a01f3603b72b5a58a7dd79c30f2f048')
    'System.Net.Http.WinHttpHandler' = @('8.0.3', '1b9be082ec73bb6aeef1428f298b4a754bcea9a5dc6c82add0de62c3ba1b4aa2')
    'System.Security.Cryptography.Cose' = @('8.0.2', '5fac8aa491eb0659aad493452b413e72922c0520aae8a0ec50ae4e5666a8515e')
    'Microsoft.NETCore.App.Ref' = @('8.0.34', 'accb7df24a176a7f0489ecaaa000bd8c70d535401d6d1af226212792875ec74a')
    'Microsoft.NETCore.App.Runtime.linux-x64' = @('8.0.34', '81824147c1108dadc4f848a297c495119c5142ab7143f436ae8ed8e0092227d5')
    'Microsoft.NETCore.App.Runtime.win-x64' = @('8.0.34', '8924cfef40729b5e5eb75112146626c0b81e45d29436917d32c311c3f795d205')
}
$temp = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))).FullName
$managed = '^(lib/|ref/|runtimes/[^/]+/lib/).+\.dll$'
try {
    foreach ($package in Get-ChildItem -LiteralPath $Packages -Filter '*.nupkg') {
        $zip = [IO.Compression.ZipFile]::OpenRead($package.FullName)
        try {
            $specs = @($zip.Entries | Where-Object FullName -like '*.nuspec')
            if ($specs.Count -ne 1 -or $zip.GetEntry('.signature.p7s')) { throw "Unexpected source-built package $package" }
            $stream = $specs[0].Open()
            try { $nuspec = [xml]::new(); $nuspec.Load($stream) } finally { $stream.Dispose() }
            $id = $nuspec.package.metadata.id
            if ($nuspec.package.metadata.version -ne $version -or $package.Name -ne "$id.$version.nupkg") {
                throw "Package identity does not match product version $version in $package"
            }
            if (-not $baselines.ContainsKey($id)) { Write-Output "$id $version"; continue }
            $oldVersion, $expectedHash = $baselines[$id]
            $lower = $id.ToLowerInvariant()
            $url = "https://api.nuget.org/v3-flatcontainer/$lower/$oldVersion/$lower.$oldVersion.nupkg"
            $baselinePath = Join-Path $temp "$id.nupkg"
            Invoke-WebRequest -Uri $url -OutFile $baselinePath -MaximumRetryCount 3
            if ((Get-FileHash $baselinePath -Algorithm SHA256).Hash -ne $expectedHash) { throw "Baseline hash mismatch for $id" }
            $original = [IO.Compression.ZipFile]::OpenRead($baselinePath)
            try {
                $entries = @($zip.Entries | Where-Object FullName -match $managed | Sort-Object FullName)
                $originalEntries = @($original.Entries | Where-Object FullName -match $managed | Sort-Object FullName)
                if (-not $entries -or (Compare-Object @($entries.FullName) @($originalEntries.FullName) -CaseSensitive)) {
                    throw "Managed asset paths differ from the published $id $oldVersion"
                }
                foreach ($entry in $entries) {
                    $probe = Join-Path $temp 'candidate.dll'
                    $prior = Join-Path $temp 'original.dll'
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $probe, $true)
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($original.GetEntry($entry.FullName), $prior, $true)
                    $assembly = [Reflection.AssemblyName]::GetAssemblyName($probe)
                    $reference = [Reflection.AssemblyName]::GetAssemblyName($prior)
                    if ($assembly.FullName -cne $reference.FullName -or
                        [Convert]::ToHexString($assembly.GetPublicKey()) -cne [Convert]::ToHexString($reference.GetPublicKey())) {
                        throw "CLR binding identity differs at $id / $($entry.FullName): $($assembly.FullName), expected $($reference.FullName)"
                    }
                    $fileVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($probe)
                    if ($fileVersion.FileMajorPart -eq 42) { throw "Developer file version in $id / $($entry.FullName)" }
                    if ($id.StartsWith('System.')) { Write-Output "$($entry.FullName) $($assembly.FullName)" }
                }
                Write-Output "$id $version matches the CLR binding identities of all $($entries.Count) managed assets in $oldVersion"
            } finally { $original.Dispose() }
        } finally { $zip.Dispose() }
    }
} finally { Remove-Item -LiteralPath $temp -Recurse -Force }
