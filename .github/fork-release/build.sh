#!/usr/bin/env bash
set -euo pipefail
export DotNetUseShippingVersions=true DisableSourceLink=false EnableSourceControlManagerQueries=true

cd "$(git rev-parse --show-toplevel)"
revision=$(git rev-parse --verify HEAD)
[[ "$revision" =~ ^[0-9a-f]{40}$ && "${GITHUB_SHA:-$revision}" == "$revision" ]] || {
    echo "The runtime checkout does not match the requested commit." >&2; exit 1;
}
revision_properties=(/p:RepositoryType=git /p:RepositoryUrl=https://github.com/marius-bughiu/runtime "/p:RepositoryCommit=$revision" "/p:SourceRevisionId=$revision")
stage=${RELEASE_STAGE:?Set RELEASE_STAGE to an empty absolute directory}
[[ "$stage" == /* && -d "$stage" && -z "$(ls -A -- "$stage")" ]]
[[ "$(uname -s)-$(uname -m)" == Linux-x86_64 ]]
shipping=artifacts/packages/Release/Shipping
[[ ! -e "$shipping" ]] || { echo "Use a clean checkout for release packaging." >&2; exit 1; }

# The packs.product subset builds the standalone runtime archive and the SDK packs.
./build.sh -s clr+libs+host+packs.product -c Release -arch x64 "${revision_properties[@]}"

version=$(python3 -c 'import xml.etree.ElementTree as ET; print(ET.parse("eng/Versions.props").findtext(".//ProductVersion"))')
[[ "$version" =~ ^8\.0\.[0-9]+$ ]]
archive="$shipping/dotnet-runtime-$version-linux-x64.tar.gz"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/runtime"
tar -xzf "$archive" -C "$scratch/runtime"
DOTNET_ROOT="$scratch/runtime" DOTNET_MULTILEVEL_LOOKUP=0 "$scratch/runtime/dotnet" --list-runtimes > "$scratch/inventory"
grep -Fq "Microsoft.NETCore.App $version [" "$scratch/inventory"
python3 .github/fork-release/test-runtime.py "$scratch/runtime" "$version"
python3 .github/fork-release/check-debugger.py "$scratch/runtime" "$version"

# Verify the actual runtime, reference and apphost NuGets using the upstream packaging suite.
./dotnet.sh test src/installer/tests/Microsoft.DotNet.CoreSetup.Packaging.Tests/Microsoft.DotNet.CoreSetup.Packaging.Tests.csproj \
    -c Release "${revision_properties[@]}" -p:SkipBuildingSharedFrameworkTestDependencies=true \
    --filter 'FullyQualifiedName~Microsoft.DotNet.CoreSetup.Packaging.Tests.NETCoreTests' \
    --logger "trx;LogFileName=runtime-packaging.trx" --results-directory "$scratch"
python3 - "$scratch/runtime-packaging.trx" <<'PYTHON'
import sys
import xml.etree.ElementTree as ET
tests = ET.parse(sys.argv[1]).findall('.//{*}UnitTestResult')
expected = {'NETCoreTargetingPackIsValid', 'NETCoreAppHostPackIsValid', 'NETCoreRuntimePackIsValid'}
passed = {test.get('testName').split('.')[-1] for test in tests if test.get('outcome') == 'Passed'}
if passed != expected:
    sys.exit(f'Incomplete runtime package checks: {sorted(passed)}')
print('Passed all three vendor product package checks')
PYTHON

packages=()
for id in Microsoft.NETCore.App.Ref Microsoft.NETCore.App.Runtime.linux-x64 Microsoft.NETCore.App.Host.linux-x64; do
    packages+=("$shipping/$id.$version.nupkg")
done

# These public libraries are serviced independently. Explicit pack builds every
# framework in each project; the normal RID build can produce just its own TFM.
for id in System.Formats.Cbor System.Security.Cryptography.Cose System.Net.Http.WinHttpHandler; do
    project="src/libraries/$id/src/$id.csproj"
    output="$scratch/$id"
    ./dotnet.sh build "$project" -c Release "${revision_properties[@]}" -p:BuildAllConfigurations=true -p:EnableWindowsTargeting=true -p:SuppressFinalPackageVersion=false -p:StabilizePackageVersion=true
    ./dotnet.sh pack "$project" --no-build -c Release "${revision_properties[@]}" -p:BuildAllConfigurations=true -p:EnableWindowsTargeting=true -p:SuppressFinalPackageVersion=false -p:StabilizePackageVersion=true -o "$output"
    shopt -s nullglob
    candidates=("$output/$id".[0-9]*.nupkg)
    binaries=()
    for candidate in "${candidates[@]}"; do
        [[ "$candidate" == *.symbols.nupkg ]] || binaries+=("$candidate")
    done
    (( ${#binaries[@]} == 1 )) || { echo "Expected one freshly packed $id." >&2; exit 1; }
    packages+=("${binaries[0]}")
done

for package in "${packages[@]}"; do
    unzip -tq "$package"
    if unzip -Z1 "$package" '.signature.p7s' >/dev/null 2>&1; then
        echo "Expected a locally built unsigned package: $package" >&2
        exit 1
    fi
done
mkdir "$stage/files" "$stage/packages"
cp -- "$archive" "$stage/files/"
cp -- "${packages[@]}" "$stage/packages/"
