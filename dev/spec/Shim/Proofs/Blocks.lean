import Shim.Spec

/-! Proofs of (6), (7) and (8), the promises about blocks. Agent-owned. -/

namespace Shim.Blocks

theorem lt_of_get {l : List α} {k : Nat} {x : α} (h : l[k]? = some x) : k < l.length :=
  (List.getElem?_eq_some_iff.mp h).1

/-! ## The hub -/

/-- What the hub's history looks like in every state: each delta it sent leads from one document
it stood at to the next, and a cursor names one document. -/
structure HubInv (h : Hub) : Prop where
  cur : (h.epoch, h.seq, h.doc) ∈ h.seen
  old : ∀ e n d, (e, n, d) ∈ h.seen → e < h.epoch ∨ (e = h.epoch ∧ n ≤ h.seq)
  uniq : ∀ e n d d', (e, n, d) ∈ h.seen → (e, n, d') ∈ h.seen → d = d'
  sent : ∀ e n p, (e, n, p) ∈ h.sent →
    ∃ m d, n = m + 1 ∧ (e, m, d) ∈ h.seen ∧ p.i ≤ d.length ∧ (e, n, p.on d) ∈ h.seen

theorem init_inv : HubInv Hub.init := by
  refine ⟨by simp [Hub.init], ?_, ?_, ?_⟩
  · intro e n d hm; simp [Hub.init] at hm; omega
  · intro e n d d' h1 h2; simp [Hub.init] at h1 h2; rw [h1.2.2, h2.2.2]
  · intro e n p hm; simp [Hub.init] at hm

theorem put_inv {h : Hub} {p : Put} (hi : HubInv h) (hp : p.i ≤ h.doc.length) :
    HubInv (h.put p).1 := by
  obtain ⟨cur, old, uniq, sent⟩ := hi
  refine ⟨by simp [Hub.put], ?_, ?_, ?_⟩
  · intro e n d hm
    simp only [Hub.put, List.mem_cons, Prod.mk.injEq] at hm ⊢
    rcases hm with ⟨rfl, rfl, rfl⟩ | hm
    · right; exact ⟨rfl, Nat.le_refl _⟩
    · rcases old e n d hm with h1 | ⟨h1, h2⟩
      · left; exact h1
      · right; exact ⟨h1, by omega⟩
  · intro e n d d' h1 h2
    simp only [Hub.put, List.mem_cons, Prod.mk.injEq] at h1 h2
    rcases h1 with ⟨rfl, rfl, rfl⟩ | h1 <;> rcases h2 with ⟨h2e, h2n, rfl⟩ | h2
    · rfl
    · rcases old _ _ _ h2 with h | ⟨_, h⟩ <;> omega
    · rcases old _ _ _ h1 with h | ⟨_, h⟩ <;> omega
    · exact uniq _ _ _ _ h1 h2
  · intro e n q hm
    simp only [Hub.put, List.mem_cons, Prod.mk.injEq] at hm
    rcases hm with ⟨rfl, rfl, rfl⟩ | hm
    · exact ⟨h.seq, h.doc, rfl, List.mem_cons_of_mem _ cur, hp, List.mem_cons_self⟩
    · obtain ⟨m, d, h1, h2, h3, h4⟩ := sent e n q hm
      exact ⟨m, d, h1, List.mem_cons_of_mem _ h2, h3, List.mem_cons_of_mem _ h4⟩

