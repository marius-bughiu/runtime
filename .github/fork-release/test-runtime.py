"""Execute a managed payload with the host and framework in the staged runtime archive."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile


def main():
    root = Path.cwd()
    runtime = Path(sys.argv[1]).resolve()
    version = sys.argv[2]
    sha = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
    stamp = runtime / 'shared' / 'Microsoft.NETCore.App' / version / '.version'
    if stamp.read_text(encoding='utf-8-sig').splitlines()[:2] != [sha, version]:
        raise ValueError(f'The runtime archive did not record the checked-out source {sha} and product {version}')
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        (work / "ServicingChecks.cs").write_bytes((root / ".github/fork-release/runtime-probe/ServicingChecks.cs").read_bytes())
        project = work / "RuntimeProbe.csproj"
        project.write_text('<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup>'
                           '<OutputType>Exe</OutputType><TargetFramework>net8.0</TargetFramework>'
                           '<NuGetAudit>false</NuGetAudit></PropertyGroup></Project>')
        (work / "NuGet.Config").write_text('<configuration><packageSources><clear/></packageSources></configuration>')
        (work / "Program.cs").write_text('''using System;
using System.IO;
using System.IO.Compression;
using System.Text.Json;
var comparison = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
if (Environment.Version.ToString() != args[0]
    || !Path.GetFullPath(typeof(object).Assembly.Location).Equals(Path.GetFullPath(args[1]), comparison))
    throw new Exception($"Unexpected managed runtime {Environment.Version}: {typeof(object).Assembly.Location}");
if (args.Length > 5 && !Path.GetFullPath(Environment.ProcessPath!).Equals(Path.GetFullPath(args[5]), comparison))
    throw new Exception($"Apphost path mismatch: {Environment.ProcessPath}");
using var buffer = new MemoryStream();
using (var zip = new ZipArchive(buffer, ZipArchiveMode.Create, true))
using (var entry = zip.CreateEntry("hello.json").Open())
    JsonSerializer.Serialize(entry, 116);
buffer.Position = 0;
using (var zip = new ZipArchive(buffer, ZipArchiveMode.Read))
using (var entry = zip.GetEntry("hello.json")!.Open())
    if (JsonSerializer.Deserialize<int>(entry) != 116) throw new Exception("Managed round trip failed");
if (System.Runtime.GCSettings.IsServerGC != (args[3] == "1") ||
    Convert.ToBoolean(GC.GetConfigurationVariables()["ConcurrentGC"]) != (args[4] == "1"))
    throw new Exception($"Unexpected collector configuration for server={args[3]}, concurrent={args[4]}");
ServicingChecks.Run(args[2]);
Console.WriteLine($"Verified ordinary compacting collection with server={args[3]}, concurrent={args[4]}");
Console.WriteLine($"Executed managed code on {Environment.Version} from {typeof(object).Assembly.Location}");
''')
        windows = os.name == 'nt'
        wrapper = root / ('dotnet.cmd' if windows else 'dotnet.sh')
        builder = os.environ.copy()
        builder.pop('DOTNET_ROOT', None)
        build = [str(wrapper), 'build', str(project), '-c', 'Release', '--nologo']
        if not windows:
            pack = root / 'artifacts/packages/Release/Shipping' / f'Microsoft.NETCore.App.Host.linux-x64.{version}.nupkg'
            template = work / 'apphost-template'
            with zipfile.ZipFile(pack) as archive:
                template.write_bytes(archive.read('runtimes/linux-x64/native/apphost'))
            template.chmod(0o755)
            build.append(f'-p:AppHostSourcePath={template}')
        subprocess.run(build, env=builder, check=True)
        host = runtime / ('dotnet.exe' if windows else 'dotnet')
        corelib = runtime / 'shared' / 'Microsoft.NETCore.App' / version / 'System.Private.CoreLib.dll'
        for server, concurrent in [('0', '0'), ('0', '1'), ('1', '0'), ('1', '1')]:
            settings = {**os.environ, 'DOTNET_ROOT': str(runtime), 'DOTNET_MULTILEVEL_LOOKUP': '0',
                        'DOTNET_PROCESSOR_COUNT': '2', 'DOTNET_gcServer': server, 'DOTNET_gcConcurrent': concurrent}
            subprocess.run([str(host), str(work / 'bin/Release/net8.0/RuntimeProbe.dll'), version, str(corelib),
                            str(runtime), server, concurrent], env=settings, check=True)
        if not windows:
            apphost = work / 'bin/Release/net8.0/RuntimeProbe'
            subprocess.run([str(apphost), version, str(corelib), str(runtime), server, concurrent, str(apphost)],
                           env={**settings, 'DOTNET_ROOT_X64': str(runtime)}, check=True)
            print(f'Launched a managed application with the apphost from {pack.name}', flush=True)


if __name__ == '__main__':
    main()
