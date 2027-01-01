# The Lean models (`dev/spec/`)

A pilot of one method: an executable model of a small, critical piece of the daemon in Lean 4,
theorems proved of the model, and test vectors printed by the model that the real code replays.
There are three: the session shim, described first, the repair lease and service forwards (below).
The first piece is the session shim: the filter of a client's kinds (`session/caps.rs` of the daemon's
source) and the hub's cursor, ring, restart and replica (`session/shim.rs`), in a second
part the blocks of its document: pruning, `blocks_base` and the history a replica holds, and in a
third the ops a client sends an owner: pending, settled or refused, replayed by id.

## The files

| File                                   | What                                                                                          | Who reads it                                                   |
| -------------------------------------- | --------------------------------------------------------------------------------------------- | -------------------------------------------------------------- |
| `dev/spec/Shim/Model.lean`             | the model: `send`, `push`, `restart`, `catchUp`, `take`, and `step` over a hub and one client | whoever changes the Rust it mirrors                            |
| `dev/spec/Shim/Blocks.lean`            | the blocks: the hub's `prune`, `snapshot` at a base, and the replica Emacs is to follow       | whoever changes the Rust or the Elisp it mirrors               |
| `dev/spec/Shim/Ops.lean`               | the ops: a client's records, its view, the owner's dedupe by id, a network that loses lines   | whoever changes the Elisp or the owner it mirrors              |
| `dev/spec/Shim/Spec.lean`              | the twelve promises, each a statement about any variant of the shim                           | a person: this is the file to review                           |
| `dev/spec/Shim/Verified.lean`          | `verified` (the shim keeps all twelve) and `controls` (each fails of a broken variant)        | a person, once                                                 |
| `dev/spec/Shim/Proofs/*.lean`          | the proofs                                                                                    | nobody: they are an agent's, and may be thrown away and redone |
| `dev/spec/Shim/Controls.lean`          | one broken variant per promise, and its refutation                                            | nobody                                                         |
| `dev/spec/Shim/Vectors.lean`           | traces of the model, printed as `tests/contract/shim-traces.json`                             | whoever adds a trace                                           |
| `dev/spec/Shim/BlockVectors.lean`      | traces of `Blocks.lean`, printed as `tests/contract/shim-blocks-traces.json`                  | the Emacs replica's test (tracker 510), to replay              |
| `dev/spec/Shim/OpsVectors.lean`        | traces of `Ops.lean`, printed as `tests/contract/shim-ops-traces.json`                        | the Emacs client's ops test (tracker 513), to replay           |
| `session/shim/traces.rs` of the daemon | its test that replays those traces through `Hub`, `Out` and `Replica`                         |                                                                |

Lean checks the proofs, so a person only has to agree that `Spec.lean` says the right thing and
that `Model.lean` is the Rust. The second is what the vectors are for: every line each client is
sent and where its replica ends must be the same in the model and in the daemon.

## The promises

1. `SendsOnlyListed`: a client is sent only kinds it listed, or base kinds.
2. `NoticesOnce`: after a `hello`, at most one notice about a kind.
3. `FeedKeepsSynced`: a joined client in sync, which takes snapshots and deltas, is in sync after
   any event (a delta or a restart).
4. `CatchUpSyncs`: a `hello` with a cursor of the hub's epoch that is still in the ring puts the
   client in sync, from deltas alone.
5. `NoSilentDivergence`: whatever a client lists or asks, its replica holds a document the hub
   stood at under that cursor, or nothing yet. It never applies a delta to another document
   without `take` answering `Err`.

(5) did not hold before delta lines carried their epoch: `Control.divergence` is the trace, and
`shimNoEpoch` (the shim as it was) is the control of (5).

