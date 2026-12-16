#!/usr/bin/env janet
# A small regular-expression library, ported from src/regex.zig.
#
# The parser builds an AST; compilation turns it into a Thompson NFA program,
# and matching simulates that program (Pike VM). Matching is therefore linear
# in the size of the input for a fixed pattern, with no backtracking blow-up.
# Only a yes/no answer is produced; there are no capture groups.
#
# Supported syntax: literals, `.` (any byte except newline), `^`, `$`, `\A`,
# `\Z`, alternation, `(...)` and `(?:...)` groups, `* + ? {m} {m,} {,n} {m,n}`
# (with an optional, ignored lazy `?`), bracket classes with ranges and
# negation, and the escapes `\d \D \w \W \s \S \b \B \n \t \r \f \v` plus
# `\` before any punctuation. Patterns match bytes, so UTF-8 literals work as
# their byte sequences.
#
# Errors are raised as keywords (:unmatched-paren, :pattern-too-large, ...);
# see `error-message` for human-readable text.

(defn- new-set
  "A 256-entry boolean bitmap."
  []
  (array/new-filled 256 false))

(defn- set-range
  [s lo hi]
  (for i lo (+ hi 1)
    (put s i true))
  s)

(defn- set-union
  [dst src]
  (for i 0 256
    (when (src i) (put dst i true)))
  dst)

(defn- set-negate
  [s]
  (for i 0 256
    (put s i (not (s i))))
  s)

(defn- set-of-bytes
  [bytes]
  (def s (new-set))
  (each b bytes
    (put s b true))
  s)

(defn- ascii-alpha?
  [b]
  (or (and (>= b 65) (<= b 90))
      (and (>= b 97) (<= b 122))))

(defn- ascii-alnum?
  [b]
  (or (ascii-alpha? b) (and (>= b 48) (<= b 57))))

(defn- ascii-lower
  [b]
  (if (and (>= b 65) (<= b 90)) (+ b 32) b))

(defn- ascii-upper
  [b]
  (if (and (>= b 97) (<= b 122)) (- b 32) b))

(defn- class-name
  "Byte set for a class escape letter, or nil."
  [c]
  (cond
    (= c (chr "d")) (set-range (new-set) 48 57)
    (= c (chr "D")) (set-negate (set-range (new-set) 48 57))
    (= c (chr "w")) (let [s (new-set)]
                      (for b 0 256
                        (when (or (ascii-alnum? b) (= b 95)) (put s b true)))
                      s)
    (= c (chr "W")) (let [s (new-set)]
                      (for b 0 256
                        (when (or (ascii-alnum? b) (= b 95)) (put s b true)))
                      (set-negate s))
    (= c (chr "s")) (set-of-bytes [32 9 10 13 12 11])
    (= c (chr "S")) (set-negate (set-of-bytes [32 9 10 13 12 11]))
    nil))

(defn- is-punctuation
  [b]
  (and (>= b 0x21) (<= b 0x7e) (not (ascii-alnum? b))))

# --- AST ---------------------------------------------------------------------
# Nodes are tuples:
#   [:empty]                 the empty sequence
#   [:byte b]                a single byte
#   [:any]                   any byte except \n
#   [:set set]               an explicit byte set
#   [:cat [children...]]     concatenation
#   [:alt [children...]]     alternation
#   [:repeat node min max?]  repetition (max nil = unbounded)
#   [:assertion kind]        zero-width assertion (:bol :eol :word :not-word)

(defn- node-cat
  [children]
  (if (= 1 (length children)) (children 0) [:cat children]))

(defn- node-alt
  [children]
  (if (= 1 (length children)) (children 0) [:alt children]))

(def max-repeat 1000)
(def max-program 100000)

(def error-messages
  {:unmatched-paren "unmatched ')'"
   :unmatched-bracket "unmatched '['"
   :trailing-backslash "trailing backslash"
   :nothing-to-repeat "nothing to repeat"
   :invalid-repeat "invalid repetition count"
   :bad-range "invalid character range"
   :unsupported-escape "unsupported escape sequence"
   :unsupported-group "unsupported group syntax"
   :pattern-too-large "pattern is too large"
   :out-of-memory "out of memory"})

