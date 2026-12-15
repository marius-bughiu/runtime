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
if (Test-Path $shipping) { throw 'Use a fresh checkout for Windows product packaging.' }

& .\build.cmd -subset clr+libs+host+packs.product -c Release -arch x64 @revisionProperties
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$files = New-Item -ItemType Directory -Path (Join-Path $stage 'files')
$packages = New-Item -ItemType Directory -Path (Join-Path $stage 'packages')
$archive = "dotnet-runtime-$version-win-x64.zip"

function Copy-Product([string]$name, [string]$destination) {
    $matches = @(Get-ChildItem -Path $shipping -Recurse -File -Filter $name)
    if ($matches.Count -ne 1) { throw "Expected one freshly built $name, found $($matches.Count)" }
    Copy-Item -LiteralPath $matches[0].FullName -Destination $destination
}
Copy-Product $archive $files.FullName
foreach ($id in 'Microsoft.NETCore.App.Runtime.win-x64','Microsoft.NETCore.App.Host.win-x64','Microsoft.NETCore.App.Ref','Microsoft.NETCore.App.Crossgen2.win-x64') {
    Copy-Product "$id.$version.nupkg" $packages.FullName
}

$probe = Join-Path $env:RUNNER_TEMP 'runtime-host-probe'
[IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $files.FullName $archive), $probe)
$env:DOTNET_ROOT = $probe
$env:DOTNET_MULTILEVEL_LOOKUP = '0'
$hostPath = Join-Path $probe 'dotnet.exe'
$installed = & $hostPath --list-runtimes
if ($LASTEXITCODE -or -not ($installed -match "^Microsoft\.NETCore\.App $([regex]::Escape($version)) \[")) {
    throw "Built host does not recognize Microsoft.NETCore.App $version"
}
foreach ($path in "host/fxr/$version/hostfxr.dll", "shared/Microsoft.NETCore.App/$version/coreclr.dll",
    "shared/Microsoft.NETCore.App/$version/System.Private.CoreLib.dll", "shared/Microsoft.NETCore.App/$version/msquic.dll") {
    if (-not (Test-Path -LiteralPath (Join-Path $probe $path) -PathType Leaf)) { throw "Missing $path" }
}
$quic = (Get-Item (Join-Path $probe "shared/Microsoft.NETCore.App/$version/msquic.dll")).VersionInfo
if ($quic.FileVersion -notlike '2.5.14*') { throw "Unexpected MsQuic version $($quic.FileVersion)" }
$installed
python "$PSScriptRoot/test-runtime.py" $probe $version
if ($LASTEXITCODE) { exit $LASTEXITCODE }
& .\build.cmd -subset packs.installers -c Release -arch x64 @revisionProperties
if ($LASTEXITCODE) { exit $LASTEXITCODE }
foreach ($name in 'dotnet-runtime','dotnet-host','dotnet-hostfxr','dotnet-targeting-pack','dotnet-apphost-pack') {
    Copy-Product "$name-$version-win-x64.msi" $files.FullName
}
Get-ChildItem $stage -Recurse -File | Get-FileHash -Algorithm SHA256 | Format-Table -AutoSize -Wrap
