param([Parameter(Mandatory)][string]$Packages)
$ErrorActionPreference = 'Stop'
$version = ([xml](Get-Content -Raw eng/Versions.props)).Project.PropertyGroup.ProductVersion | Where-Object { $_ }
$identities = @{
    'System.Formats.Cbor' = @('8.0.0.2', 'cc7b13ffcd2ddd51')
    'System.Security.Cryptography.Cose' = @('8.0.0.2', 'cc7b13ffcd2ddd51')
    'System.Net.Http.WinHttpHandler' = @('8.0.0.3', 'b03f5f7f11d50a3a')
}
$temp = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))).FullName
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
            if ($identities.ContainsKey($id)) {
                $entries = @($zip.Entries | Where-Object FullName -like "lib/*/$id.dll")
                if ($entries.Count -lt 5) { throw "Missing target framework assemblies in $id" }
                foreach ($entry in $entries) {
                    $probe = Join-Path $temp 'inspect.dll'
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $probe, $true)
                    $asm = [Reflection.AssemblyName]::GetAssemblyName($probe)
                    $token = [Convert]::ToHexString($asm.GetPublicKeyToken()).ToLowerInvariant()
                    if ($asm.Name -ne $id -or $asm.Version.ToString() -ne $identities[$id][0] -or $token -ne $identities[$id][1]) {
                        throw "Binding identity mismatch in $id / $($entry.FullName): $($asm.FullName)"
                    }
                    Write-Output "$($entry.FullName) $($asm.FullName)"
                }
            }
            Write-Output "$id $version"
        } finally { $zip.Dispose() }
    }
} finally { Remove-Item -LiteralPath $temp -Recurse -Force }
