# Building the Linux x64 runtime release

Use an x86-64 Ubuntu runner and a fresh checkout. Install the native build dependencies before starting the build. The repository's shell scripts bootstrap the pinned .NET SDK.

```bash
sudo ./eng/install-native-dependencies.sh linux
sudo apt-get install -y lld ninja-build python-is-python3 unzip
export RELEASE_STAGE="$(mktemp -d)"
bash .github/fork-release/build.sh
```

`files/` contains the Linux x64 runtime archive with the `dotnet` host, hostfxr, and `Microsoft.NETCore.App`. The build extracts the archive and runs its host to check the installed runtime version.

`packages/` contains the runtime, reference and apphost packs for SDK consumption, plus the separately versioned `System.Formats.Cbor`, `System.Security.Cryptography.Cose`, and `System.Net.Http.WinHttpHandler` libraries. The library pack step builds each project's full target framework list. Reserve the existing framework pack identities for feeds used by an appropriately configured SDK. Changing a pack's name alone prevents normal SDK resolution.

The archive and framework packs use the stable version declared by `eng/Versions.props`. The three libraries use their own project servicing versions. Bump the relevant source versions for a new patch before tagging. Reusing the same package identity and version conflicts with an existing feed release.
