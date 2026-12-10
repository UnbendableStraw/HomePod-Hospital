# Ramdisk script rules — enforced by `RamdiskScriptLint`

Every pod-side script the app pushes to the SSH ramdisk (`scripts/ssh-ramdisk-overlay/usr/local/bin/hpdiag-*`,
pushed by `FullDiagnosticsController.pushDiagnosticScripts`) is checked against
these rules first. A script with an **error** is not copied to the pod; the
findings go to the run log. **Warnings** are advice and never block.
`RamdiskScriptLintTests.testEveryOverlayScriptPassesWithNoErrors` lints the
real overlay on every test run, so a new script that breaks a rule fails CI
before it ever reaches a pod.

Each rule cost at least one bench job. The research references are sections of
`multipod/softdfu/FINDINGS-2026-11-23.md` (R-numbers) and runner job logs.
**`runner/out/589.log` is the authority on which tools the ramdisk has** (R56.1,
R56.8); the inventory it printed is `RamdiskScriptLint.presentTools`.

| rule id | severity | what | why |
|---|---|---|---|
| `path-first` | error | The first command line must set PATH: `PATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin:/usr/local/sbin; export PATH` (or `export PATH=…`). Comments and the shebang may precede it. | The ramdisk's default PATH has no `/usr/sbin`, so `nvram`, `ioreg`… vanish. Job 617's whole NVRAM section was void for this (R47.3). |
| `path-usr-sbin` | warning | PATH leaves out `/usr/sbin`. | Same (R47.3). |
| `path-export` | warning | PATH set but not exported on that line or the next. | Child processes keep the default PATH. |
| `absent-tool` | error | A call, in command position, to a tool the ramdisk does not have: `awk tr sort uniq od strings cmp diff df md5 shasum plutil defaults python perl ps touch diskutil gpt base64 readlink basename dirname timeout`. | None of these exist (589.log; `od`/`strings`/`df` each have a "command not found" log line, R56.1). The call fails, and if its output is parsed the result is silently empty. |
| `absent-tool-guarded` | warning | The same, but the line tests for the tool first (`have X`, `command -v X`, `which X`, `-x …/X`). | Correct code (the overlay's `tmo` helper); flagged so it stays visible. |
| `hidden-stderr` | warning | `2>/dev/null` on a command whose word is not in the ramdisk's inventory (nor a builtin, nor a function the script defines). | Absence then looks like a negative result; four research scripts failed silently this way (R56.8). |
| `heredoc` | error | A here-document (`<<`) outside quotes/comments. `<<<` and `$(( x << n ))` are not. | The script arrives on stdin, so the heredoc eats the rest of it, and the read-only root makes the temp file fail anyway (jobs 511, 548; R56.6). Use `printf`. |
| `ioreg-l` | error | `ioreg … -l` (or the overlay's `ior` wrapper) without `-c Class` / `-n name`. | Serialising every driver's properties has twice killed a session (566, 596; R56.3). Only the targeted forms the overlay already uses: `ioreg -r -c Class -l`, `ioreg -r -c Class` (names only), `ioreg -p IODeviceTree -r -d 1 -n node -l`. |
| `ioreg-untargeted` | error | `ioreg` with none of `-r`, `-c`, `-n`, `-p` (a wrapper passing `"$@"` is fine). | Same. |
| `disk1s2` | error | The text `disk1s2` anywhere outside comments/quotes. | The encrypted Data volume; mounting it hangs ssh and costs a runner restart (R11/R55, job 516). |
| `snaputil-r` | error | `snaputil -r`. | Destroyed a System volume (R38.1). |
| `nvram-c` | error | `nvram -c`. | Deletes every NVRAM variable (R56.4). Use `nvram -s name=value` for writes. |
| `dd-unbounded` | error | `dd if=/dev/disk0` or `/dev/rdisk0` (the whole NAND) without `count=`. | A 4 GB read lost the pod (job 567, R56.3). `blockdump.sh` is the model `dd`. |
| `rm-root` | error | `rm -r` of `/`, `/*` or `/$var`. | Obvious. |
| `format` | error | `FORMAT_*`. | Never emitted by this app. |
| `nandinfotool` | error | `NANDInfoTool`. | Off limits in this app. |
| `find-unbounded` | error | `find` without `-maxdepth`. | Unbounded `find` over a volume lost the pod twice (551, 552); `-maxdepth 6 … \| head` ran to completion (571; R56.3). |
| `ls-recursive` | error | `ls -R` / `ls -lR`. | Same class. |
| `write-unmount` | warning | The script writes to a mounted volume (`mount_apfs` without `-o ro`, `mount -uw <volume>` — not `mount -uw /`, the ramdisk's RAM root — or a redirect into `/mnt…`) but its last pod actions are not `sync` then `umount <mnt>` (a trailing `exit` is allowed). A script that does its `sync; umount` inside a function and reports afterwards trips this; read it as advice. | Without the clean unmount APFS discards the whole session's transactions — jobs 595–597 lost everything (R56.0). Nothing fragile after the final umount. |
| `mount-balance` | warning | More mounts than umounts. | Same (R56.0). A bare `mount` (listing) does not count. |

Rules the lint cannot see, still rules:

- **Test a VALUE, not a name**, when checking that a variable or file took
  effect (R57.5): `nvram auto-boot` must print `auto-boot<TAB>false`, and a
  line with the name and an empty value is a failure. `RecoveryControl.nvramValue`
  is the Swift side of that.
- **Never write LLB / Firmware / SysCfg / NVRAM areas** from the ramdisk in
  this app (the only NVRAM write is `auto-boot`, through `RecoveryControl`).
- Mount the System volume read-only unless the feature is a write feature:
  `mkdir -p /mnt1; mount_apfs -o ro /dev/disk1s1 /mnt1`; scratch space is
  `/private/var/tmp` (tmpfs), never `/tmp` (it does not exist).
- Keep ioreg calls to what already works: on the research ramdisk even a
  targeted ioreg has killed a session twice (R56.3).
- The disk4 / panic-log channel is unproven (8 reads, 8 empties; R57.3): never
  design a test whose only observable is the panic log.

## How the checker reads a script

`RamdiskScriptLint.lint(_:name:)` works on a copy of the script in which
comments, single-quoted text and backslash-escaped characters are blanked
(line structure kept; `$( … )` opens a fresh quoting context like the shell
does), tokenises each line, and takes the words in command position: the
start of a line, and after `;`, `|`, `||`, `&&`, `&`, `(`, `$(`, backtick,
`{`, `}`, `then`, `do`, `else`, `elif`, `if`, `while`, `until`, `!`, `exec`,
`time`, `nohup`, `command`. Leading `VAR=value` assignments and redirections
are skipped, `name() {` is a definition (and `name` is then a function, never
a tool), and `pattern)` / `a|b)` of a `case` are not commands. The rules above
apply to those words and their arguments up to the next operator. Deliberately
simple; tuned so the shipped overlay produces no errors and one warning
(`tmo`'s guarded `timeout`).

API: `lint(_:name:) -> [Finding]`, `errors(in:)`, `lintOverlay(at:)` (every
`hpdiag-*` in a directory), `summary(_:)` (one line per finding, as logged).
`Finding` has `rule`, `line` (1-based, 0 = whole script), `text` (the line),
`message`, `severity`.
