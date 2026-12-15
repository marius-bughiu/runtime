#!/usr/bin/env bash
# Licensed to the .NET Foundation under one or more agreements.
# The .NET Foundation licenses this file to you under the MIT license.
set -euo pipefail

library=$1
product_target=$2
tests=$3
test_target=$4
filter=$5
minimum_cases=$6

./dotnet.sh --version
sdk=$(dirname "$(realpath .dotnet/dotnet)")
version=$("$sdk/dotnet" --list-runtimes | awk '$1 == "Microsoft.NETCore.App" && $2 ~ /^8\.0\.[0-9]+$/ { print $2 }' | sort -V | tail -1)
test -n "$version"
scratch=$(mktemp -d)
host="$scratch/host"
framework="$host/shared/Microsoft.NETCore.App/$version"
mkdir -p "$framework" "$scratch/results"
cp "$sdk/dotnet" "$host"
cp -a "$sdk/host" "$host"
cp -a "$sdk/shared/Microsoft.NETCore.App/$version/." "$framework/"
props=(-c Release -p:UseLocalTargetingRuntimePack=false "-p:MicrosoftNetCoreAppRefPackRefDir=$sdk/packs/Microsoft.NETCore.App.Ref/$version/ref/net8.0/" "-p:NetCoreAppCurrentTestHostPath=$host/")
./dotnet.sh build "src/libraries/$library/src/$library.csproj" -f "$product_target" "${props[@]}"
product="artifacts/bin/$library/Release/$product_target/$library.dll"
cp "$product" "$framework/"
./dotnet.sh test "src/libraries/$library/tests/$tests.csproj" -f "$test_target" "${props[@]}" --filter "$filter" --results-directory "$scratch/results" --logger 'trx;LogFileName=focused.trx'
# Out-of-band libraries load from the test application's directory. Verify their bytes too.
appcopy="artifacts/bin/${tests##*/}/Release/$test_target/$library.dll"
if [[ -f "$appcopy" ]]; then cmp "$product" "$appcopy"; fi
python3 - "$scratch/results/focused.trx" "$minimum_cases" <<'PYTHON'
import sys
import xml.etree.ElementTree as ET

results = ET.parse(sys.argv[1]).findall(".//{*}UnitTestResult")
if len(results) < int(sys.argv[2]) or any(item.get("outcome") != "Passed" for item in results):
    raise SystemExit("Required focused cases must all execute and pass")
print(f"{len(results)} focused cases passed")
PYTHON
