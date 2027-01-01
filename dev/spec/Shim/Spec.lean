import Shim.Model
import Shim.Blocks
import Shim.Ops

/-!
# What the shim promises

The only file a person has to review. Each statement takes the shim as a parameter, so
`Proofs/` proves it of `shim` and `Controls.lean` refutes it of a broken variant.
A change here needs a commit whose message has a line `Spec-change: <why>`.
-/

namespace Shim

/-- The replica is at the hub's cursor with the hub's document. -/
def Synced (s : Sys) : Prop :=
  s.client.replica.epoch = some s.hub.epoch ∧ s.client.replica.seq = s.hub.seq ∧
    s.client.replica.doc = s.hub.doc

/-- The replica holds a document the hub stood at, under that cursor; or it holds nothing yet. -/
def Faithful (s : Sys) : Prop :=
  match s.client.replica.epoch with
  | none => s.client.replica = .fresh
  | some e => (e, s.client.replica.seq, s.client.replica.doc) ∈ s.hub.seen

def deltaKinds : List Kind := [.deltaSet, .deltaAppend, .deltaAdd, .deltaRemove]

/-- The client listed the four delta kinds (or no kinds at all). -/
def TakesDeltas (c : Caps) : Prop := ∀ k ∈ deltaKinds, c.listed k

/-- The delta after `n` is still in the ring, or there is none. -/
def InRing (h : Hub) (n : Nat) : Prop := n = h.seq ∨ ∃ d, (n + 1, d) ∈ h.ring

/-- (1) A client is sent only kinds it listed, or base kinds. -/
def SendsOnlyListed (I : Impl) : Prop :=
  ∀ c l c' out, I.send c l = (c', some out) → c.listed out.kind ∨ out.kind.level = .base

/-- What the client is sent of `ls`, in order. -/
def sendAll (I : Impl) (c : Caps) : List Line → List Line
  | [] => []
  | l :: ls => (I.send c l).2.toList ++ sendAll I (I.send c l).1 ls

