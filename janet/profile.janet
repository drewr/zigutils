#!/usr/bin/env janet
# Break down where zsh-hist spends time: text unescaping vs regex matching.
# Usage: janet profile.janet [path-to-history-file]
(import ./zsh-hist :as zh)
(import ./regex :as rx)

(def path (if (= 2 (length (dyn :args))) (last (dyn :args)) "/tmp/bench-history.txt"))
(def raw (slurp path))
(def entries (zh/split-entries raw))
(printf "entries: %d" (length entries))

(defn timeit [label f]
  (def t0 (os/clock))
  (def r (f))
  (printf "%s: %.1f ms" label (* 1000 (- (os/clock) t0)))
  r)

(timeit "command-text only" (fn []
  (var n 0)
  (each e entries
    (def t (zh/command-text e))
    (+= n (length t)))
  n))

(def re-lit (rx/compile "git" {:literal true}))
(def re-re (rx/compile "kube.*pods" {:case-insensitive true}))

(timeit "command-text + match -F git" (fn []
  (var n 0)
  (each e entries
    (when (rx/matches? re-lit (zh/command-text e)) (++ n)))
  n))

(timeit "command-text + match -i 'kube.*pods'" (fn []
  (var n 0)
  (each e entries
    (when (rx/matches? re-re (zh/command-text e)) (++ n)))
  n))

(def texts (map zh/command-text entries))
(timeit "regex only (prebuilt texts)" (fn []
  (var n 0)
  (each t texts
    (when (rx/matches? re-re t) (++ n)))
  n))

(timeit "raw string/find (C speed, for reference)" (fn []
  (var n 0)
  (each e entries
    (when (string/find "git" e) (++ n)))
  n))
