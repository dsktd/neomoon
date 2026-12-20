import Forward.Spec

/-! The promises of the server as it is. -/

namespace Forward

theorem lookup_parse {file n l} (h : lookup file n = some l) : l.node = n := by
  unfold lookup at h
  have := List.find?_some h
  simpa using this

theorem onlyListed : OnlyListed server := by
  intro file n a s h
  cases a with
  | dumbpipe =>
    simp only [server, route, target, Line.target] at h
    split at h <;> simp_all
  | neomoon name =>
    simp only [server, route, target, Line.target] at h
    split at h
    · simp at h
    · rename_i l hl
      split at h
      · simp at h
      · split at h
        · simp at h; grind
        · simp at h

theorem gatewayOnlyByDefault : GatewayOnlyByDefault server := by
  intro file n a
  constructor
  · intro h
    cases a <;> simp [server, route, target, h]
  · intro l hl hs
    cases a <;> simp [server, route, target, hl, Line.target, hs] <;> grind

theorem oldAlpnGatewayOnly : OldAlpnGatewayOnly server := by
  intro file n
  simp only [server, route, target]
  split <;> simp_all [Line.target]

theorem dialIsNameOnly : DialIsNameOnly server := by
  intro file n a addr h
  simp only [server] at *
  cases a with
  | dumbpipe =>
    simp only [route, target, Line.target] at *
    split at h <;> simp_all [dial]
  | neomoon name =>
    simp only [route, target, Line.target] at *
    split at h
    · simp [dial] at h
    · split at h
      · simp_all [dial]
      · split at h
        · rename_i hv
          simp [dial] at h
          right
          refine ⟨name, h.symm, rfl, ?_⟩
          simp_all
        · simp [dial] at h

theorem revokeWithinTick : RevokeWithinTick server := by
  intro c es l h
  simp only [run, List.foldl_append, List.foldl_cons, List.foldl_nil] at *
  generalize List.foldl (step server) c es = c' at *
  cases he : c'.entry with
  | none => simp [step, he] at h
  | some l' =>
    by_cases hk : server.keep c'.file c'.node l' = true
    · simp only [step, he, hk, ite_true] at h ⊢
      simp only [server, beq_iff_eq] at hk
      cases h
      exact hk
    · simp [step, he, hk] at h

theorem words_flags (fs : List Name) (h : ∀ f ∈ fs, f ∈ flags) : words fs = some (fs, []) := by
  induction fs with
  | nil => rfl
  | cons w rest ih =>
    have hw : w ∈ flags := h w (by simp)
    have := ih (fun f hf => h f (by simp [hf]))
    simp [words, this, hw]

theorem mem_lookup {file n l} (h : lookup file n = some l) : ∃ r ∈ file, parse r = some l := by
  have := List.mem_of_find?_eq_some h
  simpa [List.mem_filterMap] using this

theorem lookup_append (a b : List Raw) (n : Node) :
    lookup (a ++ b) n = (lookup a n).or (lookup b n) := by
  simp [lookup, List.filterMap_append, List.find?_append]

theorem lookup_kept {file : List Raw} {n d m l} (h : lookup (file.filter (kept n d)) m = some l) :
    l.node ≠ n ∧ l.device ≠ d := by
  obtain ⟨r, hr, hp⟩ := mem_lookup h
  have := (List.mem_filter.mp hr).2
  simp only [kept, hp] at this
  simpa using this

theorem pairResets : PairResets server := by
  intro file n d fs hd hfs
  have hnew : parse ⟨n, d :: fs⟩ = some ⟨n, d, fs, []⟩ := by
    simp [parse, hd, words_flags fs hfs]
  have hone : ∀ m, lookup [⟨n, d :: fs⟩] m = if n = m then some ⟨n, d, fs, []⟩ else none := by
    intro m
    simp only [lookup, List.filterMap_cons, hnew, List.filterMap_nil, List.find?_cons,
      List.find?_nil]
    cases hb : (n == m) <;> simp_all
  simp only [server, pair, lookup_append]
  constructor
  · cases hk : lookup (file.filter (kept n d)) n with
    | none => simp [hone]
    | some l => exact absurd (lookup_parse hk) (lookup_kept hk).1
  · intro m l hm h
    cases hk : lookup (file.filter (kept n d)) m with
    | some l' =>
      rw [hk] at h
      cases h
      exact (lookup_kept hk).2
    | none =>
      rw [hk, hone] at h
      simp at h
      exact absurd h.1.symm hm

end Forward
