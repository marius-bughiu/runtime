"""Summarize actual NuGet dependency selections for the three affected .NET 8 build projects."""
import json
from pathlib import Path
import subprocess
import sys


projects = [
    'src/tasks/Crossgen2Tasks/Crossgen2Tasks.csproj',
    'src/tasks/installer.tasks/installer.tasks.csproj',
    'src/installer/tests/Microsoft.DotNet.CoreSetup.Packaging.Tests/Microsoft.DotNet.CoreSetup.Packaging.Tests.csproj',
]
for rel in projects:
    project = Path(rel).resolve()
    subprocess.run(['./dotnet.sh', 'restore', str(project), '-p:TargetArchitecture=x64', '-p:TargetOS=linux'], check=True)
    matches = []
    for path in Path('artifacts/obj').rglob('project.assets.json'):
        data = json.loads(path.read_text(encoding='utf-8-sig'))
        if Path(data['project']['restore']['projectPath']).resolve() == project:
            matches.append(data)
    if not matches:
        sys.exit(f'Missing restored assets for {rel}')
    for assets in matches:
        for target, libraries in assets['targets'].items():
            pkcs = [k for k in libraries if k.split('/')[0].lower() == 'system.security.cryptography.pkcs']
            if project.name == 'Microsoft.DotNet.CoreSetup.Packaging.Tests.csproj' and pkcs != ['System.Security.Cryptography.Pkcs/8.0.2']:
                sys.exit(f'Expected the serviced PKCS dependency in the packaging test graph for {target}, found {pkcs}')
            print(f'{rel}, {target}: {", ".join(pkcs) if pkcs else "no Pkcs package in resolved target"}', flush=True)
