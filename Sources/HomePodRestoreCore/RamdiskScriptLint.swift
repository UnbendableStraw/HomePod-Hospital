import Foundation

// MARK: - Ramdisk script lint
//
// The rules every pod-side script has to follow, checked as code instead of
// remembered as comments. Each rule cost at least one bench job before it was
// written down (research log FINDINGS-2026-11-23, R47.3 / R56.8 / R57.9, and
// the backlog's item 14):
//
//   - The ramdisk's default PATH has no /usr/sbin, so a script that does not
//     set PATH first loses `nvram`, `ioreg` and friends (job 617, R47.3).
//   - awk, tr, sort, od, strings, df, … do NOT exist on the SSH ramdisk; the
//     authority is the inventory job 589 printed (R56.1). A call hidden behind
//     `2>/dev/null` fails silently and reads as a negative result (R56.8).
//   - A here-document eats the rest of a script that arrives on stdin, and the
//     read-only root makes the temp file fail anyway (jobs 511 and 548, R56.6).
//   - An unbounded `find`, a multi-megabyte pipe into hexdump/grep, a raw `dd`
//     of the whole NAND and `ioreg -l` have each destroyed a session (R56.3).
//   - disk1s2 (the encrypted Data volume) hangs ssh when mounted; `snaputil -r`
//     destroyed a System volume (R38.1); `nvram -c` deletes every variable
//     (R56.4); FORMAT_* and NANDInfoTool are off limits in this app.
//   - A session that wrote to a mounted volume and did not end with
//     `sync; umount` lost every write (R56.0, jobs 595-597).
//   - A presence check that only looks for a NAME cannot see an emptied
//     variable (R57.5) — that one is a rule for the Swift side, see
//     `RecoveryControl.nvramValue`.
//
// The checker is deliberately simple and conservative: it works line by line
// on a copy of the script with comments and single-quoted strings blanked out,
// finds the words in command position, and applies the rules to those. It is
// tuned so that every `hpdiag-*` script in the overlay passes with no errors
// (`RamdiskScriptLintTests` lints the real overlay); warnings are advice and
// never block a push.

public enum RamdiskScriptLint {

    public enum Severity: String, Sendable, Equatable {
        case error, warning
    }

    /// One thing the lint noticed.
    public struct Finding: Sendable, Equatable, CustomStringConvertible {
        /// Short rule id, e.g. `path-first`, `absent-tool`, `heredoc`.
        public let rule: String
        /// 1-based line number; 0 when the finding is about the whole script.
        public let line: Int
        /// The offending line (trimmed and capped) — empty for whole-script findings.
        public let text: String
        public let message: String
        public let severity: Severity

        public init(rule: String, line: Int, text: String, message: String, severity: Severity) {
            self.rule = rule; self.line = line; self.text = text; self.message = message; self.severity = severity
        }

        public var description: String {
            let place = line > 0 ? "line \(line)" : "script"
            return "\(severity.rawValue) [\(rule)] \(place): \(message)"
        }
    }

    // MARK: Tool inventory (job 589, runner/out/589.log — the authority)

    /// Tools the SSH ramdisk does NOT have (R56.1, backlog item 14). Calling one
    /// is an error; a script must use the shell or the tools below instead.
    public static let absentTools: [String] = [
        "awk", "tr", "sort", "uniq", "od", "strings", "cmp", "diff", "df", "md5", "shasum",
        "plutil", "defaults", "python", "python3", "perl", "ps", "touch", "diskutil", "gpt",
        "base64", "readlink", "basename", "dirname", "timeout",
    ]

