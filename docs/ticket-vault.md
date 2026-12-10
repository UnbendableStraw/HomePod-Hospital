# The ticket bank, and checking firmware before it is sent

Two things the app does on its own, both about trust.

## 1. Signing tickets (the bank)

A signing ticket (an IM4M, saved in a `.shsh2` plist) is what makes one
software version valid for one HomePod. Apple's server hands one out only
while it still signs that version, and stops without notice. After that, that
pod — and every pod that has not been banked yet — can never have one again.

**A saved ticket does not expire on the flash boot path.** On the A8 the boot
ROM compares the ticket's `BNCH` against the SHA-1 of the `BNCN` taken from
the image's *own* IM4R, and skips the comparison altogether unless `BNCN` is
present and exactly eight bytes (decision at ROM `0x100007f9c`, fetch
`0x100007fa8`–`0x100007fb4`, length check `0x100007fc4`). The IM4R sits
outside every signature, so a ticket saved today keeps booting that ECID.
Measured on real hardware, 23 November 2026; the full log is in
`multipod/softdfu/FINDINGS-2026-11-23.md`.

**The window is closing.** On 24 November 2026 only audioOS 13.4.8 (17M61)
and 18.3 (22K557) were still signed for `AudioAccessory1,1` / `b238aap`;
18.6 (22M84) and 26.0.1 (23J362) answer TSS status 94. Banking is permanent
but perishable: a pod not banked before Apple stops signing 18.3 loses the
option for good.

### Where it lives

    ~/Library/Application Support/HomePod Hospital/Tickets/     (AppPaths.tickets)
        <ECID>/<version>-<build>.shsh2        one folder per pod, 0700
        <ECID>/<name>.shsh2.suspect           a ticket that failed its check
        Manifests/BuildManifest-<v>-<b>.plist shared by every pod
        ticket-ledger.json                    what Apple said, and when

Deliberately outside any source tree. **A ticket is an Apple-signed blob tied
to one pod's ECID: it never goes into a repository, a gist, a support report
or a screenshot.** The app never puts one in a log line either — only the
folder path.

### What happens by itself

`TicketKeeper.note` is called with every change of the USB device list.
For each production HomePod board (BDID `0x38`) in DFU or recovery, once per
run of the app, `TicketVault.bankTickets` asks for **every currently signed
build** and writes down what came back:

* which builds ipsw.me says are signed (no betas, no deltas), newest first,
* the pinned ones (13.4.8/17M61 — it is the last build with the old boot
  loaders, and the app keeps asking for it even if the list drops it),
* plus every build this Mac already has a cached `BuildManifest`, because a
  manifest is all a ticket needs. That is what lets a pod that turns up late
  still be banked for a build ipsw.me has stopped listing.

It is idempotent: a ticket already on disk is never asked for again and never
overwritten. Turn the whole thing off with
`defaults write <bundle id> saveSigningTickets -bool NO`.

### The ledger

`ticket-ledger.json` holds, per pod and build: the state (`saved`,
`notSigned`, `failed`), Apple's TSS status (0 or 94), when it was saved, when
Apple was last seen signing it, and when it first refused a build it had
signed before. That last date is the interesting one — a build flipping from
signed to 94 means the window has shut, and the app says so in the log and on
the Firmware page rather than letting it pass unnoticed.

### Checking a ticket before trusting it

Every ticket the app saves or finds is parsed (`IM4M.parse`) and has to:

* parse as an IM4M with a MANB body,
* carry this pod's `ECID`,
* have **no `AMNM`** — it is absent from every genuine HomePod ticket we hold,
  and its presence is an anomaly worth stopping over,
* be for an A8 (`CHIP` 0x7000).

A freshly fetched ticket that doesn't parse, or is for another pod, is moved
aside as `.suspect` and asked for again next time. One with `AMNM` is kept but
shouted about, loudly, in the log and on the Firmware page. A ticket that was
already on disk is never deleted or overwritten by the app — if it fails its
check it stops being counted as banked and the reason is shown.

