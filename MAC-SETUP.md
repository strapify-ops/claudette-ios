# Mac setup for TestFlight builds (no GitHub)

For the owner's MacBook. After this, one command builds, signs and uploads the app.
No secret is in this repo: the certificate, profile and API key are copied from the Windows PC folder
`C:\Users\S\picklescore-signing` (and the API key from `C:\Users\S\Downloads`).

## 1. Install the tools (about 30 to 60 minutes, mostly Xcode downloading)

1. Install **Xcode** from the Mac App Store. Open it once, accept the licence and let it install the
   iOS platform. Use the newest Xcode: the iPhone Duo only gets a native layout from the newest SDK.
2. In Terminal: `xcode-select --install` (skip if it says it is already installed), then accept
   Xcode's licence for command-line builds: `sudo xcodebuild -license accept`
3. Install Homebrew from https://brew.sh, then: `brew install xcodegen gh`
4. Sign in to GitHub: `gh auth login` (account strapify-ops), then
   `gh repo clone strapify-ops/claudette-ios ~/claudette-ios`

## 2. Copy four files from the Windows PC (AirDrop is not possible from Windows; use a USB stick or OneDrive)

| File on the PC | What it is |
|---|---|
| `picklescore-signing\dist.p12` | the Apple Distribution certificate and its private key |
| `picklescore-signing\p12.pass` | the password for that file (text) |
| `picklescore-signing\claudette.mobileprovision` | the "Claudette App Store" profile |
| `picklescore-signing\claudette-widget.mobileprovision` | the "Claudette Widget App Store" profile (goes in the same folder) |
| `Downloads\AuthKey_D4LBD4NHHU.p8` | the App Store Connect API key |

Delete the copies from the USB stick or OneDrive afterwards.

## 3. Install them on the Mac

0. Install Apple's intermediate certificate first: download **Worldwide Developer Relations - G3**
   (`AppleWWDRCAG3.cer`) from https://www.apple.com/certificateauthority/ and double-click it.
   Without it the distribution certificate does not count as valid and signing fails.
1. Double-click `dist.p12`, choose the **login** keychain, and enter the password from `p12.pass`.
   Check: Keychain Access, My Certificates, shows "Apple Distribution: Strapify Australia pty ltd"
   with a private key under it.
2. Profile: `mkdir -p ~/Library/MobileDevice/Provisioning\ Profiles && cp claudette.mobileprovision ~/Library/MobileDevice/Provisioning\ Profiles/`
3. API key: `mkdir -p ~/.appstoreconnect/private_keys && cp AuthKey_D4LBD4NHHU.p8 ~/.appstoreconnect/private_keys/ && chmod 600 ~/.appstoreconnect/private_keys/*.p8`
4. Settings file (these three values are identifiers, not secrets):

```
cat > ~/.codebypass-signing <<'END'
APPLE_TEAM_ID=6JGS69NZ47
ASC_KEY_ID=D4LBD4NHHU
ASC_ISSUER_ID=11f4b94e-af49-4a66-8296-699ad659c534
END
```

## 4. Build and upload

```
cd ~/claudette-ios && git pull && scripts/testflight-local.sh
```

The first run may ask to let `codesign` use the key: choose **Always Allow**.
Build numbers start at 100 locally (GitHub reached 25) and count up by themselves
(build 100 = 1.17.0 and 101 = 1.18.0, both on 4 Dec 2026).
The build appears in TestFlight for the "Owner" group after Apple processes it.

## 5. Running it on the phone or simulator from Xcode (optional, for debugging)

`xcodegen generate && open Claudette.xcodeproj`, pick a simulator and press Run. For a real iPhone,
set Signing to Automatic with team Strapify Australia in the target's Signing tab (do not commit that).

## 6. Later: Xcode Cloud (optional)

With the project open: Product, Xcode Cloud, Create Workflow. Archive, TestFlight (internal), start on
a `v*` tag or by hand. `ci_scripts/ci_post_clone.sh` already installs XcodeGen and generates the
project. Once that works, the GitHub workflows `build.yml` and `testflight.yml` can be deleted.

## If something fails

- "No signing certificate Apple Distribution found": step 3.1 did not land in the login keychain,
  or the WWDR G3 certificate from step 3.0 is missing (`security find-identity -v -p codesigning`
  should list the Apple Distribution identity as valid).
- "No profiles for au.com.strapify.claudette": step 3.2; the file must be in that exact folder.
- "Authentication credentials are missing or invalid": the `.p8` file name or the ids in step 3.4.
- "bundle version must be higher": run `scripts/testflight-local.sh <a higher number>`.
- The profile expires 21 Nov 2027; the certificate on the same date.
