# Forever CLR servicing instructions

These instructions cover Forever CLR work on the .NET runtime and libraries in this fork. Target `release/8.0` for .NET 8 servicing changes.

- Use the owning component issue to record applicability to .NET 8, the backport commit and test results. Document the reason when an advisory is inapplicable. Record the component commit and its regression test in the owning advisory issue.
- For a stable .NET `10.0.P` update, use runtime version `8.0.(1000 + 10 × P + R)` with P from 1 to 99. Use R = 0 for the initial release and 1 through 9 for successive corrections. For example, `10.0.16` maps to `8.0.1160`, and `10.0.16-r1` maps to `8.0.1161`. Follow the central policy for correction prerequisites, SDK feature-band versions and package identities. [Version and correction policy](https://github.com/marius-bughiu/dotnet/blob/release/8.0.1xx/.github/fork-release/README.md#record-the-release-evidence)
- Keep `Forever CLR` in human-readable text and `Forever.` in nuget.org IDs. Preserve assembly names, versions and public-key identities when re-identifying packages. Preserve upstream copyright, license and credits.
- Run a build or preview while reviewing fixes. Use the central release procedure only after all applicable advisories are resolved, the assembled artifacts contain the fixes, and the maintainer authorizes publication. [Release procedure](https://github.com/marius-bughiu/dotnet/blob/release/8.0.1xx/.github/fork-release/README.md)
