# Licensed to the .NET Foundation under one or more agreements.
# The .NET Foundation licenses this file to you under the MIT license.
"""Evaluate a servicing package's NuGet and assembly identities on all its targets."""
import json
import os
from pathlib import Path
import subprocess
import sys


def main():
    library, package_version, assembly_version = sys.argv[1:]
    windows = os.name == "nt"
    wrapper = Path("dotnet.cmd" if windows else "dotnet.sh").resolve()
    subprocess.run([str(wrapper), "--version"], check=True)
    # dotnet.cmd prints the selected SDK directory before MSBuild's JSON output.
    # After bootstrapping use the Windows toolset record; Unix can call its quiet wrapper.
    host = Path(Path("artifacts/toolset/sdk.txt").read_text().strip(), "dotnet.exe") if windows else wrapper
    project = Path("src/libraries", library, "src", library + ".csproj")
    properties = ["PackageId", "PackageVersion", "AssemblyName", "AssemblyVersion", "TargetFrameworks"]
    command = [
        str(host), "msbuild", str(project), "-nologo", "-p:Configuration=Release",
        "-p:StabilizePackageVersion=true", "-p:SuppressFinalPackageVersion=false",
        "-p:EnableWindowsTargeting=true", "-getProperty:" + ",".join(properties),
    ]

    def evaluate(*arguments):
        output = subprocess.check_output([*command, *arguments], text=True)
        return json.loads(output)["Properties"]

    expected = [library, package_version, library, assembly_version]
    frameworks = evaluate()["TargetFrameworks"].split(";")
    if not all(frameworks):
        raise SystemExit("Package must declare its target frameworks")
    for framework in frameworks:
        values = evaluate("-p:TargetFramework=" + framework)
        actual = [values[key] for key in properties[:-1]]
        if actual != expected:
            raise SystemExit(f"{framework}: expected {expected}, evaluated {actual}")
        print(f"{framework}: {library} package {package_version}, assembly {assembly_version}")


if __name__ == "__main__":
    main()
