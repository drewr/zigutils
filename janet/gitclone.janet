#!/usr/bin/env janet
# gitclone: clone a git repo into <root>/<org>/<repo> with a progress bar.
#
# Port of src/gitclone.zig.

(defn- string-last-index
  "Index of the last occurrence of byte `b` in s, or nil."
  [s b]
  (label found
    (var i (- (length s) 1))
    (while (>= i 0)
      (when (= (get s i) b)
        (return found i))
      (-- i))
    nil))

(defn- parse-path
  "Parse the org/repo part of a URL path."
  [path]
  (def slash (string/find "/" path))
  (unless slash (error :missing-path))
  (var org (string/slice path 0 slash))
  # Sourcehut prefixes user-owned repos with a tilde (~org/repo); the tilde
  # is part of the URL convention, not of the directory name.
  (when (string/has-prefix? "~" org)
    (set org (string/slice org 1)))
  (when (= 0 (length org)) (error :empty-org))
  (var repo (string/slice path (+ slash 1)))
  (when (= 0 (length repo)) (error :empty-repo))
  (when (string/find "/" repo) (error :extra-slashes))
  (when (string/has-suffix? ".git" repo)
    (set repo (string/slice repo 0 (- (length repo) 4))))
  (when (= 0 (length repo)) (error :empty-repo))
  {:org org :repo repo})

(defn- parse-ssh
  [url]
  (def at (string/find "@" url))
  (when (= at 0) (error :missing-user))
  (def colon (string-last-index url (chr ":")))
  (unless colon (error :missing-colon))
  (def host (string/slice url (+ at 1) colon))
  (when (= 0 (length host)) (error :missing-hostname))
  (parse-path (string/slice url (+ colon 1))))

(defn- parse-ssh-proto
  [url]
  (def after-scheme (string/slice url (length "ssh://")))
  (def slash (string/find "/" after-scheme))
  (unless slash (error :missing-path))
  (def host (string/slice after-scheme 0 slash))
  (when (= 0 (length host)) (error :missing-hostname))
  (parse-path (string/slice after-scheme (+ slash 1))))

(defn- parse-http
  [url]
  (def scheme-end (if (string/has-prefix? "https://" url) 8 7))
  (def after-scheme (string/slice url scheme-end))
  (def slash (string/find "/" after-scheme))
  (unless slash (error :missing-path))
  (def host (string/slice after-scheme 0 slash))
  (when (= 0 (length host)) (error :missing-hostname))
  (parse-path (string/slice after-scheme (+ slash 1))))

(defn parse-git-url
  "Parse a git URL into {:org ... :repo ...}.
  Raises keyword errors :not-a-git-url, :missing-user, :missing-hostname,
  :missing-colon, :missing-path, :empty-org, :empty-repo, :extra-slashes."
  [url]
  # ssh:// must be checked before SCP-style, since both may contain '@'.
  (cond
    (string/has-prefix? "ssh://" url) (parse-ssh-proto url)
    (string/find "@" url) (parse-ssh url)
    (or (string/has-prefix? "https://" url) (string/has-prefix? "http://" url))
    (parse-http url)
    (error :not-a-git-url)))

# --- Progress parsing (pure) -------------------------------------------------

(def phase-labels
  {:counting "Counting  "
   :compressing "Compressing"
   :receiving "Receiving "
   :resolving "Resolving "})

(defn- detect-phase
  [line]
  (cond
    (string/has-prefix? "Counting objects:" line) :counting
    (string/has-prefix? "Compressing objects:" line) :compressing
    (string/has-prefix? "Receiving objects:" line) :receiving
    (string/has-prefix? "Resolving deltas:" line) :resolving
    nil))

(defn parse-percentage
  "Extract {:current n :total n} from a git progress line like
  \"(123/456)\" or \"(123/456, 5.2 MiB)\", or nil."
  [line]
  (def open-paren (string/find "(" line))
  (when open-paren
    (def rest (string/slice line (+ open-paren 1)))
    (def close-paren (string/find ")" rest))
    (when close-paren
      (def inner (string/slice rest 0 close-paren))
      (def slash (string/find "/" inner))
      (when slash
        (def current (scan-number (string/trim (string/slice inner 0 slash))))
        (var total-str (string/trim (string/slice inner (+ slash 1))))
        (when-let [comma (string/find "," total-str)]
          (set total-str (string/trim (string/slice total-str 0 comma))))
        (def total (scan-number total-str))
        (when (and current total)
          {:current current :total total})))))

(defn parse-progress-line
  "Fold one git stderr line into a progress state table
  {:total n :current n :phase keyword|nil}. Unrecognized lines keep the
  state unchanged; a phase line without a percentage only updates the phase."
  [state line]
  (def phase (detect-phase line))
  (if (nil? phase)
    state
    (if-let [info (parse-percentage line)]
      {:total (info :total) :current (info :current) :phase phase}
      {:total (state :total) :current (state :current) :phase phase})))

(defn state->display
  [state]
  (def total (state :total))
  (def percent (if (> total 0)
                 (min 100 (math/floor (/ (* (state :current) 100) total)))
                 0))
  (def width 40)
  {:phase (if (state :phase) (phase-labels (state :phase)) "")
   :percent percent
   :current (state :current)
   :total total
   :filled (math/floor (/ (* width percent) 100))
   :width width})

