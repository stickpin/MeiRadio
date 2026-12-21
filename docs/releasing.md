# Making a release

1. Set `MARKETING_VERSION` in the Xcode project (Debug and Release), and add a section for the
   version to `CHANGELOG.md`. The section is what the app shows as release notes.
2. Run `scripts/release.sh`. It builds `build/Build/Products/Release/MeiRadio.app` for Apple silicon
   and Intel, and puts the files for the update server in `build/release/<version>/`.
   (`scripts/release.sh --test` only makes `build/test/MeiRadio-<version>-test.zip`, to try the app on
   another Mac.)
3. Upload these to `https://meiapps.s3.eu-central-1.amazonaws.com/meiradio/`, in this order:
   1. `MeiRadio-<version>.zip`
   2. `latest.json`

   Both must be publicly readable. The order matters: once `latest.json` is there, installed copies
   look for the zip. The zip and `latest.json` belong
   together: never replace just one of them.
4. Tag `v<version>`, push it, and create the GitHub release "MeiRadio <version>" with the same zip
   attached. Its notes are the CHANGELOG section.

## What protects updates

Updates are **not signed**. `latest.json` names the app and version, and the size and SHA-256 hash of
the zip. The app only loads both files over HTTPS from the address above, follows no redirect to
another server, and checks the size, hash, bundle identifier, version and code signature of the
download. That catches damaged or mixed-up files, but not a deliberate swap: **write access to the S3
folder is enough to replace the app on every Mac that installs the update.** Keep that access tight.

## Testing updates

Debug builds accept `-updateServer <url>` to test against a local server, and `-ownSearchField YES` to
show the search field of older macOS versions. Release builds ignore both.
