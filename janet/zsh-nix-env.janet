#!/usr/bin/env janet
# zsh-nix-env: print which Nix shell environment(s) are active, one glyph
# per environment (❄ for nix develop, λ for nix-shell / `nix shell`).
#
# Port of src/zsh-nix-env.zig.

(defn strip-version
  "Strip version suffixes from a package name. Stops at \"-<digit>\" or \"-dev\"."
  [name]
  (var i 0)
  (def len (length name))
  (var stop nil)
  (while (and (< i len) (nil? stop))
    (when (and (= (get name i) (chr "-")) (< (+ i 1) len))
      (def next-c (get name (+ i 1)))
      (when (or (and (>= next-c (chr "0")) (<= next-c (chr "9")))
                (string/has-prefix? "dev" (string/slice name (+ i 1))))
        (set stop i)))
    (when (nil? stop)
      (++ i)))
  (if stop
    (string/slice name 0 stop)
    name))

(defn extract-package
  "Extract the package name from a Nix store path like
  /nix/store/<hash>-<name>[-<version>...]. Returns nil if not a store path."
  [path]
  (def prefix "/nix/store/")
  (if (string/has-prefix? prefix path)
    (let [rest (string/slice path (length prefix))
          dash (string/find "-" rest)]
      (when dash
        (strip-version (string/slice rest (+ dash 1)))))
    nil))

(defn store-bin-package
  "Package name of a PATH entry of the form /nix/store/<hash>-<pkg>/bin,
  or nil for anything else."
  [entry]
  (when (string/has-suffix? "/bin" entry)
    (extract-package (string/slice entry 0 (- (length entry) (length "/bin"))))))

(def- max-packages 5)

(defn- render-package-list
  "Render `glyph` followed by up to `max-packages` package names parsed from
  `paths` split by separator. Only paths accepted by `parse` are shown."
  [glyph paths sep parse]
  (var out glyph)
  (var count 0)
  (each part (string/split sep paths)
    (when (< count max-packages)
      (when-let [pkg (and (> (length part) 0) (parse part))]
        (set out (string out (if (zero? count) "" ":") pkg))
        (++ count))))
  out)

(defn- gcroot-name
  "Derivation name in a nix develop NIX_GCROOT, e.g.
  /nix/store/<hash>-zigutils-env -> zigutils-env"
  [gcroot]
  (def parts (string/split "/" gcroot))
  (def base (last parts))
  (def dash (string/find "-" base))
  (when dash
    (string/slice base (+ dash 1))))

(defn- detect-nix-develop
  [env]
  (when (and (get env "NIX_GCROOT") (get env "IN_NIX_SHELL"))
    {:type :nix-develop}))

(defn- detect-nix-shell
  [env]
  # nix develop also sets buildInputs; a nix-shell nested inside nix develop
  # inherits NIX_GCROOT but overwrites $name, so buildInputs belongs to
  # nix develop only when $name still matches the NIX_GCROOT derivation.
  (def gcroot (get env "NIX_GCROOT"))
  (def dev-name (and gcroot (gcroot-name gcroot)))
  (def name-var (get env "name"))
  (def belongs-to-develop (or (and gcroot (nil? name-var))
                              (and gcroot (nil? dev-name))
                              (and name-var dev-name (= name-var dev-name))))
  (if belongs-to-develop
    nil
    (let [build-inputs (get env "buildInputs")]
      (when (and build-inputs (not= 0 (length (string/trim build-inputs))))
        {:type :nix-shell :build-inputs build-inputs}))))

(defn- detect-nix-shell-cmd
  [env]
  # nix develop and legacy nix-shell both set $name; `nix shell` does not.
  (def build-inputs (get env "buildInputs"))
  (if (and (get env "IN_NIX_SHELL")
           (not (get env "name"))
           (not (get env "NIX_GCROOT"))
           (or (nil? build-inputs)
               (= 0 (length (string/trim build-inputs)))))
    {:type :nix-shell-cmd :path (or (get env "PATH") "")}
    nil))

# Detectors run in order; each returns a scenario table or nil.
(def detectors
  @[detect-nix-develop
    detect-nix-shell
    detect-nix-shell-cmd])

(defn detect-all
  "Return the list of active scenarios for env (a table of strings)."
  [env]
  (def found @[])
  (each d detectors
    (when-let [s (d env)]
      (array/push found s)))
  found)

(defn render-scenario
  "Render one scenario's glyph label."
  [s]
  (case (s :type)
    :nix-develop "❄"
    :nix-shell (render-package-list "λ" (s :build-inputs) " " extract-package)
    :nix-shell-cmd (let [entries (string/split ":" (s :path))
                         packages @[]]
                     # `nix shell` prepends its packages to PATH; everything
                     # after the first non-store /bin entry is the base env.
                     (var stop false)
                     (each entry entries
                       (when (not stop)
                         (def pkg (store-bin-package entry))
                         (if (nil? pkg)
                           (set stop true)
                           (do
                             (array/push packages pkg)
                             (when (>= (length packages) max-packages)
                               (set stop true))))))
                     (string "λ" (string/join packages ":")))))

(defn render
  "Render all active scenarios back to back."
  [scenarios]
  (var out "")
  (each s scenarios
    (set out (string out (render-scenario s))))
  out)

(defn main [&]
  (def env (os/environ))
  (def out (render (detect-all env)))
  (when (> (length out) 0)
    (print out)))