(defn error-message
  "Human-readable message for a compile error keyword."
  [err]
  (or (get error-messages err) (string err)))

# --- Parser -------------------------------------------------------------------

# Forward declarations for the mutually recursive parser functions.
(var parse-digits nil)
(var parse-braces nil)
(var parse-quantifier nil)
(var parse-atom nil)
(var parse-group nil)
(var parse-escape nil)
(var class-escape nil)
(var try-class-range nil)
(var parse-class nil)
(var parse-repeat nil)
(var parse-alt nil)
(var parse-cat nil)

# Like defn-, but assigns into a predeclared var so parse functions can
# reference each other regardless of definition order.
(defmacro- defn*
  [name & body]
  ~(set ,name (fn ,name ,;body)))


(defn- make-parser
  [pattern]
  @{:pattern pattern :pos 0})

(defn- peek
  [state &opt offset]
  (def i (+ (state :pos) (if offset offset 0)))
  (when (< i (length (state :pattern)))
    ((state :pattern) i)))

(defn- advance
  [state]
  (put state :pos (+ (state :pos) 1)))

(defn* parse-digits
  [state]
  (var n 0)
  (var digits 0)
  (var c (peek state))
  (while (and c (>= c (chr "0")) (<= c (chr "9")))
    (set n (+ (* n 10) (- c (chr "0"))))
    (when (> n 1000000) (set n 1000001))
    (++ digits)
    (advance state)
    (set c (peek state)))
  (when (> digits 0) (min n 1000001)))

(defn* parse-braces
  # Parses `{m}`, `{m,}`, `{,n}` or `{m,n}`. Returns nil when the braces do
  # not form a quantifier (so the caller can treat `{` as a literal). Raises
  # :invalid-repeat for well-formed but out-of-range counts.
  [state]
  [state]
  (advance state) # consume '{'
  (if (= (peek state) (chr "}"))
    nil
    (do
      (var min-ok true)
      (var min-n 0)
      (when (not= (peek state) (chr ","))
        (def m (parse-digits state))
        (if (nil? m)
          (set min-ok false)
          (set min-n m)))
      (if (not min-ok)
        nil
        (do
          (var max-n min-n)
          (when (= (peek state) (chr ","))
            (advance state)
            (if (= (peek state) (chr "}"))
              (set max-n nil)
              (do
                (def m (parse-digits state))
                (if (nil? m)
                  (set max-n :invalid)
                  (set max-n m)))))
          (cond
            (= max-n :invalid) nil
            (not= (peek state) (chr "}")) nil
            (do
              (advance state) # consume '}'
              (when (> min-n max-repeat) (error :invalid-repeat))
              (when (and max-n (> max-n max-repeat)) (error :invalid-repeat))
              (when (and max-n (< max-n min-n)) (error :invalid-repeat))
              {:min min-n :max max-n})))))))

(defn* parse-quantifier
  # Consumes a quantifier at the cursor, or returns nil and leaves the
  # position unchanged.
  [state]
  (def c (peek state))
  (cond
    (nil? c) nil
    (= c (chr "*")) (do (advance state) {:min 0 :max nil})
    (= c (chr "+")) (do (advance state) {:min 1 :max nil})
    (= c (chr "?")) (do (advance state) {:min 0 :max 1})
    (= c (chr "{")) (do
                      (def save (state :pos))
                      (def q (parse-braces state))
                      (when (nil? q) (put state :pos save))
                      q)
    nil))