/-- (2) After a `hello`, a client is sent at most one notice about a kind, whatever the hub sends
(the hub's own lines are never notices: only `send` makes one). -/
def NoticesOnce (I : Impl) : Prop :=
  ∀ kinds ls k, (∀ l ∈ ls, l.kind ≠ .notice) →
    (sendAll I (hello kinds) ls).count (.notice k) ≤ 1

/-- (3) A joined client that is in sync and takes snapshots and deltas is in sync after any event. -/
def FeedKeepsSynced (I : Impl) : Prop :=
  ∀ s, s.client.joined = true → s.client.caps.listed .snapshot → TakesDeltas s.client.caps →
    Synced s →
    (∀ d, Synced (step I s (.feed d))) ∧ (∀ ds, Synced (step I s (.restart ds)))

/-- (4) In any state the shim can reach, a client whose cursor is in the hub's epoch and still in
the ring is in sync after a `hello` with that cursor, from deltas alone. -/
def CatchUpSyncs (I : Impl) : Prop :=
  ∀ ringSize steps kinds e n,
    (run I ringSize steps).client.replica.cursor = some (e, n) →
    e = (run I ringSize steps).hub.epoch → InRing (run I ringSize steps).hub n →
    TakesDeltas (hello kinds) →
    Synced (step I (run I ringSize steps) (.hello kinds (some (e, n))))

/-- (5) No silent divergence: in any state the shim can reach, whatever the client listed or
asked, its replica is faithful. -/
def NoSilentDivergence (I : Impl) : Prop :=
  ∀ ringSize steps, Faithful (run I ringSize steps)

end Shim

/-! ## The blocks: pruning, `blocks_base` and held history (`Blocks.lean`) -/

namespace Shim.Blocks

/-- `bs` has as many blocks as `doc`, and from index `b` on each is `doc`'s. -/
def Agrees (bs : List (Option Nat)) (doc : List Nat) (b : Nat) : Prop :=
  bs.length = doc.length ∧ ∀ j w, b ≤ j → doc[j]? = some w → bs[j]? = some (some w)

/-- The replica is live at the hub's epoch and `seq`, and agrees with the hub's document from the
base of its snapshot on. -/
def InSync (s : Sys) : Prop :=
  match s.rep with
  | .live h n b => h.epoch = s.hub.epoch ∧ n = s.hub.seq ∧ Agrees h.blocks s.hub.doc b
  | .waiting _ => False

/-- A live replica agrees, from its base on, with a document the hub stood at under its cursor. -/
def Faithful (s : Sys) : Prop :=
  match s.rep with
  | .live h n b => ∃ doc, (h.epoch, n, doc) ∈ s.hub.seen ∧ Agrees h.blocks doc b
  | .waiting _ => True

/-- The replica holds block `i` of the hub's epoch, with the hub's content `v`. -/
def Holds (s : Sys) (i v : Nat) : Prop :=
  s.hub.doc[i]? = some v ∧
    match s.rep.held with
    | some h => h.epoch = s.hub.epoch ∧ h.blocks[i]? = some (some v)
    | none => False

/-- The replica took every delta the hub sent: live at the hub's epoch and `seq`. -/
def Current (s : Sys) : Prop :=
  match s.rep with
  | .live h n _ => h.epoch = s.hub.epoch ∧ n = s.hub.seq
  | .waiting _ => False

/-- The step leaves block `i` and the epoch alone (a loss, a replay, a prune or a snapshot may come). -/
def Step.Keeps (i : Nat) : Step → Prop
  | .set j _ _ => j ≠ i
  | .restart .. => False
  | _ => True

/-- (6) Held history is kept: a block the replica holds, current, with the hub's content stays held
with it whatever comes, prunes, windowed snapshots, losses, replays and resyncs included, as long
as the hub does not change that block or start a new epoch. -/
def HeldHistoryKept (I : Impl) : Prop :=
  ∀ steps more i v, Current (run I steps) → Holds (run I steps) i v →
    (∀ st ∈ more, st.Keeps i) → Holds (run I (steps ++ more)) i v

/-- (7) One resync: in any state the replica can reach, it has asked for one snapshot since it took
one if it is waiting, and for none if it is live; and the next snapshot puts it in sync. -/
def OneResync (I : Impl) : Prop :=
  ∀ steps, (run I steps).asks = (match (run I steps).rep with | .live .. => 0 | .waiting _ => 1) ∧
    ∀ cut, InSync (step I (run I steps) (.snapshot cut))

/-- (8) No silent divergence with absolute block indices: whatever is lost or replayed, a live
replica agrees from its base on with a document the hub stood at under its cursor. -/
def NoSilentDivergenceFromBase (I : Impl) : Prop :=
  ∀ steps, Faithful (run I steps)

end Shim.Blocks

/-! ## Ops: input to an owner, by id (`Ops.lean`) -/

namespace Shim.Ops

/-- (9) The owner acts on an op at most once, whatever is lost, duplicated, replayed on a new
connection or after a restart of the editor. -/
def AppliedOnce (I : Impl) : Prop :=
  ∀ steps, (run I steps).owner.applied.Nodup

/-- (10) A refused op leaves the client's view as if it had never been made: the view is the ops
made that were not refused, in order (which is the view of the run without that op), and the
owner did not act on it. -/
def RefusedUndone (I : Impl) : Prop :=
  ∀ steps, (run I steps).client.view = shown (run I steps).client.ops ∧
    ∀ x, (run I steps).client.status x = some .refused → x ∉ (run I steps).owner.applied

/-- (11) Nothing is lost, and nothing claimed: every op the client made is still in its records,
across restarts and new connections; settled means the owner acted on it, refused means the owner
refused it, and pending means the user still sees it. -/
def NothingLost (I : Impl) : Prop :=
  ∀ steps x, x ∈ (run I steps).made →
    match (run I steps).client.status x with
    | some .settled => x ∈ (run I steps).owner.applied
    | some .refused => (run I steps).owner.verdict x = some false
    | some .pending => x ∈ (run I steps).client.view
    | none => False

/-- (12) A new connection sends each pending op once more, and nothing else. -/
def ReplaysOnce (I : Impl) : Prop :=
  ∀ steps x, (step I (run I steps) .reconnect).up.count x =
    (run I steps).up.count x + if (run I steps).client.status x = some .pending then 1 else 0

end Shim.Ops
