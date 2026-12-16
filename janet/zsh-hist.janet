#!/usr/bin/env janet
# zsh-hist: delete entries matching a pattern from zsh history.
#
# Dry run by default: prints the entries that would be removed. Pass
# `--delete` to rewrite the history file (a backup is made first).
#
# Handles plain and EXTENDED_HISTORY (`: <ts>:<dur>;cmd`) entries,
# multi-line commands (lines continued with a trailing backslash), and zsh's
# "metafied" encoding of non-ASCII bytes.
#
# Port of src/zsh-hist.zig.

(import ./regex)

(def META 0x83)

# ===========================================================================
# History parsing — pure
# ===========================================================================

(defn split-entries
  "Split a history file into entries. Each entry is a slice of `raw` that may
  span several lines: a line whose final byte (before the newline) is a
  backslash continues the entry."
  [raw]
  (def entries @[])
  (var start 0)
  (var i 0)
  (def len (length raw))
  (while (< i len)
    (when (= (get raw i) (chr "\n"))
      (def line-end i)
      (def line-start start)
      (def line-len (- line-end line-start))
      (def continues (and (> line-len 0)
                          (= (get raw (- line-end 1)) (chr "\\"))))
      (unless continues
        (array/push entries (string/slice raw start (+ i 1)))
        (set start (+ i 1))))
    (++ i))
  (when (< start len)
    (array/push entries (string/slice raw start)))
  entries)

(defn extended-prefix-len
  "Length of an EXTENDED_HISTORY prefix (`: <ts>:<dur>;`), or nil when the
  entry does not start with one."
  [entry]
  (var i 0)
  (def len (length entry))
  (when (or (< len 3) (not= (get entry 0) (chr ":")) (not= (get entry 1) (chr " ")))
    (break nil))
  (set i 2)
  (var digits 0)
  (while (and (< i len)
              (>= (get entry i) (chr "0"))
              (<= (get entry i) (chr "9")))
    (++ i)
    (++ digits))
  (when (or (= digits 0) (>= i len) (not= (get entry i) (chr ":")))
    (break nil))
  (++ i)
  (set digits 0)
  (while (and (< i len)
              (>= (get entry i) (chr "0"))
              (<= (get entry i) (chr "9")))
    (++ i)
    (++ digits))
  (when (or (= digits 0) (>= i len) (not= (get entry i) (chr ";")))
    (break nil))
  (++ i)
  i)

(defn command-text
  "Turn one raw history entry into the command text: drop the trailing
  newline, strip an extended-history prefix, turn backslash-newline into a
  real newline, and unmetafy non-ASCII bytes."
  [entry]
  (var s entry)
  (when (and (> (length s) 0) (= (get s (- (length s) 1)) (chr "\n")))
    (set s (string/slice s 0 (- (length s) 1))))
  (when-let [prefix (extended-prefix-len s)]
    (set s (string/slice s prefix)))
  (def buf @"")
  (var i 0)
  (def len (length s))
  (while (< i len)
    (def b (get s i))
    (cond
      (and (= b (chr "\\")) (< (+ i 1) len) (= (get s (+ i 1)) (chr "\n")))
      (do
        (buffer/push-byte buf 10)
        (set i (+ i 2)))
      (= b META)
      (if (< (+ i 1) len)
        (do
          (buffer/push-byte buf (bxor (get s (+ i 1)) 0x20))
          (set i (+ i 2)))
        # A lone META at the end is dropped, as Python's version does.
        (set i (+ i 1)))
      (do
        (buffer/push-byte buf b)
        (++ i))))
  (string buf))

(defn format-entry
  "Write command text for display, indenting continuation lines by four spaces."
  [out text]
  (var i 0)
  (def len (length text))
  (while (< i len)
    (def b (get text i))
    (buffer/push-byte out b)
    (when (and (= b (chr "\n")) (< (+ i 1) len))
      (buffer/push-string out "    "))
    (++ i)))

# ===========================================================================
# Command line — pure
# ===========================================================================