(defn* parse-atom
  [state]
  (def c (peek state))
  (when (nil? c) (error :unmatched-paren))
  (cond
    (= c (chr "(")) (parse-group state)
    (= c (chr "[")) (parse-class state)
    (= c (chr ".")) (do (advance state) [:any])
    (= c (chr "^")) (do (advance state) [:assertion :bol])
    (= c (chr "$")) (do (advance state) [:assertion :eol])
    (= c (chr "\\")) (do (advance state) (parse-escape state false))
    (= c (chr "*")) (error :nothing-to-repeat)
    (= c (chr "+")) (error :nothing-to-repeat)
    (= c (chr "?")) (error :nothing-to-repeat)
    (= c (chr "{")) (do
                      # A brace that is not a valid quantifier is a literal.
                      (def save (state :pos))
                      (def q (parse-braces state))
                      (put state :pos save)
                      (if q
                        (error :nothing-to-repeat)
                        (do (advance state) [:byte (chr "{")])))
    (= c (chr ")")) (error :unmatched-paren)
    (do (advance state) [:byte c])))

(defn* parse-group
  [state]
  (advance state) # consume '('
  (when (= (peek state) (chr "?"))
    (advance state)
    (unless (= (peek state) (chr ":"))
      (error :unsupported-group))
    (advance state))
  (def inner (parse-alt state))
  (unless (= (peek state) (chr ")")) (error :unmatched-paren))
  (advance state)
  inner)

(defn* parse-escape
  [state in-class]
  (def c (peek state))
  (when (nil? c) (error :trailing-backslash))
  (advance state)

  (label done
    (def byte-map {(chr "n") 10 (chr "t") 9 (chr "r") 13
                   (chr "f") 12 (chr "v") 11})
    (when (get byte-map c)
      (return done [:byte (get byte-map c)]))

    (when (not in-class)
      (def assertion-map {(chr "b") :word (chr "B") :not-word
                          (chr "A") :bol (chr "Z") :eol})
      (when (get assertion-map c)
        (return done [:assertion (get assertion-map c)])))

    (when (and in-class (= c (chr "b")))
      (return done [:byte 8])) # backspace inside a class

    (def set (class-name c))
    (when set (return done [:set set]))

    (when (is-punctuation c) (return done [:byte c]))

    (error :unsupported-escape)))

(defn* class-escape
  [state]
  (def c (peek state))
  (when (nil? c) (error :trailing-backslash))
  (advance state)
  (label done
    (def byte-map {(chr "n") 10 (chr "t") 9 (chr "r") 13
                   (chr "f") 12 (chr "v") 11 (chr "b") 8})
    (when (get byte-map c)
      (return done {:byte (get byte-map c)}))
    (def set (class-name c))
    (when set (return done {:set set}))
    (when (is-punctuation c) (return done {:byte c}))
    (error :unsupported-escape)))

(defn* try-class-range
  # After consuming `lo`, consume `-x` when it forms a range and return the hi
  # byte, otherwise return nil and leave the cursor after `lo`.
  [state lo]
  (if (not= (peek state) (chr "-"))
    nil
    (let [next-c (peek state 1)]
      (cond
        (nil? next-c) nil
        (= next-c (chr "]")) nil
        (= next-c (chr "\\"))
        (do
          (def save (state :pos))
          (advance state) # consume '-'
          (advance state) # consume '\'
          (def item (class-escape state))
          (if (item :set)
            (do (put state :pos save) nil)
            (do
              (def hi (item :byte))
              (when (< hi lo) (error :bad-range))
              hi)))
        (do
          (advance state) # consume '-'
          (advance state) # consume endpoint
          (when (< next-c lo) (error :bad-range))
          next-c)))))

(defn* parse-class
  [state]
  (advance state) # consume '['
  (var negated false)
  (when (= (peek state) (chr "^"))
    (set negated true)
    (advance state))

  (def set (new-set))
  (var first true)
  (forever
    (def c (peek state))
    (when (nil? c) (error :unmatched-bracket))
    (when (and (= c (chr "]")) (not first))
      (advance state)
      (break))
    (def was-first first)
    (set first false)

    (if (= c (chr "\\"))
      (do
        (advance state) # consume '\'
        (def item (class-escape state))
        (if (item :set)
          (set-union set (item :set))
          (let [b (item :byte)
                hi (try-class-range state b)]
            (if hi
              (set-range set b hi)
              (put set b true)))))
      (do
        (advance state)
        # A leading '-' is a literal, not the start of a range.
        (if (and was-first (= c (chr "-")))
          (put set c true)
          (let [hi (try-class-range state c)]
            (if hi
              (set-range set c hi)
              (put set c true)))))))
  (when negated (set-negate set))
  [:set set])

