# Sign and notarize Slipstream on your Mac

GitHub preview builds use ad-hoc signing. For distribution outside the Mac App Store, use your own Developer ID Application certificate and let Apple notarize the disk image. This requires Apple Developer Program access. A self-signed certificate is for development on your Mac.

## Local development builds

Reusing a local identity can help macOS recognize updates. It cannot guarantee that grants survive every rebuild.

```sh
bash scripts/local-signing.sh
SLIPSTREAM_SIGN_IDENTITY='Slipstream Local Signing' bash scripts/package.sh
```

The first command creates or reuses an identity in your login keychain. The second signs the app, runtimes and DMG with it. Keep the private key on your Mac. This does not sign GitHub downloads or provide Apple verification.

## One-time setup

1. Install Xcode with its command-line tools and CMake. In Xcode, open Settings → Accounts, select your developer team, then Manage Certificates. Create or import a **Developer ID Application** certificate with its private key. Use the same team and bundle identifier across upgrades.
2. In Terminal, find the identity and create a Keychain profile for Apple's notary service.

```sh
security find-identity -v -p codesigning
xcrun notarytool store-credentials "slipstream-notary"
```

Follow the prompts using your Apple Account, team ID and app-specific password, or an App Store Connect API key. Keep the private key and account credentials in Keychain, outside the repository and chat.

## Build a distributable DMG

From the repository root, replace the example identity with the full name from the first command. Run this on each target architecture.

```sh
export SLIPSTREAM_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)'
export SLIPSTREAM_NOTARY_PROFILE='slipstream-notary'
bash scripts/package.sh
```

The script signs the bundled runtimes and app with hardened runtime and secure timestamps. It signs the DMG, submits it to Apple, attaches the ticket, checks Gatekeeper and generates the checksum in `dist/`. Only distribute the final DMG after the command succeeds. If Apple rejects the upload, inspect the report with `xcrun notarytool log SUBMISSION_ID --keychain-profile slipstream-notary`.

Running the script with only the identity signs locally. Use `Developer ID Application: …` for release signing; a local self-signed identity skips secure timestamps and is only for this Mac. Without either variable it builds an ad-hoc preview. Neither mode submits anything to Apple.

## Permissions after upgrading

Quit old copies, install in Applications and launch the installed copy. macOS may request access again when moving from an ad-hoc preview to your signed build. A stable identity helps macOS recognize updates. Microphone, Accessibility and Screen Recording still require user consent.

[Apple’s Developer ID guide](https://developer.apple.com/developer-id/) · [Notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
