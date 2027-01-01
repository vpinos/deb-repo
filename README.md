# vpinos-repo

Signed apt repository for VPINOS packages (`vpinball`, `vpinfe`, `vpxconfig`, `wivrn`, `vpxtool`, `pinscape-cross`, `pinone-config-tool`, `vpx-ssf-test-table`, `vpx-dof-test-table`). Packages are
built in [`vpinos/deb-package-builder`](https://github.com/vpinos/deb-package-builder);
this repo publishes them as a flat apt repository hosted on a single, fixed
GitHub Release (tag `apt`).

## Install

Requirements: a 64-bit x86 or arm64 Debian system, trixie (13) or newer, and
`curl` (`sudo apt install curl ca-certificates`).

1. Add the signing key and the repository:

   ```bash
   sudo install -d -m 0755 /etc/apt/keyrings
   sudo curl -fsSL -o /etc/apt/keyrings/vpinos.asc \
     https://github.com/vpinos/deb-repo/releases/download/apt/vpinos.asc
   echo "deb [signed-by=/etc/apt/keyrings/vpinos.asc] https://github.com/vpinos/deb-repo/releases/download/apt ./" \
     | sudo tee /etc/apt/sources.list.d/vpinos.list
   ```

2. Install:

   ```bash
   sudo apt update
   sudo apt install vpinball vpinfe vpxconfig wivrn vpxtool
   ```

Updates arrive through the normal `sudo apt update && sudo apt upgrade`.

To check the key you just added, its fingerprint should be
`4748 FE25 6E97 C275 8922  A4AB D8CC DDBD 8DA1 D4FE`:

```bash
gpg --show-keys --fingerprint /etc/apt/keyrings/vpinos.asc
```

To remove the repository:

```bash
sudo apt remove vpinball vpinfe vpxconfig wivrn vpxtool   # optional
sudo rm /etc/apt/sources.list.d/vpinos.list /etc/apt/keyrings/vpinos.asc
sudo apt update
```

## How it works

The `apt` release holds everything under one base URL: the `.deb` files plus
`Packages`, `Packages.gz`, `Release`, `InRelease`, `Release.gpg` and the public
key `vpinos.asc`. It is a "flat" repository (the trailing `./` in the source
line), so there is no `dists/` or `pool/` tree. Do not download assets by hand.

## Maintainer: one-time setup

```bash
# 1. Create the GitHub repo and push this project
gh repo create vpinos/deb-repo --public --source=. --push

# 2. Create the signing key (prompts for a passphrase) and export the public key
scripts/generate-key.sh
git add keys/vpinos.asc && git commit -m "add public signing key" && git push

# 3. Store the private key (and passphrase, if you set one) as Actions secrets
gpg --armor --export-secret-keys <fingerprint> \
  | gh secret set VPINOS_GPG_PRIVATE_KEY -R vpinos/deb-repo
gh secret set VPINOS_GPG_PASSPHRASE -R vpinos/deb-repo
```

Secrets are encrypted by GitHub and are never shown again after being set. Also
keep an offline backup of the private key; losing it means every user has to
re-trust a new key. The workflow refuses to run if the secret key does not match
the committed `keys/vpinos.asc`.

## Maintainer: publish an update

Run after a new release in one of the two build repos:

| `source_repo` | Builds |
|---|---|
| `vpinos/deb-package-builder` (default) | Upstream software: `vpinball`, `vpinfe`, `vpxconfig`, `wivrn`, `xrizer`, `vpx-editor`, `vpxtool`, `pinscape-cross`, `pinone-config-tool`, `vpx-ssf-test-table`, `vpx-dof-test-table` |
| `vpinos/vpinos-packages` | VPinOS's own packages: `vpinos-core` (tags `core-vX.Y.Z`); `vpinos-platform`, `vpinos-kernel`, `vpinos-nvidia-modules-<kernel>`, `vpinos-nvidia-legacy` and `vpinos-nvidia-legacy-modules-<kernel>` (tags `platform-vX.Y.Z`, all seven debs in one release) |

**This workflow only publishes; it doesn't build anything.** The `.deb` files
must already be attached to a GitHub release in the build repo. In
`vpinos-packages`, pushing a `core-v…` or `platform-v…` tag runs its **Release
package** workflow, which builds them. Wait for that run to go green first.

In the GitHub UI:

1. **Actions > Update apt repository > Run workflow**.
2. **Build repo to publish from**: pick the repo the release is in. It
   defaults to `vpinos/deb-package-builder`, so for VPinOS's own packages
   change it to `vpinos/vpinos-packages` **every time**.
3. **Release tag**: type the exact tag (for example `platform-v1.0.1` or
   `core-v1.1.2`). Blank means "the newest release in that repo", which is
   the wrong one as soon as a core and a platform release are mixed.
4. Leave **dry run** off and run it.
5. Check the run log: `SOURCE_REPO:` shows the repo you meant,
   `Downloading <tag> release from <repo>...`, and one `<file>.deb: OK` line
   per package.

Or from the command line:

```bash
gh workflow run update-repo.yml -R vpinos/deb-repo                 # latest deb-package-builder release
gh workflow run update-repo.yml -R vpinos/deb-repo -f source_release_tag=vpinos-debs-42
gh workflow run update-repo.yml -R vpinos/deb-repo \
  -f source_repo=vpinos/vpinos-packages -f source_release_tag=core-v1.1.2
gh workflow run update-repo.yml -R vpinos/deb-repo \
  -f source_repo=vpinos/vpinos-packages -f source_release_tag=platform-v1.0.1
gh workflow run update-repo.yml -R vpinos/deb-repo -f dry_run=true # build and sign only
```

Each run publishes one release of one build repo.

The workflow (which runs `scripts/update-repo.sh`):

1. downloads the current `.deb` files from the `apt` release,
2. downloads the `.deb` files from the build release and verifies each against
   its `.sha256` sidecar,
3. keeps only the newest version of each package/architecture,
4. generates and signs the metadata,
5. uploads new debs, then the metadata, then deletes superseded debs.

Packages already in the repo are kept, so a build release that only contains
one package updates just that package. A package only upgrades for users if its
version is higher than the previous one.

Packages from the other build repo are kept, too: publishing `vpinos-core` never
drops `vpinball`, and the reverse.

Both build repos must be public (or the workflow needs a token that can read them).

### Test builds

**Publish test build** (`publish-test.yml`, `scripts/publish-test.sh`) adds or
removes an entry in VPinOS's Test Builds menu. Tests live in their own
release, `tests`: the `.deb` files and `tests.json.asc`, a list signed with
the same key. It isn't an apt source, so the `apt` release is never touched
and a test can be removed at any time.

```bash
gh workflow run publish-test.yml -R vpinos/deb-repo -f action=publish -f test=test-<id>-<build>
gh workflow run publish-test.yml -R vpinos/deb-repo -f action=remove -f test=<id>
```

### Beta channel (retired)

Until VPinFE 3.0.0 (2026-12-14) a second release, `apt-beta`, held VPinFE 3.0
betas for cabinets that joined from the VPinOS menu. It's retired: the
workflow can no longer publish to it, and vpinos-core 1.1.47 removes its
source (`/etc/apt/sources.list.d/vpinos-beta.list`) from every cabinet.

**Don't delete the `apt-beta` release yet.** A cabinet that still has the
source fails `apt-get update` once the release is gone, and Update VPinOS
stops there, so it could never install the vpinos-core that removes the
source. Delete it only once every cabinet has had time to update.

The stable channel still refuses pre-release versions (`~alpha`, `~beta`,
`~rc`, `~pre`, `~dev`).

### Running locally instead

```bash
export VPINOS_GPG_KEY=<fingerprint>
scripts/update-repo.sh [release-tag]
DRY_RUN=1 scripts/update-repo.sh    # build and sign only; result is in .work/
```

## Layout

| Path | Purpose |
| --- | --- |
| `scripts/generate-key.sh` | one-time signing key creation and public key export |
| `.github/workflows/update-repo.yml` | manually triggered publish workflow |
| `scripts/update-repo.sh` | pull from the build repo, merge, and publish |
| `.github/workflows/publish-test.yml`, `scripts/publish-test.sh` | add or remove a test build |
| `scripts/build-repo.sh` | prune old versions and generate signed metadata |
| `keys/vpinos.asc` | public signing key (also published as a release asset) |