theorem restart_inv {h : Hub} (fresh : List Nat) (hi : HubInv h) : HubInv (h.restart fresh) := by
  obtain ⟨cur, old, uniq, sent⟩ := hi
  refine ⟨by simp [Hub.restart], ?_, ?_, ?_⟩
  · intro e n d hm
    simp only [Hub.restart, List.mem_cons, Prod.mk.injEq] at hm ⊢
    rcases hm with ⟨rfl, rfl, rfl⟩ | hm
    · right; exact ⟨rfl, Nat.le_refl _⟩
    · rcases old e n d hm with h1 | ⟨h1, _⟩ <;> left <;> omega
  · intro e n d d' h1 h2
    simp only [Hub.restart, List.mem_cons, Prod.mk.injEq] at h1 h2
    rcases h1 with ⟨rfl, rfl, rfl⟩ | h1 <;> rcases h2 with ⟨h2e, h2n, rfl⟩ | h2
    · rfl
    · rcases old _ _ _ h2 with h | ⟨_, h⟩ <;> omega
    · rcases old _ _ _ h1 with h | ⟨_, h⟩ <;> omega
    · exact uniq _ _ _ _ h1 h2
  · intro e n q hm
    obtain ⟨m, d, h1, h2, h3, h4⟩ := sent e n q hm
    exact ⟨m, d, h1, List.mem_cons_of_mem _ h2, h3, List.mem_cons_of_mem _ h4⟩

theorem deliver_hub (I : Impl) (s : Sys) (l : Line) : (deliver I s l).hub = s.hub := rfl

theorem put_hub (I : Impl) (s : Sys) (p : Put) (lost : Bool) :
    (s.put I p lost).hub = (s.hub.put p).1 := by
  unfold Sys.put; cases lost <;> rfl

theorem step_hub (I : Impl) (s : Sys) (st : Step) (hi : HubInv s.hub) :
    HubInv (step I s st).hub := by
  cases st with
  | append v lost => simp only [step, put_hub]; exact put_inv hi (Nat.le_refl _)
  | set i v lost =>
    simp only [step]
    split
    · rename_i h; rw [put_hub]; exact put_inv hi (by simp; omega)
    · exact hi
  | prune k => exact ⟨hi.cur, hi.old, hi.uniq, hi.sent⟩
  | restart fresh cut => exact restart_inv fresh hi
  | snapshot cut => exact hi
  | replay k => simp only [step]; split <;> exact hi

theorem run_hub (I : Impl) (steps : List Step) : HubInv (run I steps).hub := by
  unfold run
  generalize hs : Sys.init = s
  have h : HubInv s.hub := hs ▸ init_inv
  clear hs
  induction steps generalizing s with
  | nil => exact h
  | cons st steps ih => exact ih _ (step_hub I s st h)

/-! ## What `take` does with a delta -/

