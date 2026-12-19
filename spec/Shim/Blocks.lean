/-!
# The blocks of the session document: pruning, `blocks_base` and the replica's held history

The second half of the shim's model (`Model.lean` is the first). There a document is the list of
deltas applied to it; here it is what pruning and `blocks_base` are about: a list of blocks, each
at an absolute index that never changes. The hub (`session/shim.rs`) holds the blocks from
`dropped` on (`Inner::prune`), sends a snapshot whose blocks start at `blocks_base`
(`Inner::snapshot_window`), and every delta names its block by the absolute index.

The replica is the one Neomoon's Emacs is to follow (`neomoon-link.el`; tracker 510): one state, live
or waiting for a snapshot, never both. A snapshot keeps the blocks of the same epoch the replica
held below its base, so history survives a prune, a windowed snapshot and a resync. `Replica::take`
of the daemon and today's Emacs replace the whole document instead: `Controls.lean` has that
variant (`takeReplaces`) and the trace that loses a block.

Left out: what a block is (a number), the turns, deltas that are not about a block (they only move
`seq`, as in `Model.lean`), the ring and `hello` (the cursor and the catch-up are `Model.lean`'s),
and the content of a restart (the fold may change any block the hub holds).
-/

namespace Shim.Blocks

/-- A change to the block at absolute index `i`: it becomes `v`, or is new when `i` is the next
index. A delta's `path` (`/blocks/<i>/...`) and value. -/
structure Put where
  i : Nat
  v : Nat
  deriving DecidableEq, Repr

/-- The document after the change. -/
def Put.on (p : Put) (doc : List Nat) : List Nat :=
  if p.i < doc.length then doc.set p.i p.v else doc ++ [p.v]

inductive Line where
  /-- The blocks from `base` (`blocks_base`) to the end. -/
  | snapshot (epoch seq base : Nat) (blocks : List Nat)
  | delta (epoch seq : Nat) (p : Put)
  deriving DecidableEq, Repr

/-! ## The hub -/

structure Hub where
  epoch : Nat
  seq : Nat
  /-- Every block by its absolute index. The daemon holds those from `dropped` on
  (`state.dropped`, `state.blocks`); the ones below are only here, so the promises can name them. -/
  doc : List Nat
  dropped : Nat
  /-- Not in the Rust: every delta it sent (epoch, seq, change), newest first, for `Step.replay`. -/
  sent : List (Nat × Nat × Put)
  /-- Not in the Rust: every (epoch, seq, document) it stood at. -/
  seen : List (Nat × Nat × List Nat)
  deriving DecidableEq, Repr

def Hub.init : Hub := ⟨0, 0, [], 0, [], [(0, 0, [])]⟩

/-- `Inner::snapshot_window`: the blocks from `dropped + cut` on (`cut` is `base_of(window)`, so
also the full snapshot leaves out the blocks the next prune drops). -/
def Hub.snapshot (h : Hub) (cut : Nat) : Line :=
  let b := min (h.dropped + cut) h.doc.length
  .snapshot h.epoch h.seq b (h.doc.drop b)

/-- The loop body of `Hub::feed`: the change gets the next `seq` and is sent. -/
def Hub.put (h : Hub) (p : Put) : Hub × Line :=
  let seq := h.seq + 1
  let doc := p.on h.doc
  ({ h with seq, doc, sent := (h.epoch, seq, p) :: h.sent, seen := (h.epoch, seq, doc) :: h.seen },
    .delta h.epoch seq p)

/-- `Inner::prune`: the oldest `k` blocks it holds are dropped. Nothing is sent. -/
def Hub.prune (h : Hub) (k : Nat) : Hub := { h with dropped := min (h.dropped + k) h.doc.length }

/-- `Hub::feed` of a `shim_restart`: a new epoch, `seq` 0, and the fold may change any block the hub
holds (`fresh` is what it holds after). -/
def Hub.restart (h : Hub) (fresh : List Nat) : Hub :=
  let doc := h.doc.take h.dropped ++ fresh
  { h with epoch := h.epoch + 1, seq := 0, doc, seen := (h.epoch + 1, 0, doc) :: h.seen }

/-! ## The replica -/

/-- What a replica holds of one epoch: the blocks by absolute index, `none` for one it does not
hold (below every snapshot it took: a placeholder the view fills from `get turn`). -/
structure Held where
  epoch : Nat
  blocks : List (Option Nat)
  deriving DecidableEq, Repr

/-- The replica: live at a cursor, or waiting for the snapshot it asked for with what it held. -/
inductive Rep where
  /-- `base`: the `blocks_base` of the last snapshot it took. -/
  | live (h : Held) (seq base : Nat)
  /-- `none`: it never held anything (its `hello` is the request). -/
  | waiting (held : Option Held)
  deriving DecidableEq, Repr

def Rep.held : Rep → Option Held
  | .live h _ _ => some h
  | .waiting h => h

/-- A snapshot of epoch `e` at base `b`: the blocks held below `b` if of the same epoch, then the
snapshot's. -/
def merge (held : Option Held) (e b : Nat) (bs : List Nat) : List (Option Nat) :=
  let kept (j : Nat) : Option Nat := match held with
    | some h => if h.epoch = e then (h.blocks[j]?).getD none else none
    | none => none
  (List.range b).map kept ++ bs.map some

/-- One line into the replica: the new state, and whether it asks for a snapshot. -/
def take (r : Rep) : Line → Rep × Bool
  | .snapshot e n b bs => (.live ⟨e, merge r.held e b bs⟩ n b, false)
  | .delta e n p =>
    match r with
    | .waiting _ => (r, false)
    | .live h seq base =>
      if h.epoch ≠ e then (.waiting (some h), true)
      else if n ≤ seq then (r, false)
      else if n ≠ seq + 1 then (.waiting (some h), true)
      else match h.blocks[p.i]? with
        | some (some _) => (.live { h with blocks := h.blocks.set p.i (some p.v) } n base, false)
        | some none => (.live h n base, false)
        | none =>
          if p.i = h.blocks.length then (.live { h with blocks := h.blocks ++ [some p.v] } n base, false)
          else (.waiting (some h), true)

/-! ## The whole: a hub, one replica, and a network that loses and replays lines -/

structure Sys where
  hub : Hub
  rep : Rep
  /-- The snapshots it asked for since it took one. -/
  asks : Nat
  deriving DecidableEq, Repr

/-- The replica has said `hello`: one request. -/
def Sys.init : Sys := ⟨.init, .waiting none, 1⟩

/-- The part a variant may swap (`Controls.lean`). -/
structure Impl where
  take : Rep → Line → Rep × Bool

def blocks : Impl := ⟨take⟩

def deliver (I : Impl) (s : Sys) (l : Line) : Sys :=
  let (rep, ask) := I.take s.rep l
  let asks := match l with
    | .snapshot .. => 0
    | .delta .. => if ask then s.asks + 1 else s.asks
  { s with rep, asks }

inductive Step where
  /-- The fold made a new block; `lost`: its line never reaches the replica (a gap). -/
  | append (v : Nat) (lost : Bool)
  /-- The fold changed block `i` (nothing when the hub does not hold it). -/
  | set (i v : Nat) (lost : Bool)
  | prune (k : Nat)
  | restart (fresh : List Nat) (cut : Nat)
  /-- The hub sends a snapshot: the answer to a request, to a `hello` or to the fill after a
  windowed one. -/
  | snapshot (cut : Nat)
  /-- The `k`th delta the hub sent (newest first) arrives again: a duplicate, or a late one. -/
  | replay (k : Nat)
  deriving DecidableEq, Repr

def Sys.put (I : Impl) (s : Sys) (p : Put) (lost : Bool) : Sys :=
  let (hub, l) := s.hub.put p
  if lost then { s with hub } else deliver I { s with hub } l

def step (I : Impl) (s : Sys) : Step → Sys
  | .append v lost => s.put I ⟨s.hub.doc.length, v⟩ lost
  | .set i v lost => if s.hub.dropped ≤ i ∧ i < s.hub.doc.length then s.put I ⟨i, v⟩ lost else s
  | .prune k => { s with hub := s.hub.prune k }
  | .restart fresh cut =>
    let hub := s.hub.restart fresh
    deliver I { s with hub } (hub.snapshot cut)
  | .snapshot cut => deliver I s (s.hub.snapshot cut)
  | .replay k =>
    match s.hub.sent[k]? with
    | some (e, n, p) => deliver I s (.delta e n p)
    | none => s

def run (I : Impl) (steps : List Step) : Sys := steps.foldl (step I) .init

end Shim.Blocks
