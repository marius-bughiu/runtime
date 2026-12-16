"""Verify two updated, real TZif files in the browser or WASI source-built archive."""
from pathlib import Path
import hashlib
import os
import subprocess
import sys


os_name = sys.argv[1]
archives = [p for p in Path('artifacts').rglob('wasm-bundled-timezones.a') if p.is_file()]
if not archives:
    sys.exit(f'Missing source-built {os_name} timezone archive')
packages = Path(os.environ.get('NUGET_PACKAGES', Path.home() / '.nuget/packages'))
paths = [packages, Path('.packages')]
zones = {'America/Havana': 'd2ba5f8960acb66655c19dfd94de72a07f51cb8ef55f843b801409d460432578',
         'America/Sao_Paulo': 'c4eabfbec6a00d9b1674de2f926542d318bb6bc6805097be22f53a435672de2a'}
for region, expected in zones.items():
    path = next(p / 'system.runtime.timezonedata/8.0.0-beta.26554.4/contentFiles/any/any/data' / region for p in paths if (p / 'system.runtime.timezonedata/8.0.0-beta.26554.4/contentFiles/any/any/data' / region).is_file())
    payload = path.read_bytes()
    assert hashlib.sha256(payload).hexdigest() == expected
    if not any(payload in archive.read_bytes() for archive in archives):
        sys.exit(f'Pinned {region} bytes missing from {os_name} archive')
    print(f'{os_name} packaged {region} from IANA 2026f, SHA-256 {expected}')