(defn* parse-repeat
  [state]
  (def atom (parse-atom state))
  (def min-max (parse-quantifier state))
  (if (nil? min-max)
    atom
    (do
      # A trailing '?' makes the quantifier lazy; irrelevant for yes/no matching.
      (when (= (peek state) (chr "?")) (advance state))
      [:repeat atom (min-max :min) (min-max :max)])))

(defn* parse-alt
  [state]
  (def branches @[(parse-cat state)])
  (while (= (peek state) (chr "|"))
    (advance state)
    (array/push branches (parse-cat state)))
  (node-alt branches))

(defn* parse-cat
  [state]
  (def seq @[])
  (forever
    (def c (peek state))
    (when (or (nil? c) (= c (chr "|")) (= c (chr ")"))) (break))
    (array/push seq (parse-repeat state)))
  (node-cat seq))

(defn parse
  "Parse PATTERN into an AST. Raises a keyword error on invalid patterns."
  [pattern]
  (def state (make-parser pattern))
  (def root (parse-alt state))
  (when (< (state :pos) (length pattern))
    (error :unmatched-paren))
  root)

(defn escape
  "Quote PATTERN bytes so the result matches exactly those bytes."
  [bytes]
  (def out @"")
  (each b bytes
    (when (string/find (string/from-bytes b) "\\^$.|?*+()[]{}")
      (buffer/push-byte out (chr "\\")))
    (buffer/push-byte out b))
  (string out))

(defn- fold-case-node
  [node]
  (case (node 0)
    :byte (let [b (node 1)]
            (if (ascii-alpha? b)
              (let [s (new-set)]
                (put s b true)
                (put s (ascii-lower b) true)
                (put s (ascii-upper b) true)
                [:set s])
              node))
    :set (let [folded (array/slice (node 1))]
           (for b 0 256
             (when ((node 1) b)
               (when (ascii-alpha? b)
                 (put folded (ascii-lower b) true)
                 (put folded (ascii-upper b) true))))
           [:set folded])
    :cat [:cat (map fold-case-node (node 1))]
    :alt [:alt (map fold-case-node (node 1))]
    :repeat [:repeat (fold-case-node (node 1)) (node 2) (node 3)]
    node))

(defn- literal-node
  [bytes]
  (if (= 0 (length bytes))
    [:empty]
    (node-cat (map |(tuple :byte $) bytes))))

(defn- wrap-whole
  [node]
  [:cat [[:assertion :bol] node [:assertion :eol]]])

# --- Compiler: AST -> Thompson NFA program -----------------------------------

(var compile-repeat nil)
# Instructions are tuples:
#   [:set set out-pc]     pc advances on a matching byte
#   [:split a b]          epsilon branches
#   [:jmp target]         unconditional jump
#   [:assertion kind out-pc]
#   [:match]

(defn- push-inst
  [prog inst]
  (when (>= (length prog) max-program)
    (error :pattern-too-large))
  (array/push prog inst)
  (- (length prog) 1))

(defn- patch
  [prog pc target]
  (def inst (prog pc))
  (case (inst 0)
    :jmp (put prog pc [:jmp target])
    :set (put prog pc [:set (inst 1) target])
    :assertion (put prog pc [:assertion (inst 1) target])
    :split (if (nil? (inst 1))
             (put prog pc [:split target (inst 2)])
             (put prog pc [:split (inst 1) target]))))

