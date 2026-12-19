# Release maintenance

Anthology app versions come from `meson.build`. GitHub Actions runs package and Wayland checks on main. A matching version tag also prepares a draft on GitHub Releases.

The [user guide](https://github.com/anthology-app/desktop/wiki/Home) is maintained in the separate GitHub Wiki repository. Update it directly when behavior changes. Keep Flatpak bundles in CI only.

## Prepare and validate

1. Compare the changes since the previous version tag. For the first GitHub release, review the imported snapshot and subsequent commits. Update the affected guides and [user guide](https://github.com/anthology-app/desktop/wiki/Home) where behavior changed. Keep setup and test commands in [development](development.md), design contracts in the [implementation reference](implementation-plan.md), and packaging procedures in [native packaging](packaging.md). Preserve unrelated local edits.
2. Check the Meson app version against the last published package, including versions distributed before the move to GitHub. When advancing the version, move the previous AppStream entry to the top of [release history](release-history.md), preserving its date and notes. Keep only the current version in `data/com.vysp3r.Anthology.metainfo.xml.in`. For a stable release, use `type="stable"`, check the date and summarize the user-visible changes.
3. Check the library schema in `src/storage/database.vala`. Update `packaging/test-transaction.py` when it changes, and verify migration preserves saved data. Record downgrade limitations in the packaging guide and user guide.
4. Build and run the offline checks from the [development environment](development.md). Enable the UI suite on a desktop to check narrow and wide layouts, light/dark appearance, navigation, and startup. Live provider checks are separate and explicitly opt-in; state which checks actually ran.
5. Check for a newer [yt-dlp nightly](packaging.md#updating-the-reviewed-nightly) before creating or pushing a release.
6. Validate AppStream and desktop metadata. Commit focused, verified changes and push `main`. Wait for its native package workflow to pass, including installed helpers, migration, signed upgrades, tamper rejection, and data-preserving removal.

## Write release notes

Use `What’s Changed` with `Improvements`, `Fixes`, and `Changes` subsections, followed by a closing `Full Changelog` link. Write short bullets about what people can do, what works better, and any action they need to take. Keep Changes focused on defaults, installation availability, and practical compatibility information. Explain compatibility in terms of which app versions people can use and when they need a backup.

Publish notes directly on the corresponding [GitHub release](https://github.com/anthology-app/desktop/releases). Explain meaningful upgrade/downgrade limitations in plain language and retain notices for superseded or unpublished packages. Keep test counts, workflow logs, signatures, schema numbers, protocol versions, helper versions, and other implementation details in pull requests, Actions logs and artifacts, or the relevant developer guide. Do not add a Validation section to release notes.

Keep guides focused on current workflows. Attach test reports and synthetic screenshots to pull requests or retain them as Actions artifacts. Reserve release downloads for files people need to install the app; keep the validated Arch packages, checksums and build inputs together. Do not attach validation reports, debug files, or synthetic screenshots to releases. Keep the curated README and AppStream images in `docs/screenshots/` and update [asset attribution](ATTRIBUTION.md) when the artwork changes. Publish the full notes on GitHub Releases and keep the shorter AppStream summaries in the repository.

When revising historical notes, preserve the release's changes and status. Do not change its tag, installable packages, dates, or release settings. Remove Validation sections and unneeded report or screenshot attachments while retaining installation links, compatibility warnings, and notices for superseded or unpublished packages. Existing Actions records and Git history retain technical evidence; any developer-facing links to archived records should identify an existing commit rather than a file on a moving branch.

## Local checks

The existing configured build can be checked with:

```bash
meson compile -C build
meson test -C build --print-errorlogs
appstreamcli validate --no-net build/data/com.vysp3r.Anthology.metainfo.xml
desktop-file-validate build/data/com.vysp3r.Anthology.desktop
```

For a release source-input check, use a clean checkout of the exact release commit and run `python packaging/prepare.py /tmp/anthology-release-inputs`. Release inputs use committed files; `--worktree` is for development. Do not include credentials, personal library data, or expiring media URLs in artifacts.

## Publish

Create an annotated tag on the verified release commit and push that tag. Substitute the actual version:

```bash
git tag -a vVERSION -m "Release Anthology VERSION"
git push origin vVERSION
```

Wait for the x86_64, ARM64, Wayland and draft jobs to succeed. Check the draft against the tag, download both packages and verify them with `sha256sum --check SHA256SUMS` and review the attached build inputs. Replace generated notes with the user-facing summary, [installation link](https://github.com/anthology-app/desktop/wiki/Installation) and compatibility notices. Publish only after review. For a stable release, confirm that GitHub marks it as Latest so downstream repositories tracking the latest stable release can pick it up. GitHub locks the assets on publication. Never move a published tag to different code.

Never run the root-only CI provisioner on a personal machine.