(def usage-text
  ``Usage: %s [options] PATTERN

Delete entries matching PATTERN from zsh history (dry run by default).

Options:
  -d, --delete          actually delete matching entries
  -F, --fixed-strings   treat PATTERN as a literal string
  -i, --ignore-case     case-insensitive match
  -x, --line-regexp     PATTERN must match the whole command
  -f, --file FILE       history file (default: $HISTFILE or ~/.zsh_history)
      --no-backup       don't write a backup before deleting
  -h, --help            show this help
``)

(def args-errors
  {:missing-pattern "missing PATTERN"
   :missing-file-argument "option -f/--file requires an argument"
   :unknown-option "unknown option"
   :too-many-arguments "too many arguments"})

(defn args-error-message
  [err]
  (or (get args-errors err) (string err)))

(defn parse-args
  "Parse a full argv slice (including the program name)."
  [argv]
  (def opts @{:delete false
              :fixed-strings false
              :ignore-case false
              :line-regexp false
              :file nil
              :no-backup false
              :help false
              :pattern nil})
  (var positional-only false)
  (var i 1)
  (def n (length argv))
  (while (< i n)
    (def arg (argv i))
    (cond
      (or positional-only (< (length arg) 2) (not= (get arg 0) (chr "-")))
      (do
        (when (get opts :pattern) (error :too-many-arguments))
        (put opts :pattern arg))
      (= arg "--")
      (set positional-only true)
      (string/has-prefix? "--" arg)
      (cond
        (= arg "--delete") (put opts :delete true)
        (= arg "--fixed-strings") (put opts :fixed-strings true)
        (= arg "--ignore-case") (put opts :ignore-case true)
        (= arg "--line-regexp") (put opts :line-regexp true)
        (= arg "--no-backup") (put opts :no-backup true)
        (= arg "--help") (put opts :help true)
        (string/has-prefix? "--file=" arg) (put opts :file (string/slice arg 7))
        (= arg "--file")
        (do
          (++ i)
          (when (>= i n) (error :missing-file-argument))
          (put opts :file (argv i)))
        (error :unknown-option))
      # Short options, possibly combined (-di) and with attached file arg (-fFILE).
      (do
        (var j 1)
        (def arglen (length arg))
        (while (< j arglen)
          (def c (get arg j))
          (cond
            (= c (chr "d")) (put opts :delete true)
            (= c (chr "F")) (put opts :fixed-strings true)
            (= c (chr "i")) (put opts :ignore-case true)
            (= c (chr "x")) (put opts :line-regexp true)
            (= c (chr "h")) (put opts :help true)
            (= c (chr "f"))
            (do
              (if (< (+ j 1) arglen)
                (put opts :file (string/slice arg (+ j 1)))
                (do
                  (set i (+ i 1))
                  (when (>= i n) (error :missing-file-argument))
                  (put opts :file (argv i))))
              (set j arglen))
            (error :unknown-option))
          (++ j))))
    (++ i))
  (when (and (not (opts :help)) (nil? (opts :pattern)))
    (error :missing-pattern))
  opts)

(defn extract-histfile-marker
  "Pick the history path out of the zsh probe output."
  [output]
  (def marker "@@HISTFILE@@")
  (label found
    (each raw-line (string/split "\n" output)
      (var line raw-line)
      (when (and (> (length line) 0)
                 (= (get line (- (length line) 1)) (chr "\r")))
        (set line (string/slice line 0 (- (length line) 1))))
      (when (and (string/has-prefix? marker line) (> (length line) (length marker)))
        (return found (string/slice line (length marker)))))
    nil))

(defn fmt-backup-suffix
  "Format an epoch timestamp (seconds) as YYYYMMDD-HHMMSS in UTC."
  [epoch-secs]
  (os/strftime "%Y%m%d-%H%M%S" epoch-secs))

# ===========================================================================
# IO boundary
# ===========================================================================

