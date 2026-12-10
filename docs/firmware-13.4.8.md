# Building and checking audioOS 13.4.8 (17M61)

Three things the Firmware tab does for the oldest build Apple still signs,
and two guards that came out of the same week of research. Backlog items 4,
13 and 17 of `feature-backlog-2026-11-27.md`.

## 1. Why 13.4.8 has its own recipe

13.4.8 (17M61) is the last build with the iBoot-5540 boot loaders and the
build every R27–R50 finding in the research log describes. Apple still signs
it (24 November 2026). tihmstar's `makeipsw.sh` cannot build it, for five
reasons each checked against the real files on 2026-11-25:

1. `payloadv2/payload.NNN` are pbzx record streams, not AppleArchive, so
   `yaa extract` cannot read them; there is no `payload_chunks.txt` and no
   `fixup.manifest`.
2. `data_payload` is not empty (the `/private/var` skeleton, 75 entries);
   makeipsw.sh stops with "not supported".
3. Four manifest keys that did not exist in 2020 (`Ap,ProductType`,
   `Ap,Target`, `Ap,TargetType`, `Ap,SystemVolumeCanonicalMetadata`); 13.x
   has no mtree either.
4. The 17M61 iBSS/iBEC are encrypted and the shared `firmware_keys.zip` has
   no 17M61 entry.
5. The donor's erase identity carries two Info keys (`OSVarContentSize`,
   `MobileDeviceMinVersion`) the OTA manifest lacks.

