# Releasing

`make release` (`Scripts/release`) builds, signs, notarises and publishes `FlyHigh.dmg` as a GitHub
release of TurtleByte-IN/flyhigh. `make release ARGS=--no-publish` does everything but publish and
leaves the image and its SHA-256 in `.build/dist/`.

## Before a release

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`. The app and the helper
   take their versions from there, and the script checks the built bundles against them.
2. Write the notes in `docs/releases/v<version>.md`. The tag is `v<MARKETING_VERSION>`.
3. Try the image in the virtual Mac ([vm-checks.md](vm-checks.md)):

   ```sh
   make release ARGS=--no-publish
   FLYHIGH_RELEASE_DMG=$PWD/.build/dist/FlyHigh.dmg make vm-test ARGS=release-download
   ```

4. Merge, then run `make release` from a clean checkout at `origin/main`. The script refuses any
   other checkout, and a version that already has a tag.

After publishing, `make vm-test ARGS=release-download` checks the newest release as people
download it.

## What it needs

- A "Developer ID Application" identity in the keychain.
- `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_P8`, an App Store Connect API key. `make release`
  reads them from Doppler, project `flyhigh`, config `prd`, whose values are references to project
  `gommit`, config `prd`. `notarytool` reads a key only from a file, so the script writes it to a
  private temporary folder and removes it when it ends.

## What it does

- Xcode's own build signs without a secure timestamp and adds `get-task-allow`, and notarisation
  refuses both. So the script signs the helper and then the app again, with a timestamp and the
  hardened runtime, the app with `App/FlyHigh.entitlements` alone.
- The app is notarised and stapled, then packed with a link to Applications into a disk image,
  which is signed, notarised and stapled too. A ticket can be stapled to a disk image but not to a
  zip, so the image opens without a warning offline.
- `codesign --verify`, `stapler validate` and `spctl --assess` must pass on what people get before
  anything is published.
- The file name stays `FlyHigh.dmg`, so
  `https://github.com/TurtleByte-IN/flyhigh/releases/latest/download/FlyHigh.dmg` is always the
  newest release. The README and the website link to it.
