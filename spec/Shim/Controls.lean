import Shim.Spec

/-!
# Controls

Each statement of `Spec.lean` is refuted here of a shim with one part broken, so a statement that
would hold of anything shows up. (5) has no invented variant: its control is the shim as it was
before delta lines carried their epoch.
-/

namespace Shim.Control

instance (s : Sys) : Decidable (Synced s) := by unfold Synced; infer_instance
instance (c : Caps) : Decidable (TakesDeltas c) := by unfold TakesDeltas; infer_instance
instance (s : Sys) : Decidable (Faithful s) := by unfold Faithful; split <;> infer_instance

/-- Sends every line, listed or not. -/
def sendAnything (c : Caps) (l : Line) : Caps × Option Line := (c, some l)

theorem sendsOnlyListed : ¬ SendsOnlyListed { shim with send := sendAnything } :=
  fun h => absurd (h (hello (some [])) .ack _ _ rfl) (by decide)

/-- Forgets that it told the client. -/
def sendForgetful (c : Caps) (l : Line) : Caps × Option Line := (c, (send c l).2)

theorem noticesOnce : ¬ NoticesOnce { shim with send := sendForgetful } :=
  fun h => absurd (h (some []) [.ack, .ack] .ack (by decide)) (by decide)

/-- Numbers the line with the `seq` before the delta. -/
def pushStale (h : Hub) (d : Delta) : Hub × Line := ((push h d).1, .delta h.epoch h.seq d)

theorem feedKeepsSynced : ¬ FeedKeepsSynced { shim with push := pushStale } :=
  fun h => absurd
    ((h (run shim 4 [.hello none none]) (by decide) (by decide) (by decide) (by decide)).1 ⟨.set, 1⟩)
    (by decide)

/-- Leaves out the first delta after the cursor. -/
def catchUpSkips (h : Hub) : Option (Nat × Nat) → List Line
  | some (e, n) =>
    (catchUp h (some (e, n))).filter fun l => match l with
      | .delta _ m _ => n + 1 < m
      | _ => true
  | none => catchUp h none

/-- A client that took the snapshot but not the next delta, then lists the deltas and asks from its cursor. -/
theorem catchUpSyncs : ¬ CatchUpSyncs { shim with catchUp := catchUpSkips } :=
  fun h => absurd
    (h 4 [.hello (some [.snapshot]) none, .feed ⟨.set, 1⟩] (some deltaKinds) 0 0
      (by decide) (by decide) (Or.inr ⟨⟨.set, 1⟩, by decide⟩) (by decide))
    (by decide)

/-- The trace of tracker item 325: a client in sync says `hello` again without `snapshot`, the
session restarts (it gets a notice, no snapshot), and the first delta of the new epoch has the
`seq` it expects, so it is applied to the old document without an error. -/
def divergence : List Step :=
  [.hello none none, .hello (some deltaKinds) (some (0, 0)), .restart [⟨.set, 1⟩], .feed ⟨.add, 2⟩]

theorem noSilentDivergence : ¬ NoSilentDivergence shimNoEpoch :=
  fun h => absurd (h 4 divergence) (by decide)

/-- The same trace is caught now: the delta is refused, which is the client's signal to resync. -/
theorem divergence_caught :
    (run shim 4 divergence).client.gaps = 1 ∧ Faithful (run shim 4 divergence) := by decide

end Shim.Control

/-! ## Controls of the promises about blocks -/

namespace Shim.Blocks.Control

instance (st : Step) (i : Nat) : Decidable (st.Keeps i) := by
  cases st <;> unfold Step.Keeps <;> infer_instance
instance (s : Sys) (i v : Nat) : Decidable (Holds s i v) := by
  unfold Holds; split <;> infer_instance
instance (s : Sys) : Decidable (Current s) := by unfold Current; split <;> infer_instance

/-- `Replica::take` of the daemon and `neomoon-shim--snapshot` of today's Emacs: a snapshot
replaces the whole document, so nothing is held below its base. -/
def takeReplaces (r : Rep) : Line → Rep × Bool
  | .snapshot e n b bs => (.live ⟨e, merge none e b bs⟩ n b, false)
  | l => take r l

/-- A replica in sync with blocks 0 and 1 ... -/
def held : List Step := [.snapshot 0, .append 1 false, .append 2 false]

/-- ... then the hub prunes block 0 and answers a resync: the snapshot's base is 1. -/
def pruned : List Step := [.prune 1, .snapshot 0]

/-- ... or the next snapshot is a windowed one (a reconnect) that leaves out block 0. -/
def windowed : List Step := [.snapshot 1]

/-- Today's bug: a snapshot after a prune loses block 0, which the hub never changed. -/
theorem heldHistoryKept : ¬ HeldHistoryKept { take := takeReplaces } :=
  fun h => absurd (h held pruned 0 1 (by decide) (by decide) (by decide)) (by decide)