(defn format-parse-error
  [err]
  (case err
    :not-a-git-url "URL doesn't start with git@..., ssh://, http://, or https://"
    :missing-user "SSH format missing user (expected git@host:org/repo)"
    :missing-hostname "Missing hostname"
    :missing-colon "SSH format missing colon separator"
    :missing-path "Missing org/repo path"
    :empty-org "Org is empty"
    :empty-repo "Repo name is empty"
    :extra-slashes "Repo path contains multiple slashes"
    (string err)))

# --- IO boundary ---------------------------------------------------------------

(defn report-parse-error
  [err]
  (eprint (string "\nFailed to parse git URL\n  "
                  (format-parse-error err)
                  "\n\nValid URL formats:\n  SSH:   git@github.com:org/repo.git\n  SSH:   ssh://git@github.com/org/repo.git\n  HTTPS: https://github.com/org/repo.git\n  HTTP:  http://github.com/org/repo.git\n")))

(defn- draw-progress
  [state]
  (def d (state->display state))
  (def bar (string/repeat "█" (d :filled)))
  (def rest (string/repeat "░" (- (d :width) (d :filled))))
  (printf "\r\x1b[K%s [%s%s] %d%% (%d/%d)" (d :phase) bar rest (d :percent) (d :current) (d :total))
  (file/flush stdout))

(defn- finish-progress
  [state]
  (draw-progress state)
  (print))

(defn destination-exists?
  [path]
  (not (nil? (os/stat path))))

(defn- mkdir-p
  "Recursively create directory PATH (like mkdir -p)."
  [path]
  (when (> (length path) 0)
    (unless (os/stat path)
      (def trimmed (if (and (> (length path) 1) (string/has-suffix? "/" path))
                     (string/slice path 0 (- (length path) 1))
                     path))
      (def slash (string/find-all "/" trimmed))
      (when (> (length slash) 1)
        (mkdir-p (string/slice trimmed 0 (last slash))))
      (os/mkdir trimmed))))

(defn- run-git-clone-with-progress
  [url dest]
  (def p (os/spawn ["git" "clone" "--progress" url dest] :p {:out :pipe :err :pipe}))
  (var state {:total 100 :current 0 :phase nil})
  (var buffer "")
  (while true
    (def chunk (:read (p :err) 4096))
    (if (or (nil? chunk) (= 0 (length chunk)))
      (break))
    (set buffer (string buffer chunk))
    # Progress lines are terminated by \r (git rewrites the same line).
    (var idx (string/find "\r" buffer))
    (while idx
      (def line (string/slice buffer 0 idx))
      (set buffer (string/slice buffer (+ idx 1)))
      (when (> (length line) 0)
        (def new-state (parse-progress-line state line))
        (if (not= new-state state)
          (do
            (set state new-state)
            (draw-progress state))))
      (set idx (string/find "\r" buffer))))
  # Drain stdout (git writes almost nothing there) so the child cannot block.
  (while true
    (def chunk (:read (p :out) 4096))
    (if (or (nil? chunk) (= 0 (length chunk)))
      (break)))
  (def code (os/proc-wait p))
  (finish-progress state)
  code)

(defn main
  [&]
  (def args (dyn :args))
  (var root-dir nil)
  (var git-url nil)
  (var i 1)
  (while (< i (length args))
    (def arg (args i))
    (cond
      (= arg "--root")
      (do
        (when (>= (+ i 1) (length args))
          (eprint "Error: --root requires an argument")
          (os/exit 1))
        (++ i)
        (set root-dir (args i)))
      (nil? git-url)
      (set git-url arg)
      (do
        (eprint "Error: Too many arguments")
        (os/exit 1)))
    (++ i))
  (when (nil? git-url)
    (eprintf "Usage: %s [--root <path>] <git-url>" (args 0))
    (os/exit 1))

  (def parsed (protect (parse-git-url git-url)))
  (when (false? (parsed 0))
    (report-parse-error (parsed 1))
    (os/exit 1))
  (def giturl (parsed 1))

  (def home (os/getenv "HOME"))
  (when (nil? home)
    (eprint "Error: Could not get HOME environment variable")
    (os/exit 1))

  (def base-path (or root-dir (string/join [home "src"] "/")))
  (def org-path (string/join [base-path (giturl :org)] "/"))
  (def full-path (string/join [org-path (giturl :repo)] "/"))

  (when (destination-exists? full-path)
    (eprint (string "Destination already exists: " full-path))
    (eprint "Remove it or choose a different --root.")
    (os/exit 1))

  (try
    (mkdir-p org-path)
    ([err]
     (eprintf "Error creating directory %s: %j" org-path err)
     (os/exit 1)))

  (printf "Cloning %s into %s" git-url full-path)
  (def code (run-git-clone-with-progress git-url full-path))
  (when (not= code 0)
    (eprintf "git clone exited with code %d" code)
    (os/exit 1))
  (printf "Successfully cloned to %s" full-path))
