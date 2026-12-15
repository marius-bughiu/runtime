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

## Windows SDK inputs and integration previews

The `build` operation also runs the Windows x64 runtime build and the upstream native installer targets. Its separate `runtime-win-x64-<attempt>` artifact supplies the SDK installer with the host / shared-framework ZIP, the host, hostfxr, runtime, targeting-pack and apphost-pack MSIs, and the original-ID runtime, host and reference NuGet packs. The staged host must recognize the source product version and include the serviced MsQuic DLL. Each platform checks the actual NuGet identities, and the Linux job checks every staged out-of-band library assembly’s binding version and public key token.

To validate a proposed servicing source commit before merging, dispatch `fork-build.yml` at its `servicing/*` branch with `operation=preview-build`. This operation uploads Actions artifacts. Release preparation uses the separate servicing-branch provenance checks. Windows builds require the Visual Studio 2022 C++ tools on a Windows 2022 x64 runner.

The Windows x64 artifact also includes its Crossgen2 compiler package. Separate Windows x86 and ARM64 jobs build each target’s apphost from the same source, verify the PE machine type, and stage the corresponding NuGet package and cross-target WiX MSI for the x64 SDK. The `runtime-apphost-win-<arch>-<attempt>` artifacts have the same `files/` and `packages/` layout. To run just those two jobs on a proposed servicing source, use `preview-apphosts`.

Both x64 jobs run a small managed JSON and ZIP round trip using the extracted product host and its own CoreLib. Candidate builds select Arcade’s shipping version calculation. The pack checks compare every managed runtime, reference and out-of-band library assembly with the matching asset in the SHA-256-pinned, published Microsoft baseline package, including full public keys and CLR versions. The comparison covers Windows-specific out-of-band implementation DLLs as well as the net462 and net8.0 assets. Developer file versions are rejected.

The packaging scripts enable the runtime repository’s source-control queries so its own packaging target writes `shared/Microsoft.NETCore.App/<version>/.version`. The host probe requires the commit recorded there to equal the build checkout and the product version to equal the source-declared version.