/-- A delta leaves the replica as it is, makes a live one wait (and ask), or is applied as the
next one of its epoch: to a block it holds, a block it does not hold, or a new block. -/
theorem take_delta (r : Rep) (e n : Nat) (p : Put) :
    take r (.delta e n p) = (r, false) ∨
    (∃ h seq base, r = .live h seq base ∧ take r (.delta e n p) = (.waiting (some h), true)) ∨
    (∃ h seq base x, r = .live h seq base ∧ h.epoch = e ∧ n = seq + 1 ∧
      h.blocks[p.i]? = some (some x) ∧
      take r (.delta e n p) = (.live { h with blocks := h.blocks.set p.i (some p.v) } n base, false)) ∨
    (∃ h seq base, r = .live h seq base ∧ h.epoch = e ∧ n = seq + 1 ∧ h.blocks[p.i]? = some none ∧
      take r (.delta e n p) = (.live h n base, false)) ∨
    (∃ h seq base, r = .live h seq base ∧ h.epoch = e ∧ n = seq + 1 ∧ h.blocks[p.i]? = none ∧
      p.i = h.blocks.length ∧
      take r (.delta e n p) = (.live { h with blocks := h.blocks ++ [some p.v] } n base, false)) := by
  cases r with
  | waiting held => left; rfl
  | live h seq base =>
    by_cases he : h.epoch = e
    · by_cases hn : n ≤ seq
      · left; simp [take, he, hn]
      · by_cases hn' : n = seq + 1
        · subst hn'
          cases hx : h.blocks[p.i]? with
          | none =>
            by_cases hl : p.i = h.blocks.length
            · right; right; right; right
              exact ⟨h, seq, base, rfl, he, rfl, hx, hl, by simp [take, he, hl]⟩
            · right; left
              exact ⟨h, seq, base, rfl, by simp [take, he, hx, hl]⟩
          | some x =>
            cases x with
            | none =>
              right; right; right; left
              exact ⟨h, seq, base, rfl, he, rfl, hx, by simp [take, he, hx]⟩
            | some x =>
              right; right; left
              exact ⟨h, seq, base, x, rfl, he, rfl, hx, by simp [take, he, hx]⟩
        · right; left
          exact ⟨h, seq, base, rfl, by simp [take, he, hn, hn']⟩
    · right; left
      exact ⟨h, seq, base, rfl, by simp [take, he]⟩

theorem deliver_delta (s : Sys) (e n : Nat) (p : Put) :
    deliver blocks s (.delta e n p) =
      { s with rep := (take s.rep (.delta e n p)).1,
               asks := if (take s.rep (.delta e n p)).2 then s.asks + 1 else s.asks } := rfl

/-! ## Snapshots and changes, block by block -/

theorem merge_length (held : Option Held) (e b : Nat) (bs : List Nat) :
    (merge held e b bs).length = b + bs.length := by
  simp [merge]

theorem merge_below {held : Option Held} {e b j : Nat} {bs : List Nat} (hj : j < b) :
    (merge held e b bs)[j]? =
      some (match held with
        | some h => if h.epoch = e then (h.blocks[j]?).getD none else none
        | none => none) := by
  rw [merge, List.getElem?_append_left (by simpa using hj), List.getElem?_map, List.getElem?_range hj]
  rfl

theorem merge_above {held : Option Held} {e b j : Nat} {bs : List Nat} (hj : b ≤ j) :
    (merge held e b bs)[j]? = (bs[j - b]?).map some := by
  rw [merge, List.getElem?_append_right (by simpa using hj)]
  simp

theorem merge_agrees (held : Option Held) (e b : Nat) (doc : List Nat) (hb : b ≤ doc.length) :
    Agrees (merge held e b (doc.drop b)) doc b := by
  refine ⟨by simp [merge_length]; omega, fun j w hj hw => ?_⟩
  rw [merge_above hj, List.getElem?_drop]
  have : b + (j - b) = j := by omega
  simp [this, hw]

theorem snapshot_insync (s : Sys) (cut : Nat) :
    InSync (deliver blocks s (s.hub.snapshot cut)) :=
  ⟨rfl, rfl, merge_agrees _ _ _ _ (Nat.min_le_right _ _)⟩

theorem agrees_set {bs : List (Option Nat)} {doc : List Nat} {b i v : Nat}
    (ha : Agrees bs doc b) (hi : i < bs.length) :
    Agrees (bs.set i (some v)) (doc.set i v) b := by
  obtain ⟨hl, ha⟩ := ha
  refine ⟨by simp [hl], fun j w hj hw => ?_⟩
  by_cases hij : i = j
  · subst hij
    rw [List.getElem?_set_self (by omega)] at hw
    rw [List.getElem?_set_self hi]
    simp_all
  · rw [List.getElem?_set_ne hij] at hw ⊢
    exact ha j w hj hw

theorem agrees_append {bs : List (Option Nat)} {doc : List Nat} {b v : Nat}
    (ha : Agrees bs doc b) : Agrees (bs ++ [some v]) (doc ++ [v]) b := by
  obtain ⟨hl, ha⟩ := ha
  refine ⟨by simp [hl], fun j w hj hw => ?_⟩
  rcases Nat.lt_or_ge j doc.length with h | h
  · rw [List.getElem?_append_left h] at hw
    rw [List.getElem?_append_left (by omega)]
    exact ha j w hj hw
  · rw [List.getElem?_append_right h] at hw
    rw [List.getElem?_append_right (by omega), hl]
    cases hjd : j - doc.length <;> simp_all

/-- A change to a block the replica does not hold leaves what it agrees on. -/
theorem agrees_unheld {bs : List (Option Nat)} {doc : List Nat} {b i v : Nat}
    (ha : Agrees bs doc b) (hx : bs[i]? = some none) : Agrees bs (doc.set i v) b := by
  obtain ⟨hl, ha⟩ := ha
  refine ⟨by simp [hl], fun j w hj hw => ?_⟩
  by_cases hij : i = j
  · subst hij
    have hlt : i < doc.length := hl ▸ lt_of_get hx
    have := ha i (doc[i]'hlt) hj (by simp [hlt])
    rw [hx] at this
    simp at this
  · rw [List.getElem?_set_ne hij] at hw
    exact ha j w hj hw

/-! ## (7) One resync -/

def AsksInv (s : Sys) : Prop :=
  s.asks = (match s.rep with | .live .. => 0 | .waiting _ => 1)

theorem deliver_asks {s : Sys} (l : Line) (hs : AsksInv s) : AsksInv (deliver blocks s l) := by
  cases l with
  | snapshot e n b bs => rfl
  | delta e n p =>
    unfold AsksInv at hs ⊢
    rw [deliver_delta]
    rcases take_delta s.rep e n p with ht | ⟨h, seq, base, hr, ht⟩ | ⟨h, seq, base, x, hr, -, -, -, ht⟩ |
        ⟨h, seq, base, hr, -, -, -, ht⟩ | ⟨h, seq, base, hr, -, -, -, -, ht⟩ <;>
      simp only [ht] <;> simp_all

theorem put_asks {s : Sys} (p : Put) (lost : Bool) (hs : AsksInv s) :
    AsksInv (s.put blocks p lost) := by
  unfold Sys.put
  cases lost
  · exact deliver_asks _ hs
  · exact hs

theorem step_asks (s : Sys) (st : Step) (hs : AsksInv s) : AsksInv (step blocks s st) := by
  cases st with
  | append v lost => exact put_asks _ lost hs
  | set i v lost =>
    simp only [step]; split
    · exact put_asks _ lost hs
    · exact hs
  | prune k => exact hs
  | restart fresh cut => exact deliver_asks _ hs
  | snapshot cut => exact deliver_asks _ hs
  | replay k =>
    simp only [step]; split
    · exact deliver_asks _ hs
    · exact hs

theorem oneResync : OneResync blocks := by
  intro steps
  refine ⟨?_, fun cut => snapshot_insync _ cut⟩
  unfold run
  generalize hs : Sys.init = s
  have h : AsksInv s := by subst hs; rfl
  clear hs
  induction steps generalizing s with
  | nil => exact h
  | cons st steps ih => exact ih _ (step_asks s st h)

/-! ## (8) No silent divergence from the base on -/

theorem faithful_seen {s s' : Sys} (hr : s'.rep = s.rep) (hseen : ∀ x ∈ s.hub.seen, x ∈ s'.hub.seen)
    (hf : Faithful s) : Faithful s' := by
  unfold Faithful at hf ⊢
  rw [hr]
  split
  · rename_i h n b hrep
    simp only [hrep] at hf
    obtain ⟨d, h1, h2⟩ := hf
    exact ⟨d, hseen _ h1, h2⟩
  · trivial

theorem deliver_delta_faithful {s : Sys} {e n : Nat} {p : Put} (hi : HubInv s.hub)
    (hm : (e, n, p) ∈ s.hub.sent) (hf : Faithful s) : Faithful (deliver blocks s (.delta e n p)) := by
  rw [deliver_delta]
  unfold Faithful at hf ⊢
  have next : ∀ h seq base, s.rep = .live h seq base → h.epoch = e → n = seq + 1 →
      ∃ d, (e, seq, d) ∈ s.hub.seen ∧ Agrees h.blocks d base ∧ p.i ≤ d.length ∧
        (e, n, p.on d) ∈ s.hub.seen := by
    intro h seq base hr he hn
    simp only [hr] at hf
    obtain ⟨d, hd, ha⟩ := hf
    obtain ⟨m, d0, hmn, hd0, hpi, hnext⟩ := hi.sent _ _ _ hm
    have : m = seq := by omega
    subst this he
    have := hi.uniq _ _ _ _ hd hd0
    subst this
    exact ⟨d, hd, ha, hpi, hnext⟩
  rcases take_delta s.rep e n p with ht | ⟨h, seq, base, hr, ht⟩ | ⟨h, seq, base, x, hr, he, hn, hx, ht⟩ |
      ⟨h, seq, base, hr, he, hn, hx, ht⟩ | ⟨h, seq, base, hr, he, hn, hx, hl, ht⟩
  · rw [ht]; exact hf
  · rw [ht]; trivial
  · obtain ⟨d, -, ha, -, hnext⟩ := next h seq base hr he hn
    have hlt := lt_of_get hx
    have hon : p.on d = d.set p.i p.v := by simp [Put.on, ← ha.1, hlt]
    rw [ht]
    exact ⟨_, he ▸ hnext, hon ▸ agrees_set ha hlt⟩
  · obtain ⟨d, -, ha, -, hnext⟩ := next h seq base hr he hn
    have hlt := lt_of_get hx
    have hon : p.on d = d.set p.i p.v := by simp [Put.on, ← ha.1, hlt]
    rw [ht]
    exact ⟨_, he ▸ hnext, hon ▸ agrees_unheld ha hx⟩
  · obtain ⟨d, -, ha, -, hnext⟩ := next h seq base hr he hn
    have hon : p.on d = d ++ [p.v] := by simp [Put.on, ← ha.1, hl]
    rw [ht]
    exact ⟨_, he ▸ hnext, hon ▸ agrees_append ha⟩

theorem deliver_snapshot_faithful {s : Sys} (cut : Nat) (hi : HubInv s.hub) :
    Faithful (deliver blocks s (s.hub.snapshot cut)) :=
  ⟨_, hi.cur, merge_agrees _ _ _ _ (Nat.min_le_right _ _)⟩

theorem put_faithful {s : Sys} {p : Put} (lost : Bool) (hi : HubInv s.hub)
    (hp : p.i ≤ s.hub.doc.length) (hf : Faithful s) : Faithful (s.put blocks p lost) := by
  have hf' : Faithful { s with hub := (s.hub.put p).1 } :=
    faithful_seen (s := s) rfl (fun x hx => by simp only [Hub.put]; exact List.mem_cons_of_mem _ hx) hf
  unfold Sys.put
  cases lost
  · exact deliver_delta_faithful (put_inv hi hp) List.mem_cons_self hf'
  · exact hf'

theorem step_faithful (s : Sys) (st : Step) (hi : HubInv s.hub) (hf : Faithful s) :
    Faithful (step blocks s st) := by
  cases st with
  | append v lost => exact put_faithful lost hi (Nat.le_refl _) hf
  | set i v lost =>
    simp only [step]; split
    · rename_i h; exact put_faithful lost hi (by simp; omega) hf
    · exact hf
  | prune k => exact faithful_seen rfl (fun x hx => hx) hf
  | restart fresh cut =>
    exact deliver_snapshot_faithful (s := { s with hub := s.hub.restart fresh }) cut (restart_inv fresh hi)
  | snapshot cut => exact deliver_snapshot_faithful cut hi
  | replay k =>
    simp only [step]; split
    · rename_i e n p hk
      exact deliver_delta_faithful hi (List.mem_of_getElem? hk) hf
    · exact hf

theorem noSilentDivergenceFromBase : NoSilentDivergenceFromBase blocks := by
  intro steps
  unfold run
  generalize hs : Sys.init = s
  have h : HubInv s.hub ∧ Faithful s := by subst hs; exact ⟨init_inv, trivial⟩
  clear hs
  induction steps generalizing s with
  | nil => exact h.2
  | cons st steps ih => exact ih _ ⟨step_hub _ s st h.1, step_faithful s st h.1 h.2⟩

/-! ## (6) Held history is kept -/

/-- While the hub keeps block `i` and epoch `E`: the replica holds it, and every delta about it
was sent at or before `n0`, the `seq` the replica has passed. -/
structure Keep (s : Sys) (E i v n0 : Nat) : Prop where
  epoch : s.hub.epoch = E
  doc : s.hub.doc[i]? = some v
  seq : n0 ≤ s.hub.seq
  sent : ∀ e n p, (e, n, p) ∈ s.hub.sent → e = E → n0 < n → p.i ≠ i
  held : ∃ h, s.rep.held = some h ∧ h.epoch = E ∧ h.blocks[i]? = some (some v)
  live : ∀ h n b, s.rep = .live h n b → n0 ≤ n

theorem deliver_delta_keep {s : Sys} {E i v n0 e n : Nat} {p : Put} (hk : Keep s E i v n0)
    (hp : e = E → n0 < n → p.i ≠ i) : Keep (deliver blocks s (.delta e n p)) E i v n0 := by
  obtain ⟨hep, hdoc, hseq, hsent, ⟨h0, hh, hhe, hhi⟩, hlive⟩ := hk
  rw [deliver_delta]
  have same : ∀ h seq base, s.rep = .live h seq base → h = h0 ∧ n0 ≤ seq := by
    intro h seq base hr
    simp only [hr, Rep.held, Option.some.injEq] at hh
    exact ⟨hh, hlive _ _ _ hr⟩
  rcases take_delta s.rep e n p with ht | ⟨h, seq, base, hr, ht⟩ | ⟨h, seq, base, x, hr, he, hn, hx, ht⟩ |
      ⟨h, seq, base, hr, he, hn, hx, ht⟩ | ⟨h, seq, base, hr, he, hn, hx, hl, ht⟩ <;>
    refine ⟨hep, hdoc, hseq, hsent, ?_, ?_⟩ <;> simp only [ht]
  · exact ⟨h0, hh, hhe, hhi⟩
  · exact hlive
  · obtain ⟨rfl, -⟩ := same h seq base hr
    simp only [hr, Rep.held] at hh
    exact ⟨_, rfl, hhe, hhi⟩
  · intro _ _ _ hx; cases hx
  all_goals
    obtain ⟨rfl, hle⟩ := same h seq base hr
    have hpi : p.i ≠ i := hp (by omega) (by omega)
  · exact ⟨_, rfl, hhe, by rw [List.getElem?_set_ne hpi]; exact hhi⟩
  · intro _ _ _ hx; cases hx; omega
  · exact ⟨_, rfl, hhe, hhi⟩
  · intro _ _ _ hx; cases hx; omega
  · exact ⟨_, rfl, hhe, by rw [List.getElem?_append_left (lt_of_get hhi)]; exact hhi⟩
  · intro _ _ _ hx; cases hx; omega

theorem put_keep {s : Sys} {E i v n0 : Nat} {p : Put} (lost : Bool) (hk : Keep s E i v n0)
    (hpi : p.i ≠ i) : Keep (s.put blocks p lost) E i v n0 := by
  have hlt : i < s.hub.doc.length := lt_of_get hk.doc
  have hk' : Keep { s with hub := (s.hub.put p).1 } E i v n0 := by
    refine ⟨hk.epoch, ?_, by simp only [Hub.put]; have := hk.seq; omega, ?_, hk.held, hk.live⟩
    · simp only [Hub.put, Put.on]
      split
      · rw [List.getElem?_set_ne hpi]; exact hk.doc
      · rw [List.getElem?_append_left hlt]; exact hk.doc
    · intro e n q hm
      simp only [Hub.put, List.mem_cons, Prod.mk.injEq] at hm
      rcases hm with ⟨rfl, rfl, rfl⟩ | hm
      · intro _ _; exact hpi
      · exact hk.sent e n q hm
  unfold Sys.put
  cases lost
  · exact deliver_delta_keep hk' (fun _ _ => hpi)
  · exact hk'

theorem step_keep {s : Sys} {E i v n0 : Nat} (st : Step) (hst : st.Keeps i) (hk : Keep s E i v n0) :
    Keep (step blocks s st) E i v n0 := by
  have hlt : i < s.hub.doc.length := lt_of_get hk.doc
  cases st with
  | append v' lost => exact put_keep lost hk (by simp only; omega)
  | set j v' lost =>
    simp only [step]; split
    · exact put_keep lost hk hst
    · exact hk
  | prune k => exact ⟨hk.epoch, hk.doc, hk.seq, hk.sent, hk.held, hk.live⟩
  | restart fresh cut => exact absurd hst id
  | snapshot cut =>
    obtain ⟨hep, hdoc, hseq, hsent, ⟨h, hh, hhe, hhi⟩, _⟩ := hk
    refine ⟨hep, hdoc, hseq, hsent, ⟨_, rfl, hep, ?_⟩, ?_⟩
    · show (merge s.rep.held s.hub.epoch _ _)[i]? = _
      rcases Nat.lt_or_ge i (min (s.hub.dropped + cut) s.hub.doc.length) with hb | hb
      · rw [merge_below hb, hh]; simp [hhe, hep, hhi]
      · rw [merge_above hb, List.getElem?_drop]
        have : min (s.hub.dropped + cut) s.hub.doc.length +
            (i - min (s.hub.dropped + cut) s.hub.doc.length) = i := by omega
        simp [this, hdoc]
    · intro h n b hr
      simp only [step, deliver, Hub.snapshot, blocks, take, Rep.live.injEq] at hr
      omega
  | replay k =>
    simp only [step]; split
    · rename_i e n p hm
      exact deliver_delta_keep hk (hk.sent e n p (List.mem_of_getElem? hm))
    · exact hk

theorem heldHistoryKept : HeldHistoryKept blocks := by
  intro steps more i v hc hh hmore
  have hi := run_hub blocks steps
  have hrun : run blocks (steps ++ more) = more.foldl (step blocks) (run blocks steps) := by
    simp [run, List.foldl_append]
  rw [hrun]
  generalize run blocks steps = s at *
  have hk : Keep s s.hub.epoch i v s.hub.seq := by
    unfold Current at hc
    obtain ⟨hdoc, hheld⟩ := hh
    split at hc
    · rename_i h n b hr
      refine ⟨rfl, hdoc, Nat.le_refl _, ?_, ?_, ?_⟩
      · intro e n p hm he hn
        obtain ⟨m, d, _, _, _, hnext⟩ := hi.sent e n p hm
        rcases hi.old _ _ _ hnext with h1 | ⟨_, h1⟩ <;> omega
      · simp only [hr, Rep.held] at hheld ⊢
        exact ⟨h, rfl, hheld⟩
      · intro h' n' b' hr'
        rw [hr] at hr'
        cases hr'
        omega
    · exact absurd hc id
  clear hc hh hrun
  generalize s.hub.epoch = E at hk
  generalize s.hub.seq = n0 at hk
  induction more generalizing s with
  | nil =>
    obtain ⟨hep, hdoc, _, _, ⟨h, hh, hhe, hhi⟩, _⟩ := hk
    refine ⟨hdoc, ?_⟩
    simp [hh, hhe, hhi, hep]
  | cons st more ih =>
    exact ih (fun st' h => hmore st' (by simp [h])) (step blocks s st) (step_hub blocks s st hi)
      (step_keep st (hmore st (by simp)) hk)

end Shim.Blocks
