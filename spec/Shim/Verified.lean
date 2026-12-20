import Shim.Proofs.Send
import Shim.Proofs.Sync
import Shim.Proofs.Blocks
import Shim.Proofs.Ops
import Shim.Controls

/-! The two facts the gate asks the axioms of (`bin/neom-spec`). -/

namespace Shim

/-- The shim keeps every promise of `Spec.lean`. -/
theorem verified :
    SendsOnlyListed shim ∧ NoticesOnce shim ∧ FeedKeepsSynced shim ∧ CatchUpSyncs shim ∧
      NoSilentDivergence shim ∧ Blocks.HeldHistoryKept Blocks.blocks ∧ Blocks.OneResync Blocks.blocks ∧
      Blocks.NoSilentDivergenceFromBase Blocks.blocks ∧ Ops.AppliedOnce Ops.ops ∧
      Ops.RefusedUndone Ops.ops ∧ Ops.NothingLost Ops.ops ∧ Ops.ReplaysOnce Ops.ops :=
  ⟨sendsOnlyListed, noticesOnce, feedKeepsSynced, catchUpSyncs, noSilentDivergence,
    Blocks.heldHistoryKept, Blocks.oneResync, Blocks.noSilentDivergenceFromBase, Ops.appliedOnce,
    Ops.refusedUndone, Ops.nothingLost, Ops.replaysOnce⟩

/-- Every promise fails of its broken variant. -/
theorem controls :
    ¬ SendsOnlyListed { shim with send := Control.sendAnything } ∧
      ¬ NoticesOnce { shim with send := Control.sendForgetful } ∧
      ¬ FeedKeepsSynced { shim with push := Control.pushStale } ∧
      ¬ CatchUpSyncs { shim with catchUp := Control.catchUpSkips } ∧
      ¬ NoSilentDivergence shimNoEpoch ∧
      ¬ Blocks.HeldHistoryKept { take := Blocks.Control.takeReplaces } ∧
      ¬ Blocks.OneResync { take := Blocks.Control.takeAsksAgain } ∧
      ¬ Blocks.NoSilentDivergenceFromBase { take := Blocks.Control.takeUnshifted } ∧
      ¬ Ops.AppliedOnce { Ops.ops with take := Ops.Control.takeForgets } ∧
      ¬ Ops.RefusedUndone { Ops.ops with ack := Ops.Control.ackKeepsView } ∧
      ¬ Ops.NothingLost { Ops.ops with restart := Ops.Control.restartFails } ∧
      ¬ Ops.ReplaysOnce { Ops.ops with reconnect := Ops.Control.reconnectKeeps } :=
  ⟨Control.sendsOnlyListed, Control.noticesOnce, Control.feedKeepsSynced, Control.catchUpSyncs,
    Control.noSilentDivergence, Blocks.Control.heldHistoryKept, Blocks.Control.oneResync,
    Blocks.Control.noSilentDivergenceFromBase, Ops.Control.appliedOnce, Ops.Control.refusedUndone,
    Ops.Control.nothingLost, Ops.Control.replaysOnce⟩

end Shim