/-- The same of a windowed snapshot, and the shim as it is to be keeps the block in both. -/
theorem windowed_loses :
    ¬ Holds (run { take := takeReplaces } (held ++ windowed)) 0 1 ∧
      Holds (run blocks (held ++ pruned)) 0 1 ∧ Holds (run blocks (held ++ windowed)) 0 1 := by
  decide

/-- Asks again for every delta that comes while it waits (`neomoon-shim--delta` without its
`conn-awaiting` check). -/
def takeAsksAgain (r : Rep) : Line → Rep × Bool
  | .delta e n p =>
    match r with
    | .waiting h => (.waiting h, true)
    | _ => take r (.delta e n p)
  | l => take r l

theorem oneResync : ¬ OneResync { take := takeAsksAgain } :=
  fun h => absurd (h [.append 1 false]).1 (by decide)

/-- Takes a snapshot's blocks from index 0, so a delta's absolute index lands `base` too far. -/
def takeUnshifted (r : Rep) : Line → Rep × Bool
  | .snapshot e n b bs => (.live ⟨e, bs.map some⟩ n b, false)
  | l => take r l

def unshifted : List Step := [.append 1 false, .append 2 false, .prune 1, .snapshot 0]

theorem noSilentDivergenceFromBase : ¬ NoSilentDivergenceFromBase { take := takeUnshifted } := by
  intro h
  have h1 := h unshifted
  rw [show run { take := takeUnshifted } unshifted =
      ⟨⟨0, 2, [1, 2], 1, [(0, 2, ⟨1, 2⟩), (0, 1, ⟨0, 1⟩)], [(0, 2, [1, 2]), (0, 1, [1]), (0, 0, [])]⟩,
        .live ⟨0, [some 2]⟩ 2 1, 0⟩ by decide] at h1
  obtain ⟨doc, hm, hl, -⟩ := h1
  simp at hm
  subst hm
  simp at hl

end Shim.Blocks.Control

/-! ## Controls of the promises about ops -/

namespace Shim.Ops.Control

/-- An owner that keeps no ids: it acts on every line that reaches it. -/
def takeForgets (o : Owner) (x : Nat) (ok : Bool) : Owner × Bool :=
  (⟨(x, ok) :: o.answered, if ok then o.applied ++ [x] else o.applied⟩, ok)

/-- The owner acts, its ack is lost with the link, and the new connection sends the op again. -/
def replayed : List Step := [.act 0, .deliver 0 true, .reconnect, .deliver 0 true]

theorem appliedOnce : ¬ AppliedOnce { ops with take := takeForgets } :=
  fun h => absurd (h replayed) (by decide)

/-- What `neomoon-widget--pending-p` did (gone since P2): a refused record still counted as
waiting, so the button stayed pressed. -/
def ackKeepsView (c : Client) (x : Nat) (ok : Bool) : Client :=
  if c.status x = some .pending then
    ⟨setStatus c.ops x (if ok then .settled else .refused), c.view, c.inflight.erase x⟩
  else { c with inflight := c.inflight.erase x }

def refusedOnce : List Step := [.act 0, .deliver 0 false, .ack 0]

theorem refusedUndone : ¬ RefusedUndone { ops with ack := ackKeepsView } :=
  fun h => absurd (h refusedOnce).1 (by decide)

/-- `neomoon-op-restore` for every op but a say: what was in flight has failed. -/
def restartFails (c : Client) : Client :=
  let ops := c.ops.map fun p => if p.2 = .pending then (p.1, .refused) else p
  ⟨ops, shown ops, []⟩

/-- The owner acts and the editor stops before the ack comes: the op shows as refused. -/
def actedThenStopped : List Step := [.act 0, .deliver 0 true, .restart]

theorem nothingLost : ¬ NothingLost { ops with restart := restartFails } := by
  intro h
  have h1 := h actedThenStopped 0 (by decide)
  simp only [show (run { ops with restart := restartFails } actedThenStopped).client.status 0 =
    some .refused from by decide] at h1
  exact absurd h1 (by decide)

/-- `neomoon-shim-retry` (a wake from sleep): the link is opened again without failing the old
connection's acks, so what was in flight stays in flight and is never sent again. -/
def reconnectKeeps (c : Client) : Client × List Nat :=
  let sent := c.pending.filter (· ∉ c.inflight)
  ({ c with inflight := c.inflight ++ sent }, sent)

theorem replaysOnce : ¬ ReplaysOnce { ops with reconnect := reconnectKeeps } :=
  fun h => absurd (h [.act 0, .lose 0] 0) (by decide)

end Shim.Ops.Control
