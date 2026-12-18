# Signing and notarizing HomePod Hospital

`scripts/build-app.sh` signs ad-hoc unless told otherwise. That suits the Mac it was built on and
nothing else: another Mac refuses the download until the user overrides Gatekeeper, and every rebuild
looks like a different app to macOS, so its permission prompts (local network, notifications) come back.

With a paid Apple Developer membership there are two better levels:

| | command | what you get |
|---|---|---|
| signed | `SIGN_ID=auto ./scripts/build-app.sh` | Your Developer ID on the app. Permissions stick across rebuilds. Other Macs still warn about a downloaded copy. |
| signed and notarized | `SIGN_ID=auto NOTARY_PROFILE=homepod-hospital ./scripts/build-app.sh` | The above, checked by Apple and with the ticket stapled on. Opens on any Mac without a warning. This is the one to hand out. |

`scripts/sign-app.sh "dist/HomePod Hospital.app"` with the same variables does only the signing and
notarizing, on an app that is already built.

## One-time set-up

1. **The certificate.** Make it on the developer website, not in Xcode. (Xcode's own route, Settings >
   Accounts > Manage Certificates > + > Developer ID Application, fails on current Xcode with "This
   operation can only be performed by the Account Holder" for an account holder whom Xcode lists as
   "Admin". Seen here on 2026-12-16; others report the same, and Apple's own advice is to manage
   Developer ID certificates on the website anyway.)

   1. Open **Keychain Access** (Spotlight finds it). Menu Keychain Access > Certificate Assistant >
      **Request a Certificate From a Certificate Authority...** Your email, your name, leave "CA Email"
      empty, choose **Saved to disk**. This makes the private key in your login keychain and a
      `.certSigningRequest` file.
   2. developer.apple.com/account > Certificates, IDs & Profiles > Certificates > **+** >
      **Developer ID Application** (under Software) > Continue. Take the newer "G2 Sub-CA" choice if it
      asks. Upload the request file, then download the `.cer`.
   3. Double-click the `.cer`. It joins its key in the login keychain.

   Do this on the Mac that will sign: the private key exists only in that Mac's keychain. Apple allows
   five of these certificates per team, so do not make spares; back the key up instead (Keychain Access >
   My Certificates > export as .p12, kept somewhere safe).

   Check: `security find-identity -v -p codesigning` lists a line starting
   `Developer ID Application: <your name> (<TEAM ID>)`. The ten characters in brackets are your Team ID.
   If the website does not offer Developer ID Application either, the membership itself is not fully
   active yet (or an agreement is waiting to be accepted): that is one for Apple Developer Support.

   "Apple Development" and "Apple Distribution" certificates are other things (running on your own
   devices, and the App Store). The notary accepts only Developer ID.

2. **An app-specific password**, for the notary. account.apple.com > Sign-In and Security >
   App-Specific Passwords > make one, call it "notarytool". It is not your Apple Account password, and
   it can be revoked there at any time.

3. **Store it in the keychain** under a name the build can use:

       xcrun notarytool store-credentials "homepod-hospital" --apple-id "<your Apple Account email>" --team-id "<TEAM ID>"

   It asks for the app-specific password and checks it with Apple. Nothing about it goes into this
   repository: the build only ever sees the name `homepod-hospital`.

The first `codesign` asks whether it may use the new key in your keychain. "Always Allow" stops it
asking again for every file it signs.

## What the build does with them

- Signs every library in `Contents/Frameworks` and every tool in `Contents/Resources/bin`, then the app,
  each with the hardened runtime and Apple's timestamp. No entitlements are needed: the app is not
  sandboxed, and the bundled tools load only libraries signed by the same team.
- With `NOTARY_PROFILE`: checks first that every Mach-O file in the bundle is signed that way (the notary
  refuses the whole app for one that is not, and finding out locally takes seconds), zips the app,
  submits it and waits, staples the ticket to the app, asks Gatekeeper (`spctl`) for its verdict, and only
  then makes `dist/HomePod-Hospital-<version>.zip`. If the notary refuses, its report is printed.

## The SSH-ramdisk overlay is not in a notarized app

An assembled `scripts/ssh-ramdisk-overlay` holds over a hundred programs that run on the HomePod
(dropbear and friends). They are other people's, they are not Mac code, and signing them with a Mac
certificate would change what the pod is given. Apple's notary reads every Mach-O file in a bundle and
wants each one signed with the Developer ID, so an app with those inside cannot be notarized.

So `NOTARY_PROFILE` switches `BUNDLE_SSH_OVERLAY` to `scripts`: the app carries the `hpdiag-*` scripts
and the README, which is also all that a build from the public repository has. To build SSH ramdisks
with a notarized app, put the full overlay where the app looks next:

    ./scripts/install-ssh-overlay.sh        # copies it to Application Support/HomePod Hospital/ssh-ramdisk-overlay

The app builds from whichever overlay has dropbear in it (its own first, then that folder) and always
reads the `hpdiag-*` scripts from its own copy.

`BUNDLE_SSH_OVERLAY=1` forces the full overlay in (the pre-upload check will then stop the notarizing),
`BUNDLE_SSH_OVERLAY=0` leaves it out altogether.

## Things to know before the first notarized release

- **Permissions are asked once more.** macOS ties its approvals to the signature. Going from ad-hoc to
  your Developer ID is a new identity; after that they stay put.
- **The notary is a malware scan, not a review.** Whether it has an opinion on the exploit tools in
  `Contents/Resources/bin` (gaster) is not something this repository can know in advance. If it refuses
  them, `BUNDLE_TOOLS=0` builds an app without tools inside; users then install them from the Setup page.
- **Your name is on it.** A Developer ID signature carries your name and Team ID, and Apple can revoke
  a Developer ID certificate. Worth deciding with open eyes for an app that carries a boot ROM exploit.

## Checked, and not

`sign-app.sh` was run on Linux against stand-ins for `codesign`, `security`, `notarytool`, `stapler` and
`spctl`: ad-hoc, no certificate, signed only, a refused and an accepted notarization, a bundle with
pod-side programs in it, the wrong kind of certificate. It has **not** been run with a real certificate
or against Apple's notary. The first real run is the test; paste what it prints if it stops.