    /// Everything job 589 found in /bin, /sbin, /usr/bin, /usr/sbin and the
    /// overlay's /usr/local/bin, plus /usr/libexec/seputil (R "Tested on
    /// hardware tonight"). A `2>/dev/null` on anything NOT in this set hides
    /// the difference between "no" and "no such tool" (R56.8).
    public static let presentTools: Set<String> = [
        // /bin
        "bash", "cat", "chmod", "cp", "date", "dd", "expr", "hostname", "kill", "launchctl", "ln", "ls",
        "mkdir", "mv", "pwd", "rm", "rmdir", "sh", "sleep", "stty", "sync",
        // /sbin
        "apfs_hfs_convert", "fsck", "fsck_apfs", "fsck_hfs", "halt", "launchd", "mount", "mount_apfs",
        "mount_hfs", "mount_tmpfs", "newfs_apfs", "newfs_hfs", "reboot", "umount",
        // /usr/bin
        "TiSerialFlasher", "ampctl", "arch", "binbag", "chflags", "clear", "cut", "du", "false", "file",
        "find", "fs_usage", "grep", "gunzip", "gzip", "head", "hexdump", "hostinfo", "id", "img4", "img4tool",
        "killall", "ldid", "ldid2", "less", "login", "lsmp", "more", "mount_filesystems", "nano", "nohup",
        "nvmefwupdater", "passwd", "peppytool", "plconvert", "printf", "renice", "reset", "rnano", "sc_usage",
        "scp", "screen", "script", "sed", "seq", "sftp", "snaputil", "split", "sqlite3", "stat", "sw_vers",
        "syslog", "tail", "tar", "tee", "time", "true", "tset", "uname", "update_mcdp29xx", "usbcfwflasher",
        "vm_stat", "w", "wc", "what", "which", "xargs", "xxd",
        // /usr/sbin
        "asr", "chown", "hdik", "ioreg", "joreg", "kextstat", "ltop", "mtree", "netstat", "nvram", "sysctl", "syslogd",
        // /usr/local/bin (overlay)
        "dbclient", "dropbear", "dropbearconvert", "dropbearkey", "filemon", "jlutil", "lsdtrip.arm64", "netbottom",
        "procexp", "restored_external", "restored_update", "shaihulud", "ssh", "syscfg_read", "wget",
        // /usr/libexec
        "seputil",
    ]

    /// Shell builtins and reserved words that are never a tool lookup.
    static let builtins: Set<String> = [
        ":", ".", "[", "[[", "]", "]]", "test", "echo", "printf", "read", "set", "unset", "export", "eval", "exec",
        "exit", "return", "shift", "break", "continue", "local", "cd", "command", "type", "true", "false",
        "trap", "wait", "umask", "ulimit", "getopts", "let", "source", "kill", "pwd", "times", "hash",
        "readonly", "alias", "unalias", "declare", "typeset", "builtin", "caller", "dirs", "pushd", "popd",
        "fc", "jobs", "fg", "bg", "disown", "enable", "help", "logout", "mapfile", "readarray", "shopt",
        "suspend", "compgen", "complete",
    ]

    /// After one of these the NEXT word is still a command word.
    static let commandPrefixes: Set<String> = [
        "if", "then", "else", "elif", "do", "while", "until", "!", "exec", "time", "nohup", "command", "{", "}",
    ]

    /// After one of these the rest of the simple command is data, not a command.
    static let dataKeywords: Set<String> = ["for", "in", "case", "esac", "fi", "done", "select", "function"]

    // MARK: Entry points

