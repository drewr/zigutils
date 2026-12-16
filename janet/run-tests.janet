#!/usr/bin/env janet
# Test suite for the janet ports. Run: janet run-tests.janet
#
# Mirrors the most valuable cases from the zig test files (gitclone_test.zig,
# regex_test.zig, zsh-hist_test.zig, and the zsh-nix-env unit tests).

(var failures 0)
(var checks 0)

(def script-dir
  (let [p (first (dyn :args))
        i (last (or (string/find-all "/" p) []))]
    (cond
      (nil? i) "."
      (= i 0) "/"
      (string/slice p 0 i))))

(defn check
  [name cond]
  (++ checks)
  (if cond
    (printf "ok   %s" name)
    (do
      (++ failures)
      (printf "FAIL %s" name))))

(defn eq
  [name got want]
  (check name (deep= got want)))

# ==========================================================================
# regex
# ==========================================================================
(import ./regex :prefix "rx/")

(defn rx-match [pattern text &opt opts]
  (def re (rx/compile pattern opts))
  (rx/matches? re text))

(check "literal matches anywhere" (and (rx-match "abc" "xxabcxx")
                                       (rx-match "abc" "abc")
                                       (not (rx-match "abc" "abx"))))
(check "dot matches any byte except newline"
       (and (rx-match "a.c" "abc") (rx-match "a.c" "a-c") (not (rx-match "a.c" "a\nc"))))
(check "string anchors"
       (and (rx-match "^abc$" "abc") (rx-match "^abc" "abcxxx")
            (not (rx-match "^abc" "xabc"))
            (rx-match "abc$" "xxxabc") (not (rx-match "abc$" "abcx"))
            (rx-match "\\Aabc\\Z" "abc")))
(check "bracket classes, negation and ranges"
       (and (rx-match "[abc]+" "cab") (rx-match "[abc]+" "cad")
            (not (rx-match "[abc]+" "xyz"))
            (rx-match "[^abc]+" "xyz") (not (rx-match "[^abc]+" "abc"))
            (rx-match "[a-z0-9]+" "abc123") (not (rx-match "[a-z]+" "ABC"))
            (rx-match "[-a]+" "-a-") (rx-match "[a-]+" "a--")
            (rx-match "[\\]a]+" "]a")))
(check "perl classes"
       (and (rx-match "\\d+" "x123y") (not (rx-match "\\d+" "xyz"))
            (rx-match "\\w+" "a_1") (not (rx-match "\\w+" " - "))
            (rx-match "\\s+" "a \tb") (not (rx-match "\\s+" "ab"))
            (rx-match "\\D+" "abc") (not (rx-match "\\D+" "123"))
            (rx-match "\\W+" " - ") (rx-match "\\S+" "abc") (not (rx-match "\\S+" "   "))))
(check "word boundaries"
       (and (rx-match "\\bfoo\\b" "a foo b") (not (rx-match "\\bfoo\\b" "afoob"))
            (rx-match "\\Bfoo\\B" "afoob") (not (rx-match "\\Bfoo\\B" "a foo b"))))
(check "alternation and groups"
       (and (rx-match "cat|dog" "hotdog") (rx-match "(ab|cd)+" "abcdab")
            (not (rx-match "(ab|cd)+" "xyz")) (rx-match "(?:ab)+" "abab")
            (rx-match "(a(b(c)))" "abc")))
(check "quantifiers"
       (and (rx-match "ab*c" "ac") (rx-match "ab*c" "abbbc")
            (rx-match "ab+c" "abc") (not (rx-match "ab+c" "ac"))
            (rx-match "ab?c" "ac") (rx-match "ab?c" "abc") (not (rx-match "ab?c" "abbc"))
            (rx-match "^a{2}$" "aa") (not (rx-match "^a{2}$" "a"))
            (rx-match "^a{2,}$" "aaaa")
            (rx-match "^a{,2}$" "") (rx-match "^a{,2}$" "aa") (not (rx-match "^a{,2}$" "aaa"))
            (rx-match "^a{2,3}$" "aaa") (not (rx-match "^a{2,3}$" "aaaa"))))
