import Forward.Proofs.Target
import Forward.Controls

/-! The two facts the gate asks the axioms of (`dev/neom-spec`). -/

namespace Forward

/-- The server keeps every promise of `Spec.lean`. -/
theorem verified :
    OnlyListed server ∧ GatewayOnlyByDefault server ∧ OldAlpnGatewayOnly server ∧
      DialIsNameOnly server ∧ RevokeWithinTick server ∧ PairResets server ∧ EveryEntry server :=
  ⟨onlyListed, gatewayOnlyByDefault, oldAlpnGatewayOnly, dialIsNameOnly, revokeWithinTick,
    pairResets, everyEntry⟩

/-- Every promise fails of a broken server. -/
theorem controls :
    ¬ OnlyListed Control.routeAny ∧ ¬ GatewayOnlyByDefault Control.routeAny ∧
      ¬ OldAlpnGatewayOnly Control.dumbpipeOpen ∧ ¬ DialIsNameOnly Control.dialShared ∧
      ¬ RevokeWithinTick Control.keepDevice ∧ ¬ PairResets Control.pairAppends ∧
      ¬ EveryEntry Control.everyOpen :=
  ⟨Control.onlyListed, Control.gatewayOnlyByDefault, Control.oldAlpnGatewayOnly,
    Control.dialIsNameOnly, Control.revokeWithinTick, Control.pairResets, Control.everyEntry⟩

end Forward