### Tickets read off the pod itself (no server)

The firmware partition (`asp_fw`) holds the installed iBoot as a bare IMG4
whose IM4M **is** the pod's personalised APTicket for the installed build
(R11: 4818 B at 0xa92ee on 17M61; R13 proved ticket + public IPSW rebuilds
the boot files byte for byte). Health → **Back up boot chain** dumps the
partition, reads that IM4M out (`BootChainImage.harvestTicket`) and files it
here as `<ECID>/<version>-<build>-from-nand.im4m` with the provenance
"harvested from NAND (asp_fw) on <date>" in the ledger (`source: nand`). The
Recovery volume's `/boot/boot/apticket.der` ("Recovery Customer Update
Install", carries `anrd`) is filed as `<ECID>/recovery-apticket.der`
(`source: recovery`). Neither needs a TSS request or a signing window: a pod
on 15.x/16.x/17.x gives up a ticket for the build it is on, which Apple would
never issue again. The build is named by comparing the ticket's `DGST`s with
the cached BuildManifests (`Manifests/`), falling back to the iBoot version
string; "unknown build, iBoot-X" means neither matched. A harvested ticket
never counts as "Apple still signs this" in the ledger, and is refused if its
ECID is another pod's. The raw dumps live beside the tickets in
`BootChain/<ECID>/bootchain-<serial>-<date>/` (asp_fw.bin, asp_llb.bin,
paniclog.bin, manifest.json).

## 2. Checking firmware against Apple's manifest

Every object in an IPSW or OTA is listed in `BuildManifest.plist` with a
`Digest`. That digest is **SHA-1 over the complete IM4P element — its tag and
length bytes included**, not over the payload (`IM4P.digest`). Confirmed here
against Apple's own manifests for 17M61, 22K557 and 23J362: every object
matched, byte for byte, and the same value appears as `DGST` in the tickets.

This matters because a patched boot loader is a valid IM4P of exactly the
right size. Two IPSWs that were taken for stock in November 2026 turned out to
hold ra1nsn0w-patched `iBSS` and `iBEC`, and a conclusion was built on them
before anyone noticed. The digest is the only cheap thing that tells them
apart.

So nothing is sent to a pod unchecked:

* `ReleaseIBootBuilder` checks the `iBSS`/`iBEC` it pulls out of Apple's OTA
  against that OTA's manifest before gaster ever sees them. A mismatch throws.
* `RestoreJob` checks every boot object in the chosen `.ipsw` against the
  archive's own manifest before idevicerestore is started. A mismatch fails
  the job with `fw.digest` from the error catalogue.
* The Firmware page shows the verdict per file.

There is never a warn-and-continue: `FirmwareVerifier.require` throws unless
the object is Apple's own, and the message names the object and both digests.

### Two things that are not tampering

* **A makeipsw.sh build.** It replaces `iBSS`, `iBEC`, `OS` (`myrootfs.dmg`),
  `RestoreRamDisk` (`myramdisk.dmg`) and `RestoreKernelCache`
  (`restorekernel.im4p`) while keeping Apple's manifest unchanged, so those
  five never match and never can. They are reported as `patched` and the
  verdict is `customBuild`: everything Apple did ship still has to match, and
  a mismatch anywhere else is `tampered`. The boot loaders of a custom build
  therefore cannot be checked against Apple at all — which is exactly why the
  stock-OTA path above checks them.
* **Two objects sharing one path.** Apple's manifests list
  `Firmware/all_flash/DeviceTree.b238aap.im4p` as both `DeviceTree` and
  `RestoreDeviceTree` with different digests (same for `SEP` and
  `RestoreSEP`), and an archive holds only one of the two files. When the file
  matches the other entry's digest it is reported as `sharedPath`, not as a
  mismatch.

The root filesystem is not hashed: it is gigabytes, and it carries its own
root hash. Anything over `FirmwareVerifier.inMemoryLimit` is reported as
`tooLarge` rather than being read into memory.