(check "lazy quantifiers are accepted"
       (and (rx-match "a+?b" "aaab") (rx-match "^a{1,3}?$" "aa")))
(check "case insensitive folding"
       (and (rx-match "abc" "ABC" {:case-insensitive true})
            (rx-match "[a-z]+" "ABC" {:case-insensitive true})
            (not (rx-match "abc" "ABC"))))
(check "literal option quotes regex metacharacters"
       (let [literal "a.b*c(d)[e]{f}^$|?\\"]
         (and (rx-match literal (string "xx" literal "yy") {:literal true})
              (rx-match literal literal {:whole true :literal true})
              (not (rx-match literal "aXb*c(d)[e]{f}^$|?\\" {:literal true})))))
(check "whole option anchors both ends"
       (and (rx-match "abc" "abc" {:whole true})
            (not (rx-match "abc" "xabc" {:whole true}))
            (not (rx-match "abc" "abcx" {:whole true}))
            (not (rx-match "abc" "xabcx" {:whole true}))))
(check "empty pattern matches everything"
       (and (rx-match "" "")
            (rx-match "" "anything at all")
            (rx-match "" "" {:whole true})
            (not (rx-match "" "x" {:whole true}))))
(check "escape produces a literal pattern"
       (do
         (var ok true)
         (each s ["" "plain" "a.b*c(d)[e]{f}^$|?\\" "line\nbreak" "\xff\x83"]
           (def pattern (rx/escape s))
           (unless (rx-match pattern s {:whole true})
             (set ok false)))
         ok))

# error reporting
(def err-cases
  [["(" :unmatched-paren "unmatched ')'"]
   ["a)" :unmatched-paren "unmatched ')'"]
   ["[a" :unmatched-bracket "unmatched '['"]
   ["\\" :trailing-backslash "trailing backslash"]
   ["*a" :nothing-to-repeat "nothing to repeat"]
   ["a{3,2}" :invalid-repeat "invalid repetition count"]
   ["a{1001}" :invalid-repeat "invalid repetition count"]
   ["[z-a]" :bad-range "invalid character range"]
   ["\\q" :unsupported-escape "unsupported escape sequence"]
   ["(?i)a" :unsupported-group "unsupported group syntax"]])

(each [pattern expected text] err-cases
  (def r (protect (rx/compile pattern)))
  (check (string "error case " pattern)
         (and (false? (r 0))
              (= (r 1) expected)
              (= (rx/error-message (r 1)) text))))

(check "pattern too large"
       (let [pattern (string/repeat "a*" 60000)
             r (protect (rx/compile pattern))]
         (and (false? (r 0)) (= (r 1) :pattern-too-large))))

# Thompson NFA: exponential-looking backtracking patterns must stay fast
(check "no catastrophic backtracking"
       (rx-match "(a?){30}a{30}" (string/repeat "a" 30)))

# ==========================================================================
# gitclone
# ==========================================================================
(import ./gitclone :prefix "gh/")

(defn gh-parse [url] (gh/parse-git-url url))

(each [url org repo]
      [["git@github.com:torvalds/linux.git" "torvalds" "linux"]
       ["git@github.com:drewr/zigutils" "drewr" "zigutils"]
       ["https://github.com/rust-lang/rust.git" "rust-lang" "rust"]
       ["http://example.com/foo/bar" "foo" "bar"]
       ["ssh://git@github.com/org/repo.git" "org" "repo"]
       ["https://github.com:443/a/b.git" "a" "b"]
       ["git@github.com:~drewr/skynet.git" "drewr" "skynet"]]
  (def r (gh-parse url))
  (check (string "parse " url)
         (and (= (r :org) org) (= (r :repo) repo))))