(defn- compile-node
  [prog node]
  (case (node 0)
    :empty (let [pc (push-inst prog [:jmp nil])]
             @{:start pc :outs @[pc]})
    :byte (compile-node prog [:set (set-of-bytes [(node 1)])])
    :any (let [s (new-set)]
           (for i 0 256 (put s i true))
           (put s 10 false)
           (compile-node prog [:set s]))
    :set (let [pc (push-inst prog [:set (node 1) nil])]
           @{:start pc :outs @[pc]})
    :assertion (let [pc (push-inst prog [:assertion (node 1) nil])]
                 @{:start pc :outs @[pc]})
    :cat (let [children (node 1)]
           (if (= 0 (length children))
             (compile-node prog [:empty])
             (do
               (var frag (compile-node prog (children 0)))
               (for i 1 (length children)
                 (def right (compile-node prog (children i)))
                 (each out (frag :outs) (patch prog out (right :start)))
                 (set frag @{:start (frag :start) :outs (right :outs)}))
               frag)))
    :alt (let [children (node 1)]
           (if (= 1 (length children))
             (compile-node prog (children 0))
             (do
               (var frag (compile-node prog (children 0)))
               (for i 1 (length children)
                 (def right (compile-node prog (children i)))
                 (def split-pc (push-inst prog [:split nil nil]))
                 (put prog split-pc [:split (frag :start) (right :start)])
                 (set frag @{:start split-pc
                            :outs (array/concat (array/slice (frag :outs))
                                                (right :outs))}))
               frag)))
    :repeat (compile-repeat prog (node 1) (node 2) (node 3))
    (error :bad-node)))

(defn* compile-repeat
  [prog node min max]
  (var frag nil)
  # Required copies.
  (for i 0 min
    (def copy (compile-node prog node))
    (if frag
      (do
        (each out (frag :outs) (patch prog out (copy :start)))
        (put frag :outs (copy :outs)))
      (set frag copy)))

  (if (nil? max)
    (do
      # Unbounded: one more copy wrapped in a star.
      (def body (compile-node prog node))
      (def split-pc (push-inst prog [:split (body :start) nil]))
      (each out (body :outs) (patch prog out split-pc))
      (def star @{:start split-pc :outs @[split-pc]})
      (if frag
        (do
          (each out (frag :outs) (patch prog out split-pc))
          (put frag :outs (star :outs)))
        (set frag star)))
    (do
      (when (< max min) (error :invalid-repeat))
      # Optional copies.
      (var optional-count (- max min))
      (var tail nil)
      (while (> optional-count 0)
        (def copy (compile-node prog node))
        (def split-pc (push-inst prog [:split (copy :start) nil]))
        (def f @{:start split-pc
                 :outs (array/concat @[split-pc] (copy :outs))})
        (if tail
          (do
            (each out (f :outs) (patch prog out (tail :start)))
            (put tail :start (f :start)))
          (set tail f))
        (-- optional-count))
      (when tail
        (if frag
          (do
            (each out (frag :outs) (patch prog out (tail :start)))
            (put frag :outs (tail :outs)))
          (set frag tail)))))

  (or frag
      (let [pc (push-inst prog [:jmp nil])]
        @{:start pc :outs @[pc]})))


# --- Matching: Thompson NFA simulation ----------------------------------------

(defn- is-word-byte
  [b]
  (or (ascii-alnum? b) (= b 95)))

(defn- assertion-holds?
  [kind pos text]
  (def len (length text))
  (case kind
    :bol (= pos 0)
    :eol (= pos len)
    :word (let [prev-word (and (> pos 0) (is-word-byte (get text (- pos 1))))
                next-word (and (< pos len) (is-word-byte (get text pos)))]
            (not= (if prev-word true false) (if next-word true false)))
    :not-word (let [prev-word (and (> pos 0) (is-word-byte (get text (- pos 1))))
                    next-word (and (< pos len) (is-word-byte (get text pos)))]
                (= (if prev-word true false) (if next-word true false)))))

