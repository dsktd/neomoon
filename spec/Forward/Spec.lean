import Forward.Model

/-!
# What a forward promises

The file to review. Each statement takes the server as a parameter, so `Proofs/` proves it of
`server` and `Controls.lean` refutes it of a broken one.
A change here needs a commit whose message has a line `Spec-change: <why>`.
-/

namespace Forward

/-- (1) A stream reaches a service only when it asked for it by name on `neomoon/1` and the node's
entry lists it. -/
def OnlyListed (I : Impl) : Prop :=
  ∀ all file n a s, I.route all file n a = .service s →
    a = .neomoon s ∧ ∃ l, lookup file n = some l ∧ s ∈ l.services

/-- (2) A node with no entry reaches nothing, whatever is for every node; a node whose entry lists
no service reaches the gateway or nothing when nothing is for every node. -/
def GatewayOnlyByDefault (I : Impl) : Prop :=
  ∀ all file n a, (lookup file n = none → I.route all file n a = .refuse) ∧
    (∀ l, lookup file n = some l → l.services = [] → all = [] →
      I.route all file n a = .gateway ∨ I.route all file n a = .refuse)

/-- (3) A stream on dumbpipe's ALPN goes to the gateway when the node has an entry, else nowhere,
whatever the entry lists. -/
def OldAlpnGatewayOnly (I : Impl) : Prop :=
  ∀ all file n, I.route all file n .dumbpipe = if (lookup file n).isSome then .gateway else .refuse

/-- (4) What is dialed is the gateway's socket for the gateway, the `fwd/` or `fwd/all/` socket of
the very name the stream asked for (a good service name), and nothing for a refusal. -/
def DialIsNameOnly (I : Impl) : Prop :=
  ∀ all file n a addr, I.dial (I.route all file n a) = some addr →
    (addr = .gatewaySock ∧ I.route all file n a = .gateway) ∨
    (∃ s, (addr = .fwd s ∨ addr = .fwdAll s) ∧ a = .neomoon s ∧ serviceName s = true)

/-- (5) Whatever is written to the file and when, after the watcher's next tick a connection that
is still open has the entry the file now gives its node: a changed or removed line has closed it. -/
def RevokeWithinTick (I : Impl) : Prop :=
  ∀ c es l, (run I c (es ++ [.tick])).entry = some l →
    lookup (run I c (es ++ [.tick])).file (run I c (es ++ [.tick])).node = some l

/-- (6) A pairing gives the node the device with the pairing's flags and no service, and leaves no
other node that device. -/
def PairResets (I : Impl) : Prop :=
  ∀ file n d fs, deviceName d = true → (∀ f ∈ fs, f ∈ flags) →
    lookup (I.pair file n d fs) n = some ⟨n, d, fs, []⟩ ∧
    ∀ m l, m ≠ n → lookup (I.pair file n d fs) m = some l → l.device ≠ d

/-- (7) A service with a socket in `fwd/all/` is for each node that has an entry, whatever that
lists, and for no other: a stream reaches it exactly when such a node asks for it by its name. -/
def EveryEntry (I : Impl) : Prop :=
  ∀ all file n a s, I.route all file n a = .every s ↔
    a = .neomoon s ∧ serviceName s = true ∧ s ∈ all ∧ (lookup file n).isSome

end Forward
