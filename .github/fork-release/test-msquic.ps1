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
    [MsQuicSmokeTest]::Check($hostDll)
    Write-Output "Opened and closed MsQuic API v2 on $hostArch."
} finally {
    $scratch.Delete($true)
}
