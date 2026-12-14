# winget

BotBar isn't in winget yet. This folder has what's needed to submit it, but nothing here sends anything anywhere.

- `New-WingetManifest.ps1` writes the three manifest files for one release, in the folder layout the [winget-pkgs](https://github.com/microsoft/winget-pkgs) repository uses.
- `manifests/n/Nvnx/BotBar/1.2.0/` holds the manifests for the next release. Its `InstallerSha256` is a placeholder (all zeros) until the release workflow has built that version's `BotBar-Setup.exe`. Submit the copy the workflow keeps (below), which has the real checksum, or paste the checksum from the release's `SHA256SUMS.txt` into `Nvnx.BotBar.installer.yaml`.
- The release workflow writes the manifests for every new release and keeps them as a download on the workflow run, named `winget-manifests-v<version>`.

## Before the first submission

- **License.** The manifests say `Proprietary` because the repository has no license file. If you add one, change `License:` in `New-WingetManifest.ps1` (and add `LicenseUrl:`).
- **Check them:** `winget validate --manifest winget\manifests\n\Nvnx\BotBar\<version>`

## Submitting a release (by hand)

1. Fork `microsoft/winget-pkgs`.
2. Copy `n\Nvnx\BotBar\<version>\` into the fork's `manifests\` folder.
3. Open a pull request. Microsoft's checks install BotBar in a sandbox before a moderator merges it.

Later versions can also be sent with Microsoft's `wingetcreate update Nvnx.BotBar --version <version> --urls <BotBar-Setup.exe URL> --submit`, which needs a GitHub token.
