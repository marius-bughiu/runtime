# Licensed to the .NET Foundation under one or more agreements.
# The .NET Foundation licenses this file to you under the MIT license.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
[xml]$props = Get-Content -Raw (Join-Path $root 'eng/Versions.props')
$pin = $props.SelectSingleNode('//MicrosoftNativeQuicMsQuicSchannelVersion').InnerText
$package = 'Microsoft.Native.Quic.MsQuic.Schannel'
$scratch = [IO.Directory]::CreateTempSubdirectory('forever-msquic-')

try {
    & nuget install $package -Version $pin -ConfigFile (Join-Path $root 'NuGet.config') -OutputDirectory $scratch.FullName -ExcludeVersion -DirectDownload -NonInteractive -Verbosity quiet
    if ($LASTEXITCODE -ne 0) { throw "Could not restore $package $pin from the runtime feeds." }

    $machines = @{ x64 = 'Amd64'; x86 = 'I386'; arm64 = 'Arm64' }
    foreach ($arch in $machines.Keys) {
        # This is the native asset path consumed by System.Net.Quic.csproj.
        $path = Join-Path $scratch.FullName "$package/build/native/bin/$arch/msquic.dll"
        $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($path)
        $version = [Version]::new($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart)
        # Both December advisories have separate fixed versions on the 2.5 and 2.6 lines.
        if ($version -lt [Version]'2.5.14' -or ($version -ge [Version]'2.6.0' -and $version -lt [Version]'2.6.5')) {
            throw "$arch contains an affected MsQuic version ($version)."
        }
        $stream = [IO.File]::OpenRead($path)
        try {
            $reader = [Reflection.PortableExecutable.PEReader]::new($stream)
            try {
                if ($reader.PEHeaders.CoffHeader.Machine.ToString() -ne $machines[$arch]) {
                    throw "Wrong native binary for $arch."
                }
            } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
        Write-Output "$arch msquic.dll $($info.FileVersion)"
    }

    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class MsQuicSmokeTest
{
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int OpenApi(uint version, out IntPtr table);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void CloseApi(IntPtr table);

    public static void Check(string path)
    {
        IntPtr dll = NativeLibrary.Load(path);
        try
        {
            var open = Marshal.GetDelegateForFunctionPointer<OpenApi>(NativeLibrary.GetExport(dll, "MsQuicOpenVersion"));
            var close = Marshal.GetDelegateForFunctionPointer<CloseApi>(NativeLibrary.GetExport(dll, "MsQuicClose"));
            int status = open(2, out IntPtr table);
            if (status < 0 || table == IntPtr.Zero)
                throw new InvalidOperationException($"Could not open MsQuic API v2 (status {status}).");
            close(table);
        }
        finally { NativeLibrary.Free(dll); }
    }
}
'@
    $hostArch = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant()
    $hostDll = Join-Path $scratch.FullName "$package/build/native/bin/$hostArch/msquic.dll"
    # Build the actual Windows library so its NativeBinPlaceItem targets populate the runtime pack.
    & "$root/dotnet.cmd" --version
    if ($LASTEXITCODE) { throw 'SDK bootstrap failed.' }
    $sdk = (Get-Content (Join-Path $root 'artifacts/toolset/sdk.txt') -Raw).Trim()
    # A runtime-only servicing update need not include a matching reference pack.
    $refPack = Get-ChildItem -LiteralPath "$sdk/packs/Microsoft.NETCore.App.Ref" -Directory |
        Where-Object {
            $_.Name -match '^8\.0\.\d+$' -and
                (Test-Path -LiteralPath (Join-Path $_.FullName 'ref/net8.0/System.Runtime.dll') -PathType Leaf)
        } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
    if (!$refPack) { throw "No installed .NET 8 reference pack found under $sdk." }
    $refs = "$($refPack.FullName)/ref/net8.0/"
    Write-Output "Using .NET 8 reference assemblies from $refs"
    $project = Join-Path $root 'src/libraries/System.Net.Quic/src/System.Net.Quic.csproj'
    $properties = @('-p:Configuration=Release', "-p:TargetArchitecture=$hostArch",
        '-p:UseLocalTargetingRuntimePack=false', "-p:MicrosoftNetCoreAppRefPackRefDir=$refs")
    & "$sdk/dotnet.exe" build $project -f net8.0-windows @properties
    if ($LASTEXITCODE) { throw 'Windows System.Net.Quic build failed.' }
    & "$sdk/dotnet.exe" build "$root/src/libraries/System.Net.Security/src/System.Net.Security.csproj" -f net8.0-windows @properties
    if ($LASTEXITCODE) { throw 'Windows System.Net.Security build failed.' }

    $pack = & "$sdk/dotnet.exe" msbuild $project -nologo -p:TargetFramework=net8.0-windows @properties -getProperty:MicrosoftNetCoreAppRuntimePackNativeDir
    if ($LASTEXITCODE -or !$pack) { throw 'Could not resolve the runtime pack native directory.' }
    $staged = Join-Path ($pack | Select-Object -Last 1) 'msquic.dll'
    if ((Get-FileHash $staged).Hash -ne (Get-FileHash $hostDll).Hash) {
        throw 'Staged runtime pack DLL differs from the verified dependency.'
    }
    [MsQuicSmokeTest]::Check($staged)
    Write-Output "Verified the staged $hostArch runtime pack and opened and closed MsQuic API v2 at $staged."

    # Use a private test host. The Windows implementation loads msquic.dll beside System.Net.Quic.dll.
    $runtime = Get-ChildItem -LiteralPath "$sdk/shared/Microsoft.NETCore.App" -Directory |
        Where-Object { $_.Name -match '^8\.0\.\d+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'coreclr.dll') -PathType Leaf) } |
        Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
    if (!$runtime) { throw "No installed .NET 8 runtime found under $sdk." }
    $testHost = Join-Path $scratch.FullName 'quic-host'
    $shared = "$testHost/shared/Microsoft.NETCore.App"
    New-Item $shared -ItemType Directory -Force | Out-Null
    Copy-Item "$sdk/dotnet.exe" $testHost
    Copy-Item "$sdk/host" $testHost -Recurse
    Copy-Item $runtime.FullName "$shared/" -Recurse
    $managed = Join-Path $root 'artifacts/bin/System.Net.Quic/Release/net8.0-windows/System.Net.Quic.dll'
    $security = Join-Path $root 'artifacts/bin/System.Net.Security/Release/net8.0-windows/System.Net.Security.dll'
    foreach ($asset in @($managed, $security, $staged)) {
        $loaded = Join-Path "$shared/$($runtime.Name)" (Split-Path $asset -Leaf)
        Copy-Item $asset $loaded -Force
        if ((Get-FileHash $asset).Hash -ne (Get-FileHash $loaded).Hash) { throw "Test host asset mismatch for $asset" }
    }
    $env:FOREVER_TEST_SECURITY_SHA256 = (Get-FileHash $security).Hash
    $tests = Join-Path $root 'src/libraries/System.Net.Quic/tests/FunctionalTests/System.Net.Quic.Functional.Tests.csproj'
    $case = 'System.Net.Quic.Tests.QuicStreamTests.BasicTest'
    $configCase = 'System.Net.Quic.Tests.QuicStreamTests.LocalServerCertificateConfiguresQuic'
    $callbackCase = 'System.Net.Quic.Tests.QuicStreamTests.LocalConnectionOptionsCallbackRunsOnThreadPool'
    $results = Join-Path $scratch.FullName 'results'
    & "$sdk/dotnet.exe" test $tests -f net8.0-windows @properties "-p:NetCoreAppCurrentTestHostPath=$testHost/" `
        --filter "FullyQualifiedName=$case|FullyQualifiedName=$configCase|FullyQualifiedName=$callbackCase" --results-directory $results --logger 'trx;LogFileName=roundtrip.trx'
    if ($LASTEXITCODE) { throw 'Windows QUIC stream test failed.' }
    [xml]$trx = Get-Content "$results/roundtrip.trx" -Raw
    $cases = @($trx.TestRun.Results.UnitTestResult)
    $passed = @($cases | Where-Object outcome -eq 'Passed' | ForEach-Object testName)
    if ($cases.Count -ne 3 -or (Compare-Object @($case, $configCase, $callbackCase) $passed)) {
        throw 'Expected the local configuration, callback scheduling and stream round-trip tests to pass.'
    }
    Write-Output "Verified $case with the staged $hostArch runtime pack."
} finally {
    $scratch.Delete($true)
}
