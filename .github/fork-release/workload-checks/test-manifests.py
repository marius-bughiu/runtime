"""Exercise the two compiled tasks using their real .NET 8 package/target registrations."""
from pathlib import Path
import json
import shutil
import subprocess
import tempfile
import zipfile
import xml.etree.ElementTree as ET


root = Path.cwd()
packages = list((root / 'artifacts/packages/Release').rglob('Microsoft.NET.Runtime.MonoTargets.Sdk.*.nupkg'))
packages = [p for p in packages if not p.name.endswith('.symbols.nupkg')]
if len(packages) != 1:
    raise ValueError(f'Expected the single built Mono SDK pack, found {packages}')
with tempfile.TemporaryDirectory() as temp:
    d = Path(temp)
    with zipfile.ZipFile(packages[0]) as package:
        package.extractall(d / 'sdk')
    props = d / 'sdk/Sdk/MonoTargetsTasks.props'
    wasm = root / 'src/mono/wasm/build/WasmApp.Native.targets'
    for path, name in [(props, 'MonoRuntimeComponentManifestReadTask'), (wasm, 'ReadEmccProps')]:
        task = next(t for t in ET.parse(path).getroot().findall('UsingTask') if t.get('TaskName') == name)
        assert 'TaskFactory' not in task.attrib
    manifest = d / 'runtime.json'
    manifest.write_text(json.dumps({'items': {'_MonoRuntimeAvailableComponents': [{'Identity':'diagnostics', 'Flavor':'desktop'}], 'EmccDefaultExportedFunctions': ['_main']}}))
    project = ET.Element('Project')
    wasm_builders = list((root / 'artifacts/bin/WasmAppBuilder').rglob('net8.0/WasmAppBuilder.dll'))
    if len(wasm_builders) != 1:
        raise ValueError(f'Cannot identify the built WebAssembly tasks assembly: {wasm_builders}')
    properties = ET.SubElement(project, 'PropertyGroup')
    ET.SubElement(properties, 'WasmAppBuilderTasksAssemblyPath').text = str(wasm_builders[0])
    ET.SubElement(project, 'Import', Project=str(props))
    ET.SubElement(project, 'Import', Project=str(wasm))
    verify = ET.SubElement(project, 'Target', Name='Verify')
    for task, output, group in [('MonoRuntimeComponentManifestReadTask', '_MonoRuntimeAvailableComponents', 'Components'), ('ReadEmccProps', 'EmccDefaultExportedFunctions', 'Functions')]:
        element = ET.SubElement(verify, task, JsonFilePath=str(manifest))
        ET.SubElement(element, 'Output', TaskParameter=output, ItemName=group)
    ET.SubElement(verify, 'Error', Condition="'@(Components)' != 'diagnostics' Or '%(Components.Flavor)' != 'desktop' Or '@(Functions)' != '_main'", Text='Unexpected task output')
    ET.ElementTree(project).write(d / 'test.proj')
    for dotnet, directory, expected_major in [(str(root / 'dotnet.sh'), root, 8), (shutil.which('dotnet'), d, 11)]:
        version = subprocess.check_output([dotnet, '--version'], cwd=directory, text=True).strip()
        if int(version.split('.')[0]) != expected_major:
            raise ValueError(f'Expected SDK major {expected_major}, selected {version}')
        flags = ['-mt'] if expected_major == 11 else []
        subprocess.run([dotnet, 'msbuild', str(d / 'test.proj'), '-t:Verify', '-nologo', *flags], cwd=directory, check=True)
        print(f'Verified {packages[0].name} manifest task outputs on SDK {version} {flags}', flush=True)