The blocks (`Blocks.lean`) are a model of their own beside the first: a document is a list of
blocks at absolute indices, the hub holds those from `dropped` on, a snapshot carries the blocks
from its base (`blocks_base`) and a delta names its block by the absolute index. The network may
lose a line or deliver an old one again. The replica is one sum type, `live (epoch, blocks) seq
base` or `waiting (held)`: no flags beside it. Its blocks are by absolute index, `none` for one it
does not hold. A delta of another epoch, a gap, or one past the end makes a live replica wait and
ask once; a duplicate is ignored, and so is a change to a block it does not hold. A snapshot keeps
the blocks of its epoch the replica held below the snapshot's base and takes the rest from it; a
new epoch replaces everything.

6. `HeldHistoryKept`: a block the replica holds, current (it has every delta), with the hub's
   content stays held with that content whatever comes (prunes, windowed snapshots, lost and
   replayed lines, resyncs), as long as the hub does not change that block or start a new epoch.
7. `OneResync`: a waiting replica has asked for exactly one snapshot since it took one, a live
   one for none; and the next snapshot, whatever its base, puts it at the hub's epoch and `seq`
   with the hub's blocks from that base on.
8. `NoSilentDivergenceFromBase`: (5) with absolute block indices: a live replica agrees, from the
   base of its last snapshot on, with a document the hub stood at under its cursor.

(6) does not hold of the daemon's `Replica` as it is: a snapshot
replaces its document, so after a prune or a windowed snapshot the blocks below the new base are
gone. `Control.takeReplaces` is that replica and `Control.held` then `Control.pruned` the trace
(two blocks held, the hub prunes one and answers a resync from base 1: block 0 is lost);
`windowed_loses` is the same with a windowed snapshot. `takeAsksAgain` (it asks for every delta
that comes while it waits) is the control of (7), `takeUnshifted` (a snapshot's blocks taken from
index 0) of (8).

Holds if: (7) says nothing of the blocks below the snapshot's base. They are what the replica
held, and (6) keeps them only while the hub leaves them alone: a change to such a block that the
replica missed (a lost line before a resync) stays missed until a snapshot carries that block
again. The daemon changes a block of an old turn rarely (a late result of an old tool call).

The ops (`Ops.lean`) are the third part: what a client sends the owner of state it does not own
(a say, a permission answer, a stop, a click), `neomoon-op-send` of
`neomoon-link.el` and the input ops of `session/shim.rs`. The client keeps a record of every op it
made with its status, `pending`, `settled` or `refused` (`ui/ops`, kept across a restart), and a
view: what the user sees applied. An op is in the view from the moment it is made; a refusal takes
it out. The owner answers a seen id with its first ack and acts on an id once. The network loses,
duplicates and delays lines both ways; a new connection loses the acks on the way and sends every
pending op again; a restart of the editor keeps the records and draws the view from them.

9. `AppliedOnce`: the owner acts on an op at most once, whatever is lost, duplicated or replayed.
10. `RefusedUndone`: the view is the ops made that were not refused, in order (the view of a run
    that never made the refused ones), and the owner did not act on a refused op.
11. `NothingLost`: every op made stays in the records, across restarts and new connections; settled
    means the owner acted on it, refused that the owner refused it, pending that the user sees it.
12. `ReplaysOnce`: a new connection sends each pending op once more, and nothing else.

Holds if: the owner keeps every id it answered. The daemon keeps the last 4096 acks, in memory and
in `acks.jsonl` beside its journal, so they survive its broker's restart; the gateway keeps the last
ones too, in memory. A replay (`"replay": true`) of an interrupt, background, stop or rewind that the
daemon never saw is refused, which the model counts as the owner's judgement `ok = false` of a new
id. A replay that reaches an
owner which forgot the id acts again: (9) is about the owner's memory, not the client's care.

The controls: `takeForgets` (an owner that keeps no ids) fails (9) with a lost
ack and a replay; `ackKeepsView` (once `neomoon-widget--pending-p`, which counted a refused record as
waiting, so a refused click stayed pressed; now `neomoon-op-at` and `neomoon-widget-op-button`
show a refused op as it was) fails (10); `restartFails` (`neomoon-op-restore`, which
marks every pending op but a say failed: an approve the owner took before the editor stopped then
shows as not sent) fails (11); and `reconnectKeeps` (`neomoon-shim-retry` after a wake from sleep,
which opens the link again without failing the acks in flight, so those ops are never sent again)
fails (12). The client no longer has either (12-13, step P1 of tracker 513): both lifecycles
follow the model, but for the ops of `neomoon-op-unreplayed`, which are refused instead of replayed
until the daemon can tell a late replay (P4).