(each [url err]
      [["notarget" :not-a-git-url]
       ["git@:org/repo.git" :missing-hostname]
       ["@host:org/repo.git" :missing-user]
       ["git@host/repo.git" :missing-colon]
       ["git@host:" :missing-path]
       ["https://host/" :missing-path]
       ["git@host:/repo.git" :empty-org]
       ["git@host:org/" :empty-repo]
       ["git@host:org/a/b" :extra-slashes]]
  (def r (protect (gh-parse url)))
  (check (string "reject " url)
         (and (false? (r 0)) (= (r 1) err))))

(check "parse percentage"
       (and (deep= (gh/parse-percentage "Receiving objects:  50% (100/200)") {:current 100 :total 200})
            (deep= (gh/parse-percentage "Receiving objects: 100% (200/200), 5.00 MiB | 1.00 MiB/s") {:current 200 :total 200})
            (nil? (gh/parse-percentage "no numbers here"))))

(check "state to display"
       (let [d (gh/state->display {:total 200 :current 100 :phase :receiving})]
         (and (= (d :percent) 50)
              (= (d :filled) 20)
              (= (d :width) 40)
              (= (d :phase) "Receiving "))))

# ==========================================================================
# zsh-nix-env
# ==========================================================================
(import ./zsh-nix-env :prefix "zne/")

# Test the observable CLI with a scrubbed environment: nix-related variables
# are removed unless overridden, so results do not depend on the dev shell.
(defn run-zne
  [overrides]
  # Minimal hermetic environment: just PATH plus the test's variables.
  (def env @{"PATH" (os/getenv "PATH")})
  (eachp [k v] overrides
    (unless (nil? v) (put env k v)))
  (def errf (file/open "/dev/null" :w))
  (put env :out :pipe)
  (put env :err errf)
  (def p (os/spawn ["janet" (string script-dir "/zsh-nix-env.janet")] :ep env))
  (file/close errf)
  (def buf @"")
  (while true
    (def chunk (:read (p :out) 4096))
    (when (or (nil? chunk) (= 0 (length chunk)))
      (break))
    (buffer/push-string buf chunk))
  (os/proc-wait p)
  (string buf))

(check "nix develop renders snowflake"
       (= (run-zne {"IN_NIX_SHELL" "impure"
                    "NIX_GCROOT" "/nix/store/91p88x63-zigutils-env"
                    "name" "zigutils-env"
                    "buildInputs" ""
                    "HISTFILE" "x"})
          "❄\n"))

(check "nix-shell renders lambda with packages"
       (= (run-zne {"IN_NIX_SHELL" "impure"
                    "NIX_GCROOT" nil
                    "name" nil
                    "buildInputs" "/nix/store/za20v1vw-jq-1.8.2-dev /nix/store/abc-ripgrep-14.1.0"})
          "λjq:ripgrep\n"))

(check "nix-shell caps at 5 packages"
       (= (run-zne {"IN_NIX_SHELL" "impure"
                    "NIX_GCROOT" nil
                    "name" nil
                    "buildInputs" "/nix/store/a-p1 /nix/store/a-p2 /nix/store/a-p3 /nix/store/a-p4 /nix/store/a-p5 /nix/store/a-p6"})
          "λp1:p2:p3:p4:p5\n"))

(check "nix shell reads packages from PATH"
       (= (run-zne {"IN_NIX_SHELL" "impure"
                    "NIX_GCROOT" nil
                    "name" nil
                    "buildInputs" nil
                    "PATH" "/nix/store/c2ii5nkzv440xj9igxsd49i8f5y2vr6f-cargo-1.99.1/bin:/usr/bin:/bin"})
          "λcargo\n"))

(check "empty env renders nothing"
       (= (run-zne {"IN_NIX_SHELL" nil "NIX_GCROOT" nil "name" nil
                    "buildInputs" nil "PATH" "/usr/bin"})
          ""))

(check "nix shell nested in nix develop shows both"
       (= (run-zne {"IN_NIX_SHELL" "impure"
                    "NIX_GCROOT" "/nix/store/91p88x63-zigutils-env"
                    "name" "shell"
                    "buildInputs" "/nix/store/za20v1vw-jq-1.8.2-dev"
                    "nativeBuildInputs" ""})
          "❄λjq\n"))