# On-stack thread addition shared by the initial seed and the per-position
# "search" injection. `list` is @{:items array :n int}; gen marks instructions
# seen this pass so each pc enters the list at most once.
(defn- add-thread
  [prog marks gen stack list start-pc pos text]
  (var sp 1)
  (put stack 0 start-pc)
  (var added 0)
  (while (> sp 0)
    (-- sp)
    (def pc (stack sp))
    (when (not= (marks pc) gen)
      (put marks pc gen)
      (++ added)
      (def inst (prog pc))
      (case (inst 0)
        :jmp (do (put stack sp (inst 1)) (++ sp))
        :split (do (put stack sp (inst 1))
                   (put stack (+ sp 1) (inst 2))
                   (+= sp 2))
        :assertion (when (assertion-holds? (inst 1) pos text)
                     (put stack sp (inst 2))
                     (++ sp))
        (do
          (put (list :items) (list :n) pc)
          (put list :n (+ (list :n) 1))))))
  added)

(defn- make-list
  [cap]
  @{:items (array/new-filled cap 0) :n 0})

(defn- make-matcher
  [prog start]
  (def n (length prog))
  (def state
    @{:prog prog
      :start start
      :marks (array/new-filled n 0)
      :stack (array/new-filled (+ (* n 2) 1) 0)
      :clist nil
      :nlist nil
      :gen 0
      :steps 0})
  (defn- is-match
    [text]
    (def prog (state :prog))
    (def marks (state :marks))
    (def stack (state :stack))
    (def clist (state :clist))
    (def nlist (state :nlist))
    (put state :gen (if (= (state :gen) 4294967295) 1 (+ (state :gen) 1)))
    (var gen (state :gen))

    (put clist :n 0)
    (def steps0 (add-thread prog marks gen stack clist (state :start) 0 text))
    (put state :steps (+ (state :steps) steps0))

    (var pos 0)
    (def text-len (length text))
    (var result false)
    (var done false)
    (while (not done)
      (def citems (clist :items))
      (def cn (clist :n))
      (var i 0)
      (while (and (< i cn) (not done))
        (when (= :match ((prog (citems i)) 0))
          (set result true)
          (set done true))
        (set i (+ i 1)))
      (when done (break))
      (when (= pos text-len) (break))

      (set gen (if (= gen 4294967295) 1 (+ gen 1)))
      (put nlist :n 0)
      (def b (get text pos))
      (var i 0)
      (while (< i cn)
        (def pc (citems i))
        (def inst (prog pc))
        (when (and (= (inst 0) :set) ((inst 1) b))
          (def s (add-thread prog marks gen stack nlist (inst 2) (+ pos 1) text))
          (put state :steps (+ (state :steps) s)))
        (set i (+ i 1)))

      # Swap clist/nlist.
      (def tmp-items (clist :items))
      (put clist :items (nlist :items))
      (put clist :n (nlist :n))
      (put nlist :items tmp-items)
      (put nlist :n 0)

      (set pos (+ pos 1))

      # Search: a match may start at any position.
      (def s (add-thread prog marks gen stack clist (state :start) pos text))
      (put state :steps (+ (state :steps) s)))
    (put state :gen gen)
    result)
  (put state :clist (make-list (+ n 1)))
  (put state :nlist (make-list (+ n 1)))
  (put state :is-match is-match)
  state)

(defn compile
  "Compile PATTERN into a matcher object. Options:
     :case-insensitive  fold ASCII case
     :literal           treat PATTERN as a literal string
     :whole             anchor the match at both ends
   Raises a keyword error on invalid patterns."
  [pattern &opt opts]
  (def options (or opts {}))
  (var root
    (if (options :literal)
      (literal-node pattern)
      (parse pattern)))
  (when (options :case-insensitive)
    (set root (fold-case-node root)))
  (when (options :whole)
    (set root (wrap-whole root)))

  (def prog @[])
  (def frag (compile-node prog root))
  (def match-pc (push-inst prog [:match]))
  (each out (frag :outs) (patch prog out match-pc))

  (make-matcher prog (frag :start)))

(defn matches?
  "Test whether the matcher matches TEXT."
  [re text]
  ((re :is-match) text))

(defn match-steps
  "Number of VM instruction inspections performed by the last match.
  Exposed for tests; not part of the stable API."
  [re]
  (re :steps))