## What the model leaves out

The document's content (a document is the list of deltas applied to it, so `apply` cannot fail;
`Blocks.lean` has blocks, each a number), input ops and acks (`Ops.lean` has them, apart from the
document), `get turn`, a full queue (the hub closes that
client), the wire text, and threads (the hub does everything under one lock). An epoch is a
counter in the model and a fresh UUID in the daemon. `docs.rs` serves its documents in the same
form with its own code: the model is not about it.

`Blocks.lean` leaves out the turns, deltas that are not about a block (they only move `seq`), the
ring and `hello` (the first part has them), the window's rule (a snapshot's base is any index
from `dropped` to the end) and what a restart does to the blocks (anything). Its replica is the
one the Emacs replica keeps (`neomoon-state-hold-below`); the daemon's `Replica` (used by `session tap` and
the tests) still replaces its document, and its hub prunes only past 20 turns and 64 blocks, so
`shim-blocks-traces.json` is not replayed by the daemon.

`Ops.lean` leaves out what an op does (an id), several owners (each is its own copy), the late
mark (a wait the UI shows), the user discarding a refused op or retrying it (a new op, a new id)
and the bound of the owner's memory (above). Its traces are for the Emacs client, not the daemon.

## The repair lease (`dev/spec/Lease/`)

The second model, with the same files (`Model`, `Spec`, `Verified`, `Proofs/Inv`, `Controls`,
`Vectors`, and the test `test_traces_of_the_lean_model_replay` of the daemon's `lease.rs`). The
lease is taken and released by several processes at once, so its model is an interleaving: each
process stands at a point of its operation, and an event moves one process by one file system
call (a read, a link, a rename, a remove, the lock), or makes the lease in the file void.
`believes` is the one thing in it that is not in the code: the holders that were told they have
the lease and have not released it, nor let it go void.

1. `OneHolder`: whatever the processes do and in whatever order, at most one holder believes it
   has the lease.
2. `HolderNamed`: a holder that believes it has the lease is the one the file names.
3. `Takes`: where nobody is in the middle of an operation, a take of a free, void or own lease
   gets it.

(1) and (2) did not hold of the lease as it was (a hard link, then `drop_if`: read again,
remove). `leaseOld` is that program, and `Control.twoTakers` (two takers of one void lease: the
second removes the first's new lease), `Control.refresh` (a `rename` over a lease taken in
between) and `Control.noLease` (the last read finds no lease and answers "taken") are the
schedules. The lease as it is makes every change under a lock file, and the proof is that the
steps under the lock are then one step to everybody else; `Control.leaseNoLock`, the same program
with the lock given to whoever asks, fails (1).

Left out: `since` and `scope` (a lease is its holder's name), the clock and the heartbeats (a
lease goes void at any moment and stays void until the file is written; a heartbeat that comes
back between the judging and the write is not modelled), a failing file system, and a writer that
takes no lock (an old daemon, a hand). The vectors run operations one after another; two at once
are what the theorems are for, and `test_takers_of_a_void_lease_have_one_winner` runs
`twoTakers` with threads.

## Service forwards (`dev/spec/Forward/`)

The third model, with the same files (`Model`, `Spec`, `Verified`, `Proofs/Target`, `Controls`,
`Vectors`), of what a stream of a remote client may reach over iroh (tracker 642):
`container/services/neomoon-iroh`, `allow.rs` (an `allowed` line with its `+service` words,
`target`; `all` are the names of the sockets in `fwd/all/`) and `serve` of `main.rs` (the ALPNs,
the dial, the watcher), and `pair::allow`. The test
`allow::tests::traces_of_the_lean_model_replay` there replays `tests/contract/forward-traces.json`
through `parse_line` and `target`.

1. `OnlyListed`: a stream reaches a service only when it asked for it by name on `neomoon/1` and
   the node's entry lists it.
2. `GatewayOnlyByDefault`: a node with no entry reaches nothing; one whose entry lists no service
   reaches the gateway or nothing when nothing is for every node.
3. `OldAlpnGatewayOnly`: a stream on dumbpipe's ALPN goes to the gateway when the node has an
   entry, else nowhere, whatever the entry lists.
4. `DialIsNameOnly`: what is dialed is the gateway's socket for the gateway, the `fwd/` or `fwd/all/`
   socket of the very name asked for (a good service name), and nothing for a refusal. An address has no
   other form: no TCP, nothing else from the client.
5. `RevokeWithinTick`: whatever is written to `allowed` and when, after the watcher's next tick a
   connection still open has the entry the file now gives its node.
6. `PairResets`: a pairing gives the node the device with the pairing's flags and no service, and
   leaves no other node that device.
7. `EveryEntry`: a service with a socket in `fwd/all/` is reached exactly when a node that has an
   entry asks for it by its name, whatever the entry lists.

The controls: `routeAny` (serves any good name to an allowed node) fails (1) and (2),
`dumbpipeOpen` (the old ALPN without the allowlist) (3), `dialShared` (every service through one
socket, the proxy's) (4), `keepDevice` (a watcher that compares only the device and its flags) (5),
`pairAppends` (a pairing that leaves the node's old line first) (6) and `everyOpen` (what is for every
node, without the allowlist) (7).

Holds if: (1) to (4) and (7) hold if the server calls `target` with the name of the stream's line (or
`gateway` on the old ALPN) and dials only what `Target` names, which `stream` of `main.rs` does;
that the socket `fwd/<name>.sock` serves only that service is the proxy's (step 3), and one in
`fwd/all/` its app's, not the model's. (5) holds if the watcher ticks (every 5 s) and the connection's entry is compared whole,
services included; between an edit and the tick a stream already open goes on, but a new stream
reads the file again, so it follows the edit at once. (6) holds if the device name and flags of
the pairing are good, which `redeem` checks. Left out: the wire (the line, its length, its
timeout, the answers), the stream cap, the gateway's own rules for the flags, several connections
of one node (each is its own copy) and comments in `allowed` (the vectors have none).

## Working on it

```sh
cd dev/spec && nix shell --inputs-from ../.. nixpkgs#lean4 -c lake build    # about 6 s from nothing
dev/neom-spec check                                 # the gate's check, about 4 s warm
dev/neom-spec vectors                               # write tests/contract/{shim,shim-blocks,shim-ops,lease,forward}-traces.json
```

`bin/neom-gate` runs `dev/neom-spec check` when a tree changes `dev/spec/`, the daemon's `src/session/`,
its `src/lease.rs`, neomoon-iroh's `src/` or the vectors. It fails on: a build error or warning; `sorry`, `admit`, an `axiom`, `native_decide`
and the like in `dev/spec/`; an axiom under `verified` or `controls` other than `propext`,
`Classical.choice` and `Quot.sound`; vectors that are not what the model prints; a daemon or a neomoon-iroh that does
not replay them; and a change of `Spec.lean`, `Verified.lean` or `Model.lean` without a line
`Spec-change: <why>` in the message of a commit that touches them.

It uses no Mathlib. It runs the Lean of this repository's flake lock, and `lean-toolchain` must name
that version: the check fails when they differ (bump both together).

When the daemon's `src/session/` or `src/lease.rs` changes: change `Model.lean` to match, run `dev/neom-spec vectors`, repair the
proofs (they are disposable: `grind`, `omega`, `simp` and `decide` do most of it), and leave
`Spec.lean` alone unless the promise itself changes. A new kind of line, a new field of the cursor
or a new way to resync is a reason to add a trace to `Vectors.lean`.