# ==========================================================================
# zsh-hist
# ==========================================================================
(import ./zsh-hist :prefix "zh/")

(defn cmd-text [s]
  (zh/command-text s))

(check "split-entries keeps logical entries together"
       (let [raw ": 1:0;git status\nplain\n: 2:0;echo one \\\ntwo\n"
             entries (zh/split-entries raw)]
         (and (= (length entries) 3)
              (= (entries 0) ": 1:0;git status\n")
              (= (entries 1) "plain\n"))))

(check "extended prefix parsing"
       (and (= (zh/extended-prefix-len ": 123:45;cmd") 9)
            (nil? (zh/extended-prefix-len "plain"))
            (nil? (zh/extended-prefix-len ": x:y;cmd"))))

(check "command-text strips prefix and continuations"
       (= (cmd-text ": 123:0;echo one \\\ntwo\n") "echo one \ntwo"))

(check "command-text unmetafies bytes"
       (= (cmd-text (string ": 1:0;caf\x83\xe9\n"))
          (string "caf" (string/from-bytes 0xc9))))

(check "command-text trailing backslash stays literal"
       (= (cmd-text ": 1:0;echo \\") "echo \\"))

(check "args parse: defaults"
       (let [o (zh/parse-args ["prog" "pattern"])]
         (and (= (o :pattern) "pattern")
              (not (o :delete))
              (not (o :fixed-strings))
              (not (o :ignore-case))
              (not (o :line-regexp))
              (not (o :no-backup)))))

(check "args parse: combined short flags and attached -f"
       (let [o (zh/parse-args ["prog" "-dFix" "-fhistfile" "pat"])]
         (and (o :delete) (o :fixed-strings) (o :ignore-case) (o :line-regexp)
              (= (o :file) "histfile")
              (= (o :pattern) "pat"))))

(check "args parse: double dash treats rest as positional"
       (let [o (zh/parse-args ["prog" "--" "-d"])]
         (and (= (o :pattern) "-d") (not (o :delete)))))

(check "args parse: missing pattern errors"
       (= (protect (zh/parse-args ["prog"]) 0)
          (protect (error :missing-pattern) 0)))

(check "args parse: unknown option errors"
       (let [r (protect (zh/parse-args ["prog" "--bogus" "x"]))]
         (and (false? (r 0)) (= (r 1) :unknown-option))))

(check "args parse: too many arguments"
       (let [r (protect (zh/parse-args ["prog" "a" "b"]))]
         (and (false? (r 0)) (= (r 1) :too-many-arguments))))

# End-to-end: dry run and delete against a scratch file
(def hist-path (string "/tmp/zsh-hist-test-" (os/getpid) ".hist"))
(spit hist-path ": 1:0;git status\n: 2:0;git push\n: 3:0;ls\n")

(defn run-zh [args]
  (def out @"")
  (def r (protect (zh/run (args :file-val) {:pattern (args :pattern)
                                            :delete (args :delete)
                                            :fixed-strings false
                                            :ignore-case false
                                            :line-regexp false
                                            :no-backup (args :no-backup)}
                                           out 1700000000)))
  [r out])

# dry run via the exported run()
(os/rm hist-path)
(spit hist-path ": 1:0;git status\n: 2:0;git push\n: 3:0;ls\n")
(def dry (run-zh {:file-val hist-path :pattern "git" :delete false :no-backup true}))
(check "dry run reports matches without modifying"
       (and (not (false? ((dry 0) 0)))
            (string/find "2 of 3" (string (dry 1)))
            (string/find "git status" (string (dry 1)))
            (= (string (slurp hist-path)) ": 1:0;git status\n: 2:0;git push\n: 3:0;ls\n")))

(def del (run-zh {:file-val hist-path :pattern "git" :delete true :no-backup true}))
(check "delete removes matching entries"
       (and (not (false? ((del 0) 0)))
            (= (string (slurp hist-path)) ": 3:0;ls\n")))

(os/rm hist-path)

# ==========================================================================
(printf "\n%d checks, %d failures" checks failures)
(os/exit (if (= failures 0) 0 1))
