import Shim.Spec

/-! Proofs of (9) to (12), the promises about ops. Agent-owned. -/

namespace Shim.Ops

/-! ## The records -/

theorem lookup_cons' {β} (t : List (Nat × β)) (k y : Nat) (b : β) :
    ((k, b) :: t).lookup y = if y = k then some b else t.lookup y := by
  rw [List.lookup_cons]; by_cases h : y = k
  · subst h; simp
  · have : (y == k) = false := by simpa using h
    simp [this, h]

theorem lookup_isSome_iff {ops : List (Nat × Status)} {x : Nat} :
    (ops.lookup x).isSome ↔ x ∈ ops.map (·.1) := by
  induction ops with
  | nil => simp
  | cons p t ih =>
    obtain ⟨k, b⟩ := p
    by_cases h : x = k <;> simp_all [lookup_cons']

theorem mem_of_lookup {ops : List (Nat × Status)} {x : Nat} {st : Status}
    (h : ops.lookup x = some st) : (x, st) ∈ ops := by
  obtain ⟨l₁, l₂, rfl, -⟩ := List.lookup_eq_some_iff.mp h
  simp

theorem setStatus_fresh {ops : List (Nat × Status)} {x : Nat} (st : Status)
    (h : x ∉ ops.map (·.1)) : setStatus ops x st = ops := by
  induction ops with
  | nil => rfl
  | cons p t ih =>
    simp only [List.map_cons, List.mem_cons, not_or] at h
    simp only [setStatus, List.map_cons] at ih ⊢
    simp [Ne.symm h.1, ih h.2]

theorem keys_setStatus (ops : List (Nat × Status)) (x : Nat) (st : Status) :
    (setStatus ops x st).map (·.1) = ops.map (·.1) := by
  induction ops with
  | nil => rfl
  | cons p t ih =>
    simp only [setStatus, List.map_cons] at ih ⊢
    rw [ih]; split <;> simp_all

theorem lookup_setStatus (ops : List (Nat × Status)) (x y : Nat) (st : Status) :
    (setStatus ops x st).lookup y = if y = x then (ops.lookup x).map (fun _ => st) else ops.lookup y := by
  induction ops with
  | nil => simp [setStatus]
  | cons p t ih =>
    obtain ⟨k, b⟩ := p
    simp only [setStatus, List.map_cons] at ih ⊢
    by_cases hk : k = x <;> by_cases hy : y = k <;> by_cases hyx : y = x <;> simp_all [lookup_cons']

theorem shown_append (ops : List (Nat × Status)) (x : Nat) :
    shown (ops ++ [(x, .pending)]) = shown ops ++ [x] := by
  simp [shown, List.filter_append]

theorem mem_shown {ops : List (Nat × Status)} {x : Nat} (h : x ∈ shown ops) : x ∈ ops.map (·.1) := by
  simp only [shown, List.mem_map, List.mem_filter] at h ⊢
  obtain ⟨p, ⟨hp, _⟩, rfl⟩ := h
  exact ⟨p, hp, rfl⟩

theorem shown_cons (t : List (Nat × Status)) (k : Nat) (b : Status) :
    shown ((k, b) :: t) = if b = .refused then shown t else k :: shown t := by
  by_cases hb : b = .refused <;> simp [shown, hb]

/-- Settling a pending op leaves the view; refusing it takes it out. -/
theorem shown_setStatus {ops : List (Nat × Status)} {x : Nat} (st : Status)
    (nd : (ops.map (·.1)).Nodup) (hp : ops.lookup x = some .pending) :
    shown (setStatus ops x st) = if st = .refused then (shown ops).filter (· ≠ x) else shown ops := by
  induction ops with
  | nil => simp at hp
  | cons p t ih =>
    obtain ⟨k, b⟩ := p
    simp only [List.map_cons, List.nodup_cons] at nd
    have hs : setStatus ((k, b) :: t) x st =
        (if k = x then (x, st) else (k, b)) :: setStatus t x st := rfl
    rw [hs]
    by_cases hk : k = x
    · subst hk
      have hb : b = .pending := by simpa [lookup_cons'] using hp
      subst hb
      have fresh : setStatus t k st = t := setStatus_fresh st nd.1
      have hf : (shown t).filter (fun y => decide (y ≠ k)) = shown t :=
        List.filter_eq_self.mpr fun y hy => by
          have := mem_shown hy
          simp only [decide_eq_true_eq]; rintro rfl; exact nd.1 this
      simp only [ne_eq, decide_not] at hf
      simp only [ite_true, fresh, shown_cons]
      cases st <;> simp [hf]
    · have hp' : t.lookup x = some .pending := by simpa [lookup_cons', Ne.symm hk] using hp
      simp only [hk, ↓reduceIte, shown_cons, ih nd.2 hp']
      by_cases hb : b = .refused <;> by_cases hr : st = .refused <;> simp [hb, hr, hk]

theorem count_pending {ops : List (Nat × Status)} (x : Nat) (nd : (ops.map (·.1)).Nodup) :
    ((ops.filter (·.2 = .pending)).map (·.1)).count x =
      if ops.lookup x = some .pending then 1 else 0 := by
  induction ops with
  | nil => simp
  | cons p t ih =>
    obtain ⟨k, b⟩ := p
    simp only [List.map_cons, List.nodup_cons] at nd
    have ih := ih nd.2
    by_cases hk : x = k
    · subst hk
      have h0 : ((t.filter (·.2 = .pending)).map (·.1)).count x = 0 := by
        rw [List.count_eq_zero]
        intro hm
        simp only [List.mem_map, List.mem_filter] at hm
        obtain ⟨q, ⟨hq, _⟩, rfl⟩ := hm
        exact nd.1 (List.mem_map_of_mem hq)
      by_cases hb : b = .pending
      · subst hb; simp [h0]
      · simp [hb, h0]
    · have : (x == k) = false := by simp [hk]
      rw [List.lookup_cons, this]
      simp only
      rw [← ih, List.filter_cons]
      split <;> simp [Ne.symm hk]

theorem nodup_snoc {l : List Nat} {x : Nat} (h : l.Nodup) (hx : x ∉ l) : (l ++ [x]).Nodup := by
  simp only [List.nodup_append, List.nodup_cons, List.not_mem_nil, not_false_eq_true,
    List.nodup_nil, and_self, List.mem_singleton, true_and, h]
  intro a ha b hb; subst hb; rintro rfl; exact hx ha

/-! ## The invariant -/

structure Inv (s : Sys) : Prop where
  nodup : s.owner.applied.Nodup
  applied : ∀ x, x ∈ s.owner.applied ↔ s.owner.verdict x = some true
  down : ∀ x v, (x, v) ∈ s.down → s.owner.verdict x = some v
  settled : ∀ x, s.client.status x = some .settled → s.owner.verdict x = some true
  refused : ∀ x, s.client.status x = some .refused → s.owner.verdict x = some false
  view : s.client.view = shown s.client.ops
  keys : s.client.ops.map (·.1) = s.made
  made : s.made.Nodup

theorem init_inv : Inv Sys.init := by
  refine ⟨List.nodup_nil, ?_, ?_, ?_, ?_, rfl, rfl, List.nodup_nil⟩ <;>
    simp [Sys.init, Owner.verdict, Client.status]

theorem act_inv {s : Sys} (x : Nat) (hi : Inv s) : Inv (act s x) := by
  unfold act
  split
  · exact hi
  · rename_i h
    have hx : s.client.ops.lookup x = none := by
      simp only [Client.status, Option.isSome_iff_ne_none, ne_eq, Decidable.not_not] at h; exact h
    have fresh : x ∉ s.made := by
      rw [← hi.keys, ← lookup_isSome_iff, hx]; simp
    refine ⟨hi.nodup, hi.applied, hi.down, ?_, ?_, ?_, ?_, ?_⟩
    · intro y hy
      simp only [Client.status, List.lookup_append] at hy
      cases hl : s.client.ops.lookup y with
      | some st => rw [hl] at hy; exact hi.settled y (by simpa [Client.status] using hl.trans hy)
      | none => rw [hl] at hy; simp [List.lookup_cons] at hy; split at hy <;> simp at hy
    · intro y hy
      simp only [Client.status, List.lookup_append] at hy
      cases hl : s.client.ops.lookup y with
      | some st => rw [hl] at hy; exact hi.refused y (by simpa [Client.status] using hl.trans hy)
      | none => rw [hl] at hy; simp [List.lookup_cons] at hy; split at hy <;> simp at hy
    · simp [hi.view, shown_append]
    · simp [hi.keys]
    · exact nodup_snoc hi.made fresh

theorem take_inv {s : Sys} {x : Nat} (ok : Bool) (k : Nat) (hi : Inv s) :
    Inv { s with owner := (take s.owner x ok).1, up := s.up.eraseIdx k,
                 down := s.down ++ [(x, (take s.owner x ok).2)] } := by
  unfold take
  cases hv : s.owner.verdict x with
  | some v =>
    refine ⟨hi.nodup, hi.applied, ?_, hi.settled, hi.refused, hi.view, hi.keys, hi.made⟩
    intro y w hy
    simp only [List.mem_append, List.mem_singleton, Prod.mk.injEq] at hy
    rcases hy with hy | ⟨rfl, rfl⟩
    · exact hi.down y w hy
    · exact hv
  | none =>
    have notin : x ∉ s.owner.applied := fun h => by rw [hi.applied, hv] at h; simp at h
    have verd : ∀ y, (⟨(x, ok) :: s.owner.answered, if ok then s.owner.applied ++ [x]
        else s.owner.applied⟩ : Owner).verdict y = if y = x then some ok else s.owner.verdict y := by
      intro y
      by_cases hy : y = x
      · subst hy; simp [Owner.verdict]
      · simp [Owner.verdict, lookup_cons', hy]
    have old : ∀ y w, s.owner.verdict y = some w → y ≠ x := by
      rintro y w h rfl; rw [hv] at h; simp at h
    refine ⟨?_, ?_, ?_, ?_, ?_, hi.view, hi.keys, hi.made⟩
    · cases ok
      · exact hi.nodup
      · exact nodup_snoc hi.nodup notin
    · intro y
      simp only [verd]
      by_cases hy : y = x
      · subst hy; cases ok <;> simp [notin]
      · simp only [hy, ↓reduceIte]; rw [← hi.applied]; cases ok <;> simp [hy]
    · intro y w hy
      simp only [verd]
      simp only [List.mem_append, List.mem_singleton, Prod.mk.injEq] at hy
      rcases hy with hy | ⟨rfl, rfl⟩
      · have := hi.down y w hy; simp only [old y w this, ↓reduceIte]; exact this
      · simp
    · intro y hy
      have := hi.settled y hy; simp only [verd]; simp only [old y _ this, ↓reduceIte]; exact this
    · intro y hy
      have := hi.refused y hy; simp only [verd]; simp only [old y _ this, ↓reduceIte]; exact this

theorem ack_inv {s : Sys} {x : Nat} {v : Bool} (k : Nat) (hi : Inv s)
    (hv : s.owner.verdict x = some v) :
    Inv { s with client := ack s.client x v, down := s.down.eraseIdx k } := by
  have down' : ∀ y w, (y, w) ∈ s.down.eraseIdx k → s.owner.verdict y = some w :=
    fun y w h => hi.down y w (List.mem_of_mem_eraseIdx h)
  unfold ack
  split
  · rename_i hp
    have hp' : s.client.ops.lookup x = some .pending := hp
    have nd : (s.client.ops.map (·.1)).Nodup := hi.keys ▸ hi.made
    refine ⟨hi.nodup, hi.applied, down', ?_, ?_, ?_, ?_, hi.made⟩
    · intro y hy
      simp only [Client.status, lookup_setStatus] at hy
      split at hy
      · rename_i hyx; subst hyx; rw [hp'] at hy
        cases v <;> simp at hy; exact hv
      · exact hi.settled y hy
    · intro y hy
      simp only [Client.status, lookup_setStatus] at hy
      split at hy
      · rename_i hyx; subst hyx; rw [hp'] at hy
        cases v <;> simp at hy; exact hv
      · exact hi.refused y hy
    · show (if v = true then s.client.view else s.client.view.filter (· ≠ x)) = _
      rw [shown_setStatus _ nd hp', hi.view]
      cases v <;> simp
    · rw [keys_setStatus]; exact hi.keys
  · exact ⟨hi.nodup, hi.applied, down', hi.settled, hi.refused, hi.view, hi.keys, hi.made⟩

theorem step_inv {s : Sys} (st : Step) (hi : Inv s) : Inv (step ops s st) := by
  cases st with
  | act x => exact act_inv x hi
  | deliver k ok =>
    simp only [step]
    split
    · exact take_inv ok k hi
    · exact hi
  | dup k =>
    simp only [step]
    split
    · exact ⟨hi.nodup, hi.applied, hi.down, hi.settled, hi.refused, hi.view, hi.keys, hi.made⟩
    · exact hi
  | lose k => exact ⟨hi.nodup, hi.applied, hi.down, hi.settled, hi.refused, hi.view, hi.keys, hi.made⟩
  | ack k =>
    simp only [step]
    split
    · rename_i x v h
      exact ack_inv k hi (hi.down x v (List.mem_of_getElem? h))
    · exact hi
  | dupAck k =>
    simp only [step]
    split
    · rename_i a h
      refine ⟨hi.nodup, hi.applied, ?_, hi.settled, hi.refused, hi.view, hi.keys, hi.made⟩
      intro y w hy
      simp only [List.mem_append, List.mem_singleton] at hy
      rcases hy with hy | rfl
      · exact hi.down y w hy
      · exact hi.down y w (List.mem_of_getElem? h)
    · exact hi
  | loseAck k =>
    exact ⟨hi.nodup, hi.applied, fun y w h => hi.down y w (List.mem_of_mem_eraseIdx h),
      hi.settled, hi.refused, hi.view, hi.keys, hi.made⟩
  | reconnect =>
    exact ⟨hi.nodup, hi.applied, by simp [step], hi.settled, hi.refused, hi.view, hi.keys, hi.made⟩
  | restart =>
    exact ⟨hi.nodup, hi.applied, by simp [step], hi.settled, hi.refused, rfl, hi.keys, hi.made⟩

theorem run_inv (steps : List Step) : Inv (run ops steps) := by
  unfold run
  suffices ∀ s, Inv s → Inv (steps.foldl (step ops) s) from this _ init_inv
  induction steps with
  | nil => exact fun _ h => h
  | cons st t ih => exact fun s h => ih _ (step_inv st h)

/-! ## The promises -/

theorem appliedOnce : AppliedOnce ops := fun steps => (run_inv steps).nodup

theorem refusedUndone : RefusedUndone ops := by
  intro steps
  have hi := run_inv steps
  refine ⟨hi.view, fun x hx h => ?_⟩
  have := (hi.applied x).mp h
  rw [hi.refused x hx] at this
  simp at this

theorem nothingLost : NothingLost ops := by
  intro steps x hx
  have hi := run_inv steps
  have hs : ((run ops steps).client.status x).isSome := by
    simp only [Client.status]; rw [lookup_isSome_iff, hi.keys]; exact hx
  split
  · rename_i h; exact (hi.applied x).mpr (hi.settled x h)
  · rename_i h; exact hi.refused x h
  · rename_i h
    rw [hi.view]
    simp only [Client.status] at h
    have := mem_of_lookup h
    simp only [shown, List.mem_map, List.mem_filter]
    exact ⟨(x, .pending), ⟨this, by simp⟩, rfl⟩
  · rename_i h; rw [h] at hs; simp at hs

theorem replaysOnce : ReplaysOnce ops := by
  intro steps x
  have hi := run_inv steps
  simp only [step, ops, reconnect, List.count_append, Client.pending]
  rw [count_pending x (hi.keys ▸ hi.made)]
  rfl

end Shim.Ops
