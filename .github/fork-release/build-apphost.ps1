param([Parameter(Mandatory)][ValidateSet('x86','arm64')][string]$Architecture)
$ErrorActionPreference = 'Stop'
$env:DotNetUseShippingVersions = 'true'
$env:DisableSourceLink = 'false'
$env:EnableSourceControlManagerQueries = 'true'
$revision = git rev-parse --verify HEAD
if ($LASTEXITCODE -or $revision -cnotmatch '^[0-9a-f]{40}$' -or ($env:GITHUB_SHA -and $env:GITHUB_SHA -cne $revision)) {
    throw 'The runtime checkout does not match the requested commit.'
}
$revisionProperties = @('-p:RepositoryType=git', '-p:RepositoryUrl=https://github.com/marius-bughiu/runtime', "-p:RepositoryCommit=$revision", "-p:SourceRevisionId=$revision")
$stage = $env:RELEASE_STAGE
if (-not [IO.Path]::IsPathFullyQualified($stage) -or -not (Test-Path -LiteralPath $stage -PathType Container) -or @(Get-ChildItem -Force $stage).Count) {
    throw 'Set RELEASE_STAGE to an empty absolute directory.'
}
$version = ([xml](Get-Content -Raw eng/Versions.props)).Project.PropertyGroup.ProductVersion | Where-Object { $_ }
if ($version -notmatch '^8\.0\.\d+$') { throw "Unexpected source version $version" }
$shipping = Join-Path $PWD 'artifacts/packages/Release/Shipping'
if (Test-Path $shipping) { throw 'Use a fresh checkout for cross-target apphosts.' }

# The portable host and the single-file host depend on architecture-specific CoreCLR and DAC builds.
& .\build.cmd -subset clr.runtime+host.native -arch $Architecture -c Release @revisionProperties
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$project = 'src/installer/pkg/sfx/Microsoft.NETCore.App/Microsoft.NETCore.App.Host.sfxproj'
& .\dotnet.cmd msbuild $project -restore '-target:Build;Pack;GenerateInstallers' '-p:TargetOS=windows' "-p:TargetArchitecture=$Architecture" '-p:Configuration=Release' @revisionProperties
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$id = "Microsoft.NETCore.App.Host.win-$Architecture"
$packages = New-Item -ItemType Directory -Path (Join-Path $stage 'packages')
$files = New-Item -ItemType Directory -Path (Join-Path $stage 'files')
$package = Get-Item -LiteralPath (Join-Path $shipping "$id.$version.nupkg")
$msi = Get-Item -LiteralPath (Join-Path $shipping "dotnet-apphost-pack-$version-win-x64_${Architecture}.msi")
$zip = [IO.Compression.ZipFile]::OpenRead($package.FullName)
try {
    $apphost = $zip.GetEntry("runtimes/win-$Architecture/native/apphost.exe")
    if (-not $apphost) { throw "Missing $Architecture apphost in $id" }
    $temp = Join-Path $env:RUNNER_TEMP "$Architecture-apphost.exe"
    [IO.Compression.ZipFileExtensions]::ExtractToFile($apphost, $temp, $true)
    $bytes = [IO.File]::ReadAllBytes($temp)
    $pe = [BitConverter]::ToInt32($bytes, 0x3c)
    $machine = [BitConverter]::ToUInt16($bytes, $pe + 4)
    $expected = if ($Architecture -eq 'x86') { 0x14c } else { 0xaa64 }
    if ($machine -ne $expected) { throw "Unexpected apphost machine $machine for $Architecture" }
} finally { $zip.Dispose() }
Copy-Item $package.FullName $packages.FullName
Copy-Item $msi.FullName $files.FullName
& "$PSScriptRoot/verify-packs.ps1" $packages.FullName
Get-ChildItem $stage -Recurse -File | Get-FileHash -Algorithm SHA256 | Format-Table -AutoSize -Wrap