(defn- exclusive-create
  "Create an empty file at PATH atomically. Returns true if created, false if
  the file already exists. Uses a hard-link from a temporary file (link(2)
  fails atomically when the destination exists)."
  [path]
  (def tmp (string path ".tmp." (os/getpid) "." (math/floor (* 1000000 (math/random)))))
  (def f (file/open tmp :w))
  (unless f
    (error :temp-create-failed))
  (file/close f)
  (def linked (protect (os/link tmp path)))
  (os/rm tmp)
  (linked 0))

(defn- stat-mode
  "Permission bits of PATH (e.g. 8r644)."
  [path]
  (get (os/stat path) :int-permissions))

(defn- path-size
  [path]
  (get (os/stat path) :size))

(defn- dirname
  [path]
  (def idx (last (or (string/find-all "/" path) [])))
  (cond
    (nil? idx) "."
    (= idx 0) "/"
    (string/slice path 0 idx)))

(defn- basename
  [path]
  (def idx (last (or (string/find-all "/" path) [])))
  (if idx
    (string/slice path (+ idx 1))
    path))

(defn write-backup
  "Write BACKUP-PATH with the contents of PATH, carrying PATH's permissions.
  Fails with :backup-exists if BACKUP-PATH already exists."
  [path backup-path]
  (def contents (slurp path))
  (def tmp (string backup-path ".tmp." (os/getpid) "." (math/floor (* 1000000 (math/random)))))
  (do
    (def f (file/open tmp :w))
    (unless f
      (error :backup-create-failed))
    (file/write f contents)
    (file/close f))
  (os/chmod tmp (stat-mode path))
  (def linked (protect (os/link tmp backup-path)))
  (os/rm tmp)
  (unless (linked 0)
    (error :backup-exists))
  (when (not= (path-size backup-path) (length contents))
    (os/rm backup-path)
    (error :backup-incomplete)))

(defn find-histfile
  "$HISTFILE, else an interactive zsh's $HISTFILE, else $HOME/.zsh_history."
  []
  (or (os/getenv "HISTFILE")
      (do
        (def probe (protect
                     (do
                       (def devnull (file/open "/dev/null" :w))
                       (def probe-env (merge (os/environ) @{:out :pipe :err devnull}))
                       (def p (os/spawn ["zsh" "-ic" "print -r -- \"@@HISTFILE@@$HISTFILE\""]
                                         :ep probe-env))
                       (def buf @"")
                       (while true
                         (def chunk (:read (p :out) 4096))
                         (when (or (nil? chunk) (= 0 (length chunk)))
                           (break))
                         (buffer/push-string buf chunk))
                       (os/proc-wait p)
                       (string buf))))
        (when (probe 0)
          (def found (extract-histfile-marker (probe 1)))
          (when (and found (> (length found) 0))
            found)))
      (if-let [home (os/getenv "HOME")]
        (string home "/.zsh_history")
        (error :home-not-set))))

(defn- print-entry
  [out text]
  (buffer/push-string out "  ")
  (format-entry out text)
  (buffer/push-byte out 10))

