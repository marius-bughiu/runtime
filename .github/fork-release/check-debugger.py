"""Check the .NET 8 debugger event sizes and a managed breakpoint on the packaged runtime."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tarfile
import tempfile
import urllib.request


DEBUGGER = 'https://github.com/Samsung/netcoredbg/releases/download/3.1.3-1062/netcoredbg-linux-amd64.tar.gz'
DIGEST = '3814341c028c81ff7eea03ac316ad92e9ad7d705d2a00e3e3df269cdc241c763'


def check_layout(root, scratch):
    source = (root / 'src/coreclr/debug/shared/dbgtransportsession.cpp').read_text()
    start = source.index('DWORD DbgTransportSession::GetEventSize(DebuggerIPCEvent *pEvent)')
    end = source.index('\n}', start) + len('\n}')
    # The calculation uses only its event argument. Compile that entire body against the
    # actual debugger's headers, precompiled header and architecture-specific flags.
    getter = source[start:end].replace('DWORD DbgTransportSession::GetEventSize', 'static DWORD GetEventSize', 1)
    fixture = scratch / 'debug-sizes.cpp'
    fixture.write_text(f'#include "{root}/src/coreclr/debug/di/stdafx.h"\n#include "dbgtransportsession.h"\n'
                       '#undef STRESS_LOG1\n#define STRESS_LOG1(...) ((void)0)\n' + getter + '''
extern "C" void report_sizes(unsigned int base, unsigned int payload);
int main()
{
    DebuggerIPCEvent event{};
    const unsigned int base = offsetof(DebuggerIPCEvent, LeftSideStartupData);
    const unsigned int payload = sizeof(event.MetadataUpdateRequest);
    report_sizes(base, payload);
    DebuggerIPCEventType requests[] = { DB_IPCE_RESOLVE_UPDATE_METADATA_1, DB_IPCE_RESOLVE_UPDATE_METADATA_1_RESULT, DB_IPCE_RESOLVE_UPDATE_METADATA_2 };
    for (auto type : requests)
    {
        event.type = type;
        if (GetEventSize(&event) != base + payload) return 1;
    }
    event.type = DB_IPCE_RESOLVE_UPDATE_METADATA_2_RESULT;
    return GetEventSize(&event) == base ? 0 : 1;
}
''')
    for database in (root / 'artifacts/obj/coreclr').rglob('compile_commands.json'):
        entries = json.loads(database.read_text())
        entry = next((e for e in entries if e['file'].endswith('/debug/di/shared.cpp')), None)
        if entry:
            break
    else:
        raise ValueError('Missing compiler invocation for the native debugger')
    args = entry.get('arguments') or shlex.split(entry['command'])
    output = scratch / 'debug-sizes.o'
    args[args.index('-o') + 1] = str(output)
    args[args.index(entry['file'])] = str(fixture)
    subprocess.run([*args, '-ffunction-sections', '-fdata-sections'], cwd=entry['directory'], check=True)
    reporter = scratch / 'report.c'
    reporter.write_text('#include <stdio.h>\nvoid report_sizes(unsigned int base, unsigned int payload) { printf("Native metadata event header %u bytes, request %u bytes\\n", base, payload); }')
    subprocess.run(['cc', '-c', str(reporter), '-o', str(scratch / 'report.o')], check=True)
    binary = scratch / 'debug-sizes'
    subprocess.run(['c++', '-Wl,--gc-sections', str(output), str(scratch / 'report.o'), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
    print('Validated all four metadata event sizes against the .NET 8 debugger ABI', flush=True)


def check_session(root, scratch, runtime, version):
    archive = scratch / 'netcoredbg.tar.gz'
    urllib.request.urlretrieve(DEBUGGER, archive)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != DIGEST:
        raise ValueError('Unexpected NetCoreDbg archive checksum')
    with tarfile.open(archive, 'r:gz') as package:
        package.extractall(scratch / 'debugger', filter='data')
    debugger, = (scratch / 'debugger').rglob('netcoredbg/netcoredbg')
    work = scratch / 'app'
    work.mkdir()
    (work / 'Debuggee.csproj').write_text('<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup>'
                                          '<OutputType>Exe</OutputType><TargetFramework>net8.0</TargetFramework>'
                                          '</PropertyGroup></Project>')
    (work / 'NuGet.Config').write_text('<configuration><packageSources><clear/></packageSources></configuration>')
    (work / 'Program.cs').write_text('''using System;
public class Debuggee
{
    static void Checkpoint() => Console.WriteLine("Completed managed debugger checkpoint");
    public static void Main() => Checkpoint();
}
''')
    subprocess.run([str(root / 'dotnet.sh'), 'build', str(work / 'Debuggee.csproj'), '-c', 'Debug'], check=True)
    commands = work / 'commands'
    commands.write_text('break Debuggee.Checkpoint\nrun\nbacktrace\ncontinue\nquit\n')
    result = subprocess.run([str(debugger), '--interpreter=cli', f'--command={commands}', '--',
                             str(runtime / 'dotnet'), str(work / 'bin/Debug/net8.0/Debuggee.dll')],
                            cwd=work, env={**os.environ, 'DOTNET_ROOT': str(runtime), 'DOTNET_MULTILEVEL_LOOKUP': '0'},
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
    print(result.stdout, flush=True)
    result.check_returncode()
    loaded = runtime / 'shared/Microsoft.NETCore.App' / version / 'System.Private.CoreLib.dll'
    if (str(loaded) not in result.stdout or not re.search(r'breakpoint \d+ hit', result.stdout, re.I)
            or 'Debuggee.Checkpoint' not in result.stdout or 'Completed managed debugger checkpoint' not in result.stdout):
        raise ValueError('Incomplete managed breakpoint, stack or candidate runtime evidence')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('runtime', type=Path)
    parser.add_argument('version')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as d:
        check_layout(Path.cwd(), Path(d))
        check_session(Path.cwd(), Path(d), args.runtime.resolve(), args.version)
