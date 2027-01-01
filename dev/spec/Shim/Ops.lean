/-!
# Ops: a client's input to the owner of a document, by id

The third part of the shim's model (`Model.lean` follows a document, `Blocks.lean` its blocks).
Here the client acts on state someone else owns: a say, a permission answer, a stop, a click.
Each action is an op with an id (`neomoon-op-send` of `neomoon-link.el`): applied to the
client's view at once and pending (a record in `ui/ops`, kept across a restart), then settled by
the owner's ack or refused, which takes it out of the view again and shows why where it happened.
The owner acts on an id once and answers a seen id with its first ack (`ACKS` of
`session/shim.rs`, `done` of the gateway's `actions.go`). A lost link loses the acks on the way;
the next connection sends every pending op again, once.

The network may lose a line either way, deliver one twice, or late. The owner judges an op the
first time it sees its id (`deliver`'s `ok`: input on or off, a permission still asked, an agent
still running), so its judgement is anything.

Left out: what an op does (an id), several owners (each is its own copy of this), the late mark
(a wait the UI shows, no state), the user discarding a refused op or retrying it (a new op with a
new id), and the bound of the owner's memory (it keeps every id; the daemon keeps the last 4096,
also across its own restart, and judges an unseen replay of an interrupt, stop, background or
rewind `ok = false`).
-/

namespace Shim.Ops

inductive Status where
  | pending
  | settled
  | refused
  deriving DecidableEq, Repr

structure Client where
  /-- `ui/ops`: every op it made, in order, with its status. Kept across a restart. -/
  ops : List (Nat × Status)
  /-- What the user sees applied: in Emacs, the effect drawn (a pending row, a pressed button, a
  permission card answered). -/
  view : List Nat
  /-- Sent on this connection with no ack yet (`neomoon-op--inflight`); not kept. -/
  inflight : List Nat
  deriving DecidableEq, Repr

structure Owner where
  /-- Its first answer to each id it took, newest first. -/
  answered : List (Nat × Bool)
  /-- The ops it acted on, in order. -/
  applied : List Nat
  deriving DecidableEq, Repr

structure Sys where
  client : Client
  owner : Owner
  /-- Op lines on the way to the owner. -/
  up : List Nat
  /-- Acks on the way to the client. -/
  down : List (Nat × Bool)
  /-- Not in the code: every op the client made, in order, so the promises can name them. -/
  made : List Nat
  deriving DecidableEq, Repr

def Sys.init : Sys := ⟨⟨[], [], []⟩, ⟨[], []⟩, [], [], []⟩

/-- The status of op `x` in the client's records. -/
def Client.status (c : Client) (x : Nat) : Option Status := c.ops.lookup x

/-- The owner's first answer to `x`, if it took it. -/
def Owner.verdict (o : Owner) (x : Nat) : Option Bool := o.answered.lookup x

/-- The ops still waiting for an answer, in order: what a new connection sends. -/
def Client.pending (c : Client) : List Nat := (c.ops.filter (·.2 = .pending)).map (·.1)

/-- The view of the records: every op that was not refused. -/
def shown (ops : List (Nat × Status)) : List Nat := (ops.filter (·.2 ≠ .refused)).map (·.1)

def setStatus (ops : List (Nat × Status)) (x : Nat) (st : Status) : List (Nat × Status) :=
  ops.map fun p => if p.1 = x then (x, st) else p

/-! ## The parts a variant may swap (`Controls.lean`) -/

structure Impl where
  /-- The owner takes op `x`, judging it `ok` if new: its state after and the ack. -/
  take : Owner → Nat → Bool → Owner × Bool
  /-- The client takes an ack of `x`. -/
  ack : Client → Nat → Bool → Client
  /-- The editor stops and starts again: what it keeps (`neomoon-op-restore`). -/
  restart : Client → Client
  /-- A new connection: the client after, and the op lines it sends (`neomoon-op-resume`). -/
  reconnect : Client → Client × List Nat

/-- `Hub::op` of shim.rs: a seen id gets its first ack again and nothing is done. -/
def take (o : Owner) (x : Nat) (ok : Bool) : Owner × Bool :=
  match o.verdict x with
  | some v => (o, v)
  | none => (⟨(x, ok) :: o.answered, if ok then o.applied ++ [x] else o.applied⟩, ok)

/-- `neomoon-op--done`: an ack of a pending op settles it, or refuses it and takes it out of the
view; any other ack (a duplicate, a late one) only ends the wait. -/
def ack (c : Client) (x : Nat) (ok : Bool) : Client :=
  if c.status x = some .pending then
    ⟨setStatus c.ops x (if ok then .settled else .refused),
      if ok then c.view else c.view.filter (· ≠ x), c.inflight.erase x⟩
  else { c with inflight := c.inflight.erase x }

/-- The records are read back; the view is drawn from them; nothing is in flight. -/
def restart (c : Client) : Client := ⟨c.ops, shown c.ops, []⟩

/-- Every pending op is sent again with its id, once. -/
def reconnect (c : Client) : Client × List Nat := ({ c with inflight := c.pending }, c.pending)

def ops : Impl := ⟨take, ack, restart, reconnect⟩

/-! ## The whole -/

inductive Step where
  /-- The user acts: op `x`, a fresh id (an id it made already does nothing). -/
  | act (x : Nat)
  /-- The `k`th line on the way up reaches the owner, which judges it `ok` if it is new. -/
  | deliver (k : Nat) (ok : Bool)
  /-- The network sends the `k`th line up again. -/
  | dup (k : Nat)
  | lose (k : Nat)
  /-- The `k`th ack reaches the client. -/
  | ack (k : Nat)
  | dupAck (k : Nat)
  | loseAck (k : Nat)
  /-- The link goes down and comes back: the acks on the way are lost (lines up may still
  arrive), and the client sends what it sends on a new connection. -/
  | reconnect
  /-- The editor stops and starts: the acks on the way are lost; it connects with `reconnect`. -/
  | restart
  deriving DecidableEq, Repr

def act (s : Sys) (x : Nat) : Sys :=
  if (s.client.status x).isSome then s
  else { s with client := ⟨s.client.ops ++ [(x, .pending)], s.client.view ++ [x], s.client.inflight ++ [x]⟩,
                up := s.up ++ [x], made := s.made ++ [x] }

def step (I : Impl) (s : Sys) : Step → Sys
  | .act x => act s x
  | .deliver k ok =>
    match s.up[k]? with
    | some x =>
      let (owner, v) := I.take s.owner x ok
      { s with owner, up := s.up.eraseIdx k, down := s.down ++ [(x, v)] }
    | none => s
  | .dup k =>
    match s.up[k]? with
    | some x => { s with up := s.up ++ [x] }
    | none => s
  | .lose k => { s with up := s.up.eraseIdx k }
  | .ack k =>
    match s.down[k]? with
    | some (x, v) => { s with client := I.ack s.client x v, down := s.down.eraseIdx k }
    | none => s
  | .dupAck k =>
    match s.down[k]? with
    | some a => { s with down := s.down ++ [a] }
    | none => s
  | .loseAck k => { s with down := s.down.eraseIdx k }
  | .reconnect =>
    let (client, sent) := I.reconnect s.client
    { s with client, down := [], up := s.up ++ sent }
  | .restart => { s with client := I.restart s.client, down := [] }

def run (I : Impl) (steps : List Step) : Sys := steps.foldl (step I) .init

end Shim.Ops
