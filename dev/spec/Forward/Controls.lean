import Forward.Spec

/-!
# Controls

Each statement of `Spec.lean` is refuted here of a broken server.
-/

namespace Forward.Control

def dev : Name := ['d']
def svc : Name := ['g']
/-- Node 0 is device `d` and may reach service `g`. -/
def granted : List Raw := [⟨0, [dev, '+' :: svc]⟩]
/-- Node 0 is device `d`, with no service. -/
def plain : List Raw := [⟨0, [dev]⟩]

/-- Serves any good service name to a node that has an entry, listed or not. -/
def routeAny : Impl :=
  { server with route := fun all file n a => match a with
    | .neomoon s =>
      if (lookup file n).isSome && serviceName s then .service s else route all file n a
    | .dumbpipe => route all file n a }

theorem onlyListed : ¬ OnlyListed routeAny := fun h => by
  have := (h [] plain 0 (.neomoon svc) svc (by decide)).2
  obtain ⟨l, hl, hs⟩ := this
  have : l = ⟨0, dev, [], []⟩ := by
    have e : lookup plain 0 = some ⟨0, dev, [], []⟩ := by decide
    rw [e] at hl; exact (Option.some.inj hl).symm
  subst this; simp at hs

theorem gatewayOnlyByDefault : ¬ GatewayOnlyByDefault routeAny := fun h => by
  have := (h [] plain 0 (.neomoon svc)).2 ⟨0, dev, [], []⟩ (by decide) rfl rfl
  revert this; decide

/-- Gives dumbpipe's ALPN the gateway without asking the allowlist (no Gate). -/
def dumbpipeOpen : Impl :=
  { server with route := fun all file n a => match a with
    | .dumbpipe => .gateway
    | .neomoon s => route all file n (.neomoon s) }

theorem oldAlpnGatewayOnly : ¬ OldAlpnGatewayOnly dumbpipeOpen := fun h => by
  have := h [] [] 0
  revert this; decide

/-- Dials one shared socket for every service (the proxy's, which serves them all). -/
def dialShared : Impl :=
  { server with dial := fun t => match t with
    | .service _ => some (.fwd ['p'])
    | t => dial t }

theorem dialIsNameOnly : ¬ DialIsNameOnly dialShared := fun h => by
  rcases h [] granted 0 (.neomoon svc) (.fwd ['p']) (by decide) with ⟨h1, _⟩ | ⟨s, hs | hs, ha, _⟩
  · cases h1
  · cases hs; cases ha
  · cases hs

/-- A watcher that only looks at the device's name and flags, not its services. -/
def keepDevice : Impl :=
  { server with keep := fun file n l => (lookup file n).map (·.device) == some l.device }

theorem revokeWithinTick : ¬ RevokeWithinTick keepDevice := fun h => by
  have := h ⟨granted, 0, lookup granted 0⟩ [.edit plain] ⟨0, dev, [], [svc]⟩ (by decide)
  revert this; decide

/-- A pairing that appends its line and leaves the node's old one, which still comes first. -/
def pairAppends : Impl :=
  { server with pair := fun file n d fs => file ++ [⟨n, d :: fs⟩] }

theorem pairResets : ¬ PairResets pairAppends := fun h => by
  have := (h granted 0 dev [] (by decide) (by simp)).1
  revert this; decide

/-- Serves what is for every node before it asks the allowlist. -/
def everyOpen : Impl :=
  { server with route := fun all file n a => match a with
    | .neomoon s => if serviceName s && s ∈ all then .every s else route all file n a
    | .dumbpipe => route all file n a }

theorem everyEntry : ¬ EveryEntry everyOpen := fun h => by
  have := ((h [svc] [] 0 (.neomoon svc) svc).1 (by decide)).2.2.2
  revert this; decide

end Forward.Control