(defn- run-unlocked
  [path opts out now-secs]
  (def pattern (opts :pattern))

  (def raw (slurp path))
  (def entries (split-entries raw))

  (def re (regex/compile pattern {:case-insensitive (opts :ignore-case)
                                  :literal (opts :fixed-strings)
                                  :whole (opts :line-regexp)}))

  (var matched 0)
  (def kept @[])
  (each entry entries
    (def text (command-text entry))
    (if (regex/matches? re text)
      (do
        (++ matched)
        (print-entry out text))
      (array/push kept entry)))

  (def total (length entries))

  (when (= matched 0)
    (buffer/push-string out (string/format "No entries in %s match \"%s\".\n" path pattern))
    {:total total :matched 0})

  (buffer/push-byte out 10)

  (if (not (opts :delete))
    (do
      (buffer/push-string out (string/format
                                "[dry run] %d of %d entries would be deleted from %s.\n"
                                matched total path))
      (buffer/push-string out "Re-run with --delete to remove them.\n")
      {:total total :matched matched})
    (do
      (var backup-path nil)
      (when (not (opts :no-backup))
        (def suffix (fmt-backup-suffix now-secs))
        (set backup-path (string path ".bak." suffix))
        (write-backup path backup-path)
        (buffer/push-string out (string/format "Backup written to %s\n" backup-path)))

      # Follow symlinks so a symlinked HISTFILE stays a symlink,
      # and preserve the target's permissions.
      (def real (os/realpath path))
      (def stat (os/stat real))
      (def mode (get stat :int-permissions))
      (def parent (dirname real))
      (def base (basename real))
      (def tmp (string parent "/." base ".tmp." (os/getpid) "." (math/floor (* 1000000 (math/random)))))
      (do
        (def f (file/open tmp :w))
        (unless f (error :write-failed))
        (each entry kept
          (file/write f entry))
        (file/close f))
      (os/chmod tmp mode)
      (os/rename tmp real)

      (buffer/push-string out (string/format "Deleted %d of %d entries from %s.\n"
                                             matched total path))
      (buffer/push-string out "Note: open shells still hold the old history in memory and may write it back.\n")
      (buffer/push-string out "Run `fc -R` in each open shell (or restart them) to reload the cleaned file.\n")
      {:total total :matched matched :backup-path backup-path})))

(defn run
  "Run the deletion (or dry run). Returns a summary struct, or
  {:locked true} when another zsh-hist holds the lock."
  [path opts out now-secs]
  (label done
    (var lock-path nil)
    (when (opts :delete)
      (set lock-path (string path ".LOCK"))
      (unless (exclusive-create lock-path)
        (return done {:locked true :lock-path lock-path})))
    (def result (protect (run-unlocked path opts out now-secs)))
    (when lock-path
      (protect (os/rm lock-path)))
    (if (result 0)
      (result 1)
      (error (result 1)))))

# ===========================================================================
# main
# ===========================================================================

(defn- print-usage
  [program]
  (prin (string/format usage-text program)))

(defn main [&]
  (def argv (dyn :args))
  (def stdout-buf @"")

  (def parsed (protect (parse-args argv)))
  (when (false? (parsed 0))
    (eprintf "%s: %s" (argv 0) (args-error-message (parsed 1)))
    (os/exit 1))
  (def opts (parsed 1))

  (when (opts :help)
    (print-usage (argv 0))
    (os/exit 0))

  (def path (or (opts :file) (find-histfile)))
  (when (nil? path)
    (eprintf "%s: could not determine histfile" (argv 0))
    (os/exit 1))

  # Report an invalid pattern before touching the history file.
  (def probe (protect (regex/compile (opts :pattern)
                                     {:case-insensitive (opts :ignore-case)
                                      :literal (opts :fixed-strings)
                                      :whole (opts :line-regexp)})))
  (when (false? (probe 0))
    (def err (probe 1))
    (if (keyword? err)
      (eprintf "invalid pattern: %s" (regex/error-message err))
      (eprintf "zsh-hist: %j" err))
    (os/exit 1))

  (def now-secs (math/floor (os/time)))

  # Pre-flight readability check for a friendly error.
  (when (nil? (os/stat path))
    (eprintf "cannot read %s: file not found" path)
    (os/exit 1))

  (def out @"")
  (def result (protect (run path opts out now-secs)))
  (when (> (length out) 0)
    (prin (string out)))
  (file/flush stdout)
  (when (false? (result 0))
    (def err (result 1))
    (cond
      (= err :backup-exists)
      (eprintf "zsh-hist: backup file already exists; refusing to overwrite")
      (= err :backup-incomplete)
      (eprintf "zsh-hist: backup did not complete; aborting before modifying history")
      (eprintf "zsh-hist: %j" err))
    (os/exit 1))
  (def summary (result 1))
  (when (and summary (summary :locked))
    (eprintf "Another zsh-hist is already working on %s (lock file %s.LOCK exists)." path path)
    (os/exit 1)))