    /// Lint one script. `name` is only used in messages.
    public static func lint(_ script: String, name: String) -> [Finding] {
        var findings: [Finding] = []
        let rawLines = script.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let masked = mask(script.replacingOccurrences(of: "\r\n", with: "\n")).components(separatedBy: "\n")
        precondition(masked.count == rawLines.count)
        let functions = definedFunctions(masked)

        func add(_ rule: String, _ line: Int, _ message: String, _ severity: Severity) {
            let text = line > 0 && line <= rawLines.count ? String(rawLines[line - 1].trimmingCharacters(in: .whitespaces).prefix(120)) : ""
            findings.append(Finding(rule: rule, line: line, text: text, message: message, severity: severity))
        }

        // Rule 1 (R47.3): the first command line sets PATH.
        var commandLines: [Int] = []
        for (i, m) in masked.enumerated() {
            let t = m.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if i == 0, rawLines[0].hasPrefix("#!") { continue }
            commandLines.append(i)
        }
        if let first = commandLines.first {
            let t = masked[first].trimmingCharacters(in: .whitespaces)
            if t.range(of: #"^(export\s+)?PATH="#, options: .regularExpression) == nil {
                add("path-first", first + 1,
                    "the first command line must set PATH (the ramdisk's default PATH has no /usr/sbin, so nvram and ioreg vanish, R47.3): `PATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin:/usr/local/sbin; export PATH`",
                    .error)
            } else {
                if !t.contains("/usr/sbin") {
                    add("path-usr-sbin", first + 1, "PATH leaves out /usr/sbin, where nvram and ioreg live (R47.3)", .warning)
                }
                if !t.hasPrefix("export"), !t.contains("export PATH") {
                    let next = commandLines.dropFirst().first.map { masked[$0].trimmingCharacters(in: .whitespaces) } ?? ""
                    if next.range(of: #"^export\s+PATH\b"#, options: .regularExpression) == nil {
                        add("path-export", first + 1, "PATH is set but not exported right after it; child processes keep the ramdisk's default PATH", .warning)
                    }
                }
            }
        } else {
            add("path-first", 0, "the script has no command lines at all", .error)
        }

        // Whole-text rules on the masked copy (comments and 'quoted' text ignored).
        for (i, m) in masked.enumerated() {
            let n = i + 1
            if hasHereDoc(m) {
                add("heredoc", n, "here-document: the script arrives on stdin and the ramdisk root is read-only, so `<<` eats the rest of the script (jobs 511/548). Use printf.", .error)
            }
            if m.contains("disk1s2") {
                add("disk1s2", n, "disk1s2 is the encrypted Data volume; mounting it hangs ssh (R11/R55). Never touch it.", .error)
            }
            if m.contains("FORMAT_") {
                add("format", n, "FORMAT_* reformats the NAND; never emitted by this app", .error)
            }
            if m.contains("NANDInfoTool") {
                add("nandinfotool", n, "NANDInfoTool is off limits in this app", .error)
            }
            if m.range(of: #"\bioreg\s+(-\S+\s+)*-l\b"#, options: .regularExpression) != nil,
               m.range(of: #"\bioreg\b[^|;&)]*\s-(c|n)\b"#, options: .regularExpression) == nil,
               !m.contains("$@") {
                add("ioreg-l", n, "`ioreg -l` without `-c Class`/`-n name` serialises the whole registry and has killed sessions (R56.3). Use `ioreg -r -c Class -l`.", .error)
            }
        }

        // Command-word rules.
        var mountCount = 0
        var umountCount = 0
        var writeMode: (line: Int, why: String)? = nil
        var commandsByLine: [(line: Int, commands: [Command])] = []
        for (i, m) in masked.enumerated() {
            let n = i + 1
            let commands = commandsIn(m)
            commandsByLine.append((n, commands))
            for cmd in commands {
                let word = cmd.word
                let base = word.contains("/") ? String(word.split(separator: "/").last ?? "") : word
                if word.contains("$") || word.contains("\"") || base.isEmpty { continue }
                let isFunction = functions.contains(base)

                // Rule 3: absent tools.
                if !isFunction, absentTools.contains(base) {
                    if isGuarded(m, tool: base) {
                        add("absent-tool-guarded", n, "`\(base)` is not on the ramdisk (job 589); this call is guarded by a presence check, so it only ever runs elsewhere", .warning)
                    } else {
                        add("absent-tool", n, "`\(base)` is not on the ramdisk (job 589, R56.1) — the call fails, and if its output is parsed the result is silently empty", .error)
                    }
                }

                // Rule 5: ioreg targeting (the overlay's `ior` wrapper included).
                if base == "ioreg" || base == "ior" {
                    let args = cmd.args
                    let passthrough = args.contains { $0.contains("$@") || $0.contains("$*") }
                    let targeted = args.contains { ["-c", "-n", "-p", "-r"].contains($0) }
                    let classOrName = args.contains { $0 == "-c" || $0 == "-n" }
                    if args.contains("-l"), !classOrName, !passthrough {
                        add("ioreg-l", n, "`\(base) … -l` without `-c Class`/`-n name` dumps every driver's properties (R56.3). Only the targeted forms the overlay already uses.", .error)
                    } else if !targeted, !passthrough {
                        add("ioreg-untargeted", n, "`\(base)` without `-r`/`-c`/`-n` walks the whole registry; use `ioreg -r -c Class [-l]`", .error)
                    }
                }

                // Rule 6: destructive or forbidden tools.
                if base == "snaputil", cmd.args.contains("-r") {
                    add("snaputil-r", n, "`snaputil -r` on the live System volume destroyed a volume (R38.1). Never.", .error)
                }
                if base == "nvram", cmd.args.contains("-c") {
                    add("nvram-c", n, "`nvram -c` deletes every NVRAM variable (R56.4). Never emit it.", .error)
                }
                if base == "dd" {
                    let whole = cmd.args.contains { $0.range(of: #"^if=/dev/r?disk0$"#, options: .regularExpression) != nil }
                    if whole, !cmd.args.contains(where: { $0.hasPrefix("count=") }) {
                        add("dd-unbounded", n, "`dd` of the whole NAND without `count=` (a 4 GB read killed job 567, R56.3). Bound it.", .error)
                    }
                }
                if base == "rm" {
                    let flags = cmd.args.filter { $0.hasPrefix("-") }.joined()
                    let targets = cmd.args.filter { !$0.hasPrefix("-") }
                    if flags.contains("r"), targets.contains(where: { $0 == "/" || $0 == "/*" || $0.hasPrefix("/$") || $0.hasPrefix("/\"$") }) {
                        add("rm-root", n, "`rm -r` of / (or of / followed by a variable that may be empty)", .error)
                    }
                }

                // Rule 4: bounded walks.
                if base == "find", !cmd.args.contains("-maxdepth") {
                    add("find-unbounded", n, "`find` without `-maxdepth` can walk a whole volume (jobs 551/552 lost the pod, R56.3). Add `-maxdepth N` and `| head`.", .error)
                }
                if base == "ls", cmd.args.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("R") }) {
                    add("ls-recursive", n, "`ls -R` over a volume is unbounded (R56.3)", .error)
                }

                // Rule 2b: a hidden stderr on something that may not exist.
                if !isFunction, !builtins.contains(base), !presentTools.contains(base), !base.hasPrefix("hpdiag-"),
                   cmd.hidesStderr {
                    add("hidden-stderr", n, "`2>/dev/null` on `\(base)`, which is not in the ramdisk's inventory: if it is missing, the failure looks like a negative result (R56.8)", .warning)
                }

                // Rule 7/8 bookkeeping.
                if base == "mount_apfs" || base == "mount_hfs" || base == "mount_tmpfs" {
                    let plain = cmd.args.filter { !$0.hasPrefix("-") && $0.range(of: #"^[0-9]*[<>&]"#, options: .regularExpression) == nil }
                    // `-o ro` consumes the next word; it is not a device.
                    let devices = zip([""] + cmd.args, cmd.args).filter { $0.0 != "-o" && !$0.1.hasPrefix("-") }.map(\.1)
                    if devices.filter({ plain.contains($0) }).count >= 2 { mountCount += 1 }
                    if base == "mount_apfs" {
                        let ro = zip(cmd.args, cmd.args.dropFirst()).contains { $0 == "-o" && ($1 == "ro" || $1 == "rdonly" || $1.hasPrefix("ro,") || $1.hasPrefix("rdonly,")) }
                        if !ro, writeMode == nil { writeMode = (n, "mount_apfs without `-o ro`") }
                    }
                }
                if base == "mount" {
                    let plain = cmd.args.filter { !$0.hasPrefix("-") && $0.range(of: #"^[0-9]*[<>&]"#, options: .regularExpression) == nil }
                    if plain.count >= 2 { mountCount += 1 }
                    // `mount -uw /` remounts the ramdisk's own RAM root (what
                    // DiagCommands.scriptCheck does to make room for a push):
                    // not a NAND volume, so not a write session by itself.
                    if cmd.args.contains("-uw"), plain != ["/"], writeMode == nil { writeMode = (n, "mount -uw") }
                }
                if base == "umount" { umountCount += 1 }
                if cmd.redirectsInto(prefix: "/mnt"), writeMode == nil { writeMode = (n, "a redirect into /mnt") }
            }
        }

        // Rule 7 (R56.0): a write session ends with sync; umount.
        if let writeMode {
            let tail = commandsByLine.flatMap { entry in entry.commands.map { (entry.line, $0.word) } }
                .filter { !$0.1.contains("$") }
            var words = tail.map(\.1)
            while let last = words.last, last == "exit" || last == "return" { words.removeLast() }
            let last2 = words.suffix(2)
            let ok = last2.count == 2 && last2.first == "sync" && last2.last == "umount"
            if !ok {
                add("write-unmount", writeMode.line,
                    "this script writes to a mounted volume (\(writeMode.why)) but does not end with `sync` then `umount <mnt>` as its last pod actions — APFS discards the whole session otherwise (R56.0, jobs 595-597)",
                    .warning)
            }
        }
        // Rule 7b: every mount has an umount.
        if mountCount > umountCount {
            add("mount-balance", 0, "\(mountCount) mount(s) but only \(umountCount) umount(s); a volume left mounted at the end of a session loses its writes (R56.0)", .warning)
        }

        return findings
    }

    /// Only the errors.
    public static func errors(in findings: [Finding]) -> [Finding] {
        findings.filter { $0.severity == .error }
    }

    public static func errors(in script: String, name: String) -> [Finding] {
        errors(in: lint(script, name: name))
    }

    /// Lint every `hpdiag-*` file in an overlay bin directory. Keys are file names.
    public static func lintOverlay(at dir: URL) -> [String: [Finding]] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [:] }
        var out: [String: [Finding]] = [:]
        for name in names.filter({ $0.hasPrefix("hpdiag-") }).sorted() {
            guard let data = fm.contents(atPath: dir.appendingPathComponent(name).path) else { continue }
            out[name] = lint(String(decoding: data, as: UTF8.self), name: name)
        }
        return out
    }

    /// One line per finding, for logs.
    public static func summary(_ findings: [Finding]) -> String {
        findings.map(\.description).joined(separator: "\n")
    }

    // MARK: - Masking (comments and single-quoted text blanked, structure kept)

    /// A copy of `script` of the same length and line structure in which
    /// comments, single-quoted text and backslash-escaped characters are
    /// spaces. Double quotes stay, so `$( … )` inside them is still visible;
    /// a `$( … )` starts a fresh quoting context, as it does in the shell
    /// (`"$(printf '%s' "$1")"` is one double-quoted word whose inner command
    /// has its own quotes).
    static func mask(_ script: String) -> String {
        var out: [Character] = []
        out.reserveCapacity(script.count)
        var inSingle = false
        var inDouble = false
        var inComment = false
        enum Context { case subst(resumeDouble: Bool), group }
        var stack: [Context] = []
        var previous: Character = "\n"
        let chars = Array(script)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\n" {
                out.append("\n"); inComment = false; previous = c; i += 1
                continue
            }
            if inComment { out.append(" "); previous = c; i += 1; continue }
            if inSingle {
                if c == "'" { inSingle = false }
                out.append(" "); previous = c; i += 1
                continue
            }
            if c == "\\" {
                // Escaped character: neither starts a quote nor a comment.
                out.append(" ")
                if i + 1 < chars.count, chars[i + 1] != "\n" { out.append(" "); i += 2 } else { i += 1 }
                previous = "x"
                continue
            }
            if c == "$", i + 1 < chars.count, chars[i + 1] == "(" {
                out.append(c); out.append("(")
                stack.append(.subst(resumeDouble: inDouble))
                inDouble = false
                previous = "("; i += 2
                continue
            }
            if inDouble {
                if c == "\"" { inDouble = false; out.append(c) }
                else if c == "'" { out.append(" ") }
                else { out.append(c) }
                previous = c; i += 1
                continue
            }
            switch c {
            case "'":
                inSingle = true; out.append(" ")
            case "\"":
                inDouble = true; out.append(c)
            case "(":
                stack.append(.group); out.append(c)
            case ")":
                if let top = stack.popLast(), case .subst(let resume) = top { inDouble = resume }
                out.append(c)
            case "#":
                let startsWord = previous == "\n" || previous == " " || previous == "\t" || previous == ";" || previous == "|" || previous == "&" || previous == "("
                if startsWord { inComment = true; out.append(" ") } else { out.append(c) }
            default:
                out.append(c)
            }
            previous = c
            i += 1
        }
        return String(out)
    }

    /// `name() {` and `function name` definitions.
    static func definedFunctions(_ lines: [String]) -> Set<String> {
        var names = Set<String>()
        let def = try! NSRegularExpression(pattern: #"^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_-]*)\s*\(\s*\)"#)
        let fn = try! NSRegularExpression(pattern: #"^\s*function\s+([A-Za-z_][A-Za-z0-9_-]*)\b"#)
        for line in lines {
            let range = NSRange(line.startIndex..., in: line)
            for re in [def, fn] {
                if let m = re.firstMatch(in: line, range: range), let r = Range(m.range(at: 1), in: line) {
                    names.insert(String(line[r]))
                }
            }
        }
        return names
    }

    /// `<<` outside quotes/comments (already masked) that is not a here-string
    /// `<<<` and not a shift inside `$(( … ))`.
    static func hasHereDoc(_ masked: String) -> Bool {
        let chars = Array(masked)
        var i = 0
        var arith = 0
        while i < chars.count {
            if i + 2 < chars.count, chars[i] == "$", chars[i + 1] == "(", chars[i + 2] == "(" { arith += 1; i += 3; continue }
            if arith > 0, i + 1 < chars.count, chars[i] == ")", chars[i + 1] == ")" { arith -= 1; i += 2; continue }
            if chars[i] == "<", i + 1 < chars.count, chars[i + 1] == "<" {
                let triple = i + 2 < chars.count && chars[i + 2] == "<"
                let afterTriple = i > 0 && chars[i - 1] == "<"
                if !triple, !afterTriple, arith == 0 { return true }
                i += triple ? 3 : 2
                continue
            }
            i += 1
        }
        return false
    }

    /// Does the line test for the tool's presence before using it?
    static func isGuarded(_ masked: String, tool: String) -> Bool {
        let patterns = [
            #"\bhave\s+"# + NSRegularExpression.escapedPattern(for: tool) + #"\b"#,
            #"\bcommand\s+-v\s+"# + NSRegularExpression.escapedPattern(for: tool) + #"\b"#,
            #"\b(which|type)\s+"# + NSRegularExpression.escapedPattern(for: tool) + #"\b"#,
            #"-x\s+\S*/"# + NSRegularExpression.escapedPattern(for: tool) + #"\b"#,
        ]
        return patterns.contains { masked.range(of: $0, options: .regularExpression) != nil }
    }

    // MARK: - Tokens and commands

    struct Command: Equatable {
        var word: String
        var args: [String]
        var hidesStderr: Bool {
            // `2>/dev/null`, `2> /dev/null`, `>/dev/null 2>&1`, `&>/dev/null`
            let joined = args.joined(separator: " ")
            return joined.contains("2>/dev/null") || joined.contains("2> /dev/null")
                || joined.contains("&>/dev/null")
                || (joined.contains("/dev/null") && joined.contains("2>&1"))
        }
        func redirectsInto(prefix: String) -> Bool {
            for (i, a) in args.enumerated() {
                if a.hasPrefix(">") || a.hasPrefix(">>") {
                    let target = a.drop { $0 == ">" }
                    if target.isEmpty, i + 1 < args.count { if args[i + 1].hasPrefix(prefix) || args[i + 1].hasPrefix("\"" + prefix) { return true } }
                    else if target.hasPrefix(prefix) || target.hasPrefix("\"" + prefix) { return true }
                }
            }
            return false
        }
    }

    enum Token: Equatable {
        case word(String)
        case op(String)
    }

    /// Tokens of one masked line. Double-quoted text stays inside a word except
    /// for `$( … )`, which opens a nested command.
    static func tokenize(_ line: String) -> [Token] {
        var tokens: [Token] = []
        var word = ""
        var inDouble = false
        enum Group { case subst(resumeDouble: Bool); case group; case arith }
        var stack: [Group] = []
        let chars = Array(line)
        var i = 0
        func flush() { if !word.isEmpty { tokens.append(.word(word)); word = "" } }
        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            let next2: Character? = i + 2 < chars.count ? chars[i + 2] : nil
            if case .arith? = stack.last {
                // Inside $(( … )): skip to the matching )).
                if c == ")", next == ")" { stack.removeLast(); i += 2 } else { i += 1 }
                continue
            }
            if c == "$", next == "(", next2 == "(" {
                flush(); stack.append(.arith); word = ""; i += 3; continue
            }
            if c == "$", next == "(" {
                flush()
                tokens.append(.op("$("))
                stack.append(.subst(resumeDouble: inDouble))
                inDouble = false
                i += 2
                continue
            }
            if inDouble {
                if c == "\"" { inDouble = false; word.append(c) } else { word.append(c) }
                i += 1
                continue
            }
            switch c {
            case "\"":
                inDouble = true; word.append(c)
            case " ", "\t":
                flush()
            case ";":
                flush()
                if next == ";" { tokens.append(.op(";;")); i += 1 } else { tokens.append(.op(";")) }
            case "|":
                flush()
                if next == "|" { tokens.append(.op("||")); i += 1 } else { tokens.append(.op("|")) }
            case "&":
                if word.last == ">" || word.last == "<" { word.append(c) }
                else {
                    flush()
                    if next == "&" { tokens.append(.op("&&")); i += 1 } else { tokens.append(.op("&")) }
                }
            case "`":
                flush(); tokens.append(.op("`"))
            case "(":
                flush(); tokens.append(.op("(")); stack.append(.group)
            case ")":
                flush()
                if let top = stack.last {
                    stack.removeLast()
                    if case .subst(let resume) = top { inDouble = resume }
                }
                tokens.append(.op(")"))
            case "{", "}":
                let standalone = word.isEmpty && (next == nil || next == " " || next == "\t" || next == ";" || next == "|" || next == "&" || next == ")")
                if standalone { tokens.append(.op(String(c))) } else { word.append(c) }
            default:
                word.append(c)
            }
            i += 1
        }
        flush()
        return tokens
    }

    /// The simple commands on one masked line, in order, nested `$( … )` included.
    static func commandsIn(_ line: String) -> [Command] {
        var out: [Command] = []
        var current: Command?
        /// Bare words closed by `|` that may turn out to be `case` pattern
        /// alternatives (`a|b)`), decided when the `)` or something else arrives.
        var pending: [Command] = []
        var expecting = true
        var groupDepth = 0
        let assignment = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_]*=.*$"#)
        let redirection = try! NSRegularExpression(pattern: #"^[0-9]*[<>]"#)

        func flushPending() { out.append(contentsOf: pending); pending.removeAll() }
        func close() {
            flushPending()
            if let c = current { out.append(c) }
            current = nil
        }
        for token in tokenize(line) {
            switch token {
            case .op(let op):
                switch op {
                case "(":
                    // `name() {` is a definition, not a call.
                    if let c = current, c.args.isEmpty { current = nil } else { close() }
                    groupDepth += 1; expecting = true
                case "$(", "`":
                    close(); groupDepth += 1; expecting = true
                case ")":
                    if groupDepth > 0 {
                        close(); groupDepth -= 1
                    } else if let c = current, c.args.isEmpty {
                        // `pattern)` of a case: drop it and its `|` alternatives.
                        pending.removeAll(); current = nil
                    } else {
                        close()
                    }
                    expecting = true
                case "|":
                    if let c = current, c.args.isEmpty { pending.append(c); current = nil } else { close() }
                    expecting = true
                default:
                    close(); expecting = true
                }
            case .word(let w):
                if expecting {
                    let range = NSRange(w.startIndex..., in: w)
                    if assignment.firstMatch(in: w, range: range) != nil || redirection.firstMatch(in: w, range: range) != nil {
                        continue
                    }
                    // `command -v x`, `exec -a x`: options of a prefix word.
                    if w.hasPrefix("-") { continue }
                    if commandPrefixes.contains(w) { continue }
                    if dataKeywords.contains(w) { expecting = false; continue }
                    current = Command(word: w, args: [])
                    expecting = false
                } else {
                    current?.args.append(w)
                }
            }
        }
        close()
        return out
    }
}