`makeipsw13.sh` + `ota_payload_extract.py` address all five, and one more
thing found by running it: the 2020 `asr` on the donor ramdisk checks
`--expectedhash` (Apple's OS image SHA-1) with a `memcmp` and fails the
restore at 98 % ("Image failed signature verification"). The script NOPs the
branch at `0x10002469c` (file offset `0x2469c`, bytes `20110035`) after
checking those four bytes are there, and re-signs with ldid. With that, the
restore completed on the bench pod on 2026-11-25 16:17, the pod was set up
in the Home app and reset from there, and the installed OS is Apple's
signed 13.4.8 chain with Apple's files.

**Status: experimental; first verified restore 2026-11-25, one pod.** The
README's "not verified" list is shown in the build sheet (`IPSWBuilder13.notVerified`).

## 2. What is in the repo and what is not

| file | where | why |
|---|---|---|
| `makeipsw13.sh` | `tools/makeipsw13/` (bundled as `Resources/makeipsw13/`) | the user's own script; one addition, `PREPATCHED_ASR` |
| `ota_payload_extract.py` | `tools/makeipsw13/` | the user's own extractor, verbatim |
| `firmware_keys_17M61.zip` | **private**, a folder on the Mac | IV/key pairs the pod produced on 2026-11-23 (`gaster decrypt_kbag`); never in the repo |
| `asr-13.4.8` | **private, optional** | the donor's asr with the hash compare already NOPed; when absent the script patches asr itself |

The app looks for the private folder in this order (`MakeIPSW13Recipe.defaultSearchPaths`,
same pattern as the DIAGS boot files):

    the folder chosen with "Choose folder…" (UserDefaults makeipsw13Folder)
    ~/homepod/multipod/makeipsw13
    ~/makeipsw13
    ~/Library/Application Support/HomePod Hospital/makeipsw13

The first folder that has `firmware_keys_17M61.zip` is the recipe folder.
The two scripts are taken from it when it has them, else from the app
bundle. Without the keys the build refuses with the missing names and the
folders searched ("Missing: firmware_keys_17M61.zip — looked in …"). The
keys zip must also have a `…/17M61` entry (`firmware/AudioAccessory1,1/0x7000/17M61`),
or ra1nsn0w produces no patched loaders ("wrong keys?").

## 3. The build, step by step (`IPSWBuilder13`)

Same stages, updates and work folder as `IPSWBuilder`, so the build sheet
is the same; only the titles change (`IPSWBuilder13.stageTitle`).

1. **Checks.** Builder tools (ra1nsn0w, img4tool, tsschecker, binrider,
   ldid), `/usr/bin/python3` (the extractor runs under sudo from the
   script), 25 GB free, a donor on ipsw.me, the recipe folder, the keys
   entry for 17M61. Cheap identity checks on the ipsw.me entries before any
   download: the OTA must be `AudioAccessory1,1`, the donor `AppleTV5,3`
   with the same build id.
2. **Stage the recipe.** Both scripts are copied into the work folder (no
   spaces in the path; the script finds the extractor next to itself).
3. **OTA.** The full 17M61 OTA from ipsw.me's list (1,634,140,137 bytes,
   Apple's CDN, resumable). Then `DonorGuard.requireOTA`: a b238aap
   identity and build 17M61, or it stops.
4. **Donor.** The script reads exactly two entries from the donor
   (`BuildManifest.plist` and the "Customer Erase Install (IPSW)" restore
   ramdisk), so the same mini-donor as the 18.x build is enough: ~100 MB by
   HTTP range reads instead of the 2.3 GB IPSW. `DonorGuard.requireDonor`
   runs on the manifest BEFORE the ramdisk is fetched: j42dap / AppleTV5,3,
   chip 0x7000, build 17M61, an erase identity with a ramdisk path.
5. **Build.** `run-build13.sh` through osascript's administrator prompt,
   like the 18.x build: `makeipsw13.sh <ota> <donor> <out> <keys>` with
   `PREPATCHED_ASR` exported when the folder has `asr-13.4.8`. The log is
   followed into the sheet; `BuildLogProgress`'s checkpoints are the same
   strings the 13 script prints.
6. The result moves into the Firmware folder; the app layer adds it to the
   library (`origin: .built`) and selects it.

What makeipsw13 does to the boot loaders: ra1nsn0w patches iBSS and iBEC
(signature check, `rd=md0 … -restore` boot-args, kernel code-signing patch)
and `img4tool -e -p` re-packs them **unencrypted**; LLB, iBoot, DeviceTree,
SEP and the trust cache stay Apple's. So the Firmware tab's check on a
17M61 build reads: verdict "Custom build — Apple's own parts verified",
boot loaders **"patched DFU stages (ra1nsn0w)"** — the iBEC prints
"Entering ra1nsn0w mode", and the manifest's iBSS/iBEC digests are LLB's /
iBoot's with the type rewritten, so the genuine ones are recoverable from
the flash stages in the same archive.

## 4. The donor trap (`DonorGuard`)

`AppleTV5,3_13.4.8_17M61_Restore.ipsw` is **j42dap — the Apple TV HD**, not
b238aap. Same build number, same A8, Apple's own file: every digest in it
verifies. On 2026-11-26 03:50 it was nearly analysed as the pod's firmware.
The same bytes are right in one place and wrong in two:

| slot | wants | check |
|---|---|---|
| donor (recipe) | j42dap / AppleTV5,3, chip 0x7000, build 17M61, an erase ramdisk | `DonorGuard.requireDonor` |
| OTA (recipe) | b238aap identity, AudioAccessory1,1, build 17M61 | `DonorGuard.requireOTA` |
| firmware library / Firmware tab | b238aap | `FirmwareVerdict.wrongDevice` from `FirmwareVerifier.verify`; `IPSWInspector` already refuses the import by `SupportedProductTypes` |

`FirmwareVerdict.wrongDevice` is a new case (added last; the enum is stored
in saved reports, nothing renamed). It is never safe to send. The Firmware
tab shows: "This is Apple TV HD (AppleTV5,3, j42dap) firmware, not HomePod
firmware. Its digests may all match — it is Apple's own file — but it is not
HomePod firmware … (It is the right DONOR for the 13.4.8 build recipe, which
only borrows its restore ramdisk.)"

A note on names: the research log calls the donor "j42d = Apple TV 4K". j42d
is the Apple TV HD (AppleTV5,3, A8); the Apple TV 4K is j105a (AppleTV6,2,
A10X). The app uses the A8 board table (`A8Board.products`), which is right.

## 5. IPSW provenance (`FirmwareProvenance`)

On 2026-11-24 the bench 18.3 and 26.0.1 IPSWs turned out to carry
ra1nsn0w-patched iBSS/iBEC after a day of work built on them as "stock".
Nothing about the files gave it away; only Apple's per-object `Digest` did.
Two facts from the correction make the check:

* a ra1nsn0w-patched stage prints `Entering ra1nsn0w mode` where Apple's
  prints `Entering recovery mode` (same length, patched in place);
* the genuine iBSS **is** the genuine LLB with `illb` → `ibss`, and iBEC is
  iBoot with `ibot` → `ibec`: four SHA-1 matches on 22K557 and 23J362,
  "exactly as in 5540".

`FirmwareVerifier.verify` now always checks iBSS, iBEC, LLB and iBoot
whatever object list it is given, keeps the DFU-stage bytes, and
`FirmwareProvenance.annotate` fills two optional fields on each DFU-stage
check: `patchSignature` ("ra1nsn0w" when the banner is in the payload) and
`genuineTwin` ("LLB"/"iBoot" when that flash stage, with its 4CC rewritten
to the DFU stage's type via `IM4P.digest(in:payloadType:)`, hashes to the
manifest's digest for the DFU stage — proof the manifest is Apple's and the
file is a replacement). `FirmwareProvenance.assess` then gives one of:

| label | meaning |
|---|---|
| `stock` | iBSS, iBEC, LLB and iBoot all match Apple's digests |
| `patched DFU stages (ra1nsn0w)` | LLB/iBoot Apple's; iBSS/iBEC replaced, with the banner or the twin proof — every makeipsw / makeipsw13 build |
| `modified` | something Apple ships doesn't match and nothing explains it |
| `wrong device` | Apple's file for another board (see §4) |
| `not fully checked` | a stage was missing, too large or had no digest |

The label is stored in `FirmwareVerification.provenance` (optional, so
reports saved before it still decode) and appended to `summary` as one
sentence ("Boot loaders: patched DFU stages (ra1nsn0w) — iBEC prints
"Entering ra1nsn0w mode"; the manifest's digest for it is iBoot's with the
type rewritten, so the genuine one is recoverable from iBoot …"). This is a
label, not a gate: the gate is still the digest verdict, and a makeipsw
build is a custom build on purpose.

## 6. Soft-demoted pods and the banner's CPFM (`DFUBannerReport`)

Two facts from R "15:47" (2026-11-25):

* **CPFM 02 is a soft demotion.** On T7000 the ROM's own routine at
  `0x10000a030` clears bit 0 (production); bit 1 (secure) is hardware
  write-protected; the register reloads from fuses on a power cycle. It
  gains nothing (the accept-unverified gate tests secure mode first) and
  breaks two things: Apple-signed images are REJECTED (expected EPRO is
  derived from the production bit, job 453), and the AES engine's GID key
  changes, so `gaster decrypt` returns wrong, plausible bytes with no error.
  `ChipProductionMode.isSoftDemoted`, `DFUBannerReport.isSoftDemoted`, and
  `decryptGuard`: "Do not run gaster decrypt on this pod: a soft-demoted
  CPFM decrypts with the wrong GID keys and reports no error." The CPFM row
  turns red and the headline says "SOFT-DEMOTED (CPFM 02) — do not decrypt".
* **The banner's CPFM is from enumeration.** The USB serial string is built
  once, when the pod enumerates; a demotion done afterwards through the
  pwned ROM changes the register and not the string. `cpfmIsFromEnumeration`
  is always true for a report built from `IBootSerial`, and every CPFM row
  carries "CPFM in this banner was built when the pod enumerated; read the
  register when it matters."

The one place the app runs `gaster decrypt` is `ReleaseIBootBuilder`
(Nicotine's release boot loaders, `AppModelNicotine.prepareNicotineReleaseIBoot`);
INTEGRATION.md says where the guard goes.

## 7. After a 17M61 restore

If the pod is for research: **do not complete setup and keep it off Wi-Fi**.
A 13.4.8 pod with network self-updated to 24K157 in 17 minutes (R47.0,
R51.0; 2026-11-27 00:54–01:11). The sentence is `IPSWBuilder13.researchNote`,
shown in the build sheet when a 17M61 build finishes and in the
build-finished notification; the restore-finished card gets it through
INTEGRATION.md.
