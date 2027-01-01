import Shim.Spec

/-!
# Test vectors of the blocks

`lake env lean --run Shim/BlockVectors.lean` prints `tests/contract/shim-blocks-traces.json`:
traces of `Blocks.lean` with every line the replica is sent and the state it is in after each
step. They are for the replica of Neomoon's Emacs (`neomoon-link.el`) to replay, not the daemon's:
the daemon's `Replica` replaces its document on a snapshot (`Control.takeReplaces`), and its hub
prunes only past 20 turns and 64 blocks, which these traces stand for with `prune`.
`dev/neom-spec` fails when the file is not what this prints.
-/

namespace Shim.Blocks.Vectors

structure Trace where
  name : String
  steps : List Step

def traces : List Trace :=
  [{ name := "a gap, a prune and the resync keep the blocks held below the new base",
     steps := [.snapshot 0, .append 1 false, .append 2 false, .append 3 false, .append 4 true,
       .set 3 5 false, .prune 2, .snapshot 0, .append 6 false] },
   { name := "a windowed snapshot, then the fill; a later windowed one keeps what it held",
     steps := [.append 1 false, .append 2 false, .append 3 false, .snapshot 2, .append 4 false,
       .snapshot 0, .set 1 7 false, .snapshot 3] },
   { name := "a duplicate, late lines, and a line of the old epoch after a restart",
     steps := [.snapshot 0, .append 1 false, .append 2 false, .replay 0, .append 3 true, .append 4 true,
       .replay 0, .replay 1, .snapshot 0, .restart [1, 2, 3, 4, 8] 3, .replay 0, .append 9 false,
       .snapshot 0] }]

/-- The lines the replica is sent in this step. -/
def linesOf (s : Sys) : Step → List Line
  | .append v lost => if lost then [] else [(s.hub.put ⟨s.hub.doc.length, v⟩).2]
  | .set i v lost =>
    if s.hub.dropped ≤ i ∧ i < s.hub.doc.length ∧ !lost then [(s.hub.put ⟨i, v⟩).2] else []
  | .prune _ => []
  | .restart fresh cut => [(s.hub.restart fresh).snapshot cut]
  | .snapshot cut => [s.hub.snapshot cut]
  | .replay k => match s.hub.sent[k]? with
    | some (e, n, p) => [.delta e n p]
    | none => []

def str (s : String) : String := "\"" ++ s ++ "\""
def arr (xs : List String) : String := "[" ++ ", ".intercalate xs ++ "]"
def nums (xs : List Nat) : String := arr (xs.map toString)
def held (xs : List (Option Nat)) : String := arr (xs.map fun x => x.elim "null" toString)

def lineJson : Line → String
  | .snapshot e n b bs =>
    s!"\{\"type\": \"snapshot\", \"epoch\": {e}, \"seq\": {n}, \"blocks_base\": {b}, \"blocks\": {nums bs}}"
  | .delta e n p =>
    s!"\{\"type\": \"delta\", \"epoch\": {e}, \"seq\": {n}, \"path\": \"/blocks/{p.i}\", \"value\": {p.v}}"

def stepJson : Step → String
  | .append v lost => s!"\"do\": \"append\", \"value\": {v}, \"lost\": {lost}"
  | .set i v lost => s!"\"do\": \"set\", \"block\": {i}, \"value\": {v}, \"lost\": {lost}"
  | .prune k => s!"\"do\": \"prune\", \"blocks\": {k}"
  | .restart fresh cut => s!"\"do\": \"restart\", \"blocks\": {nums fresh}, \"cut\": {cut}"
  | .snapshot cut => s!"\"do\": \"snapshot\", \"cut\": {cut}"
  | .replay k => s!"\"do\": \"replay\", \"newest\": {k}"

def repJson : Rep → String
  | .live h n b =>
    s!"\{\"state\": \"live\", \"epoch\": {h.epoch}, \"seq\": {n}, \"base\": {b}, \"blocks\": {held h.blocks}}"
  | .waiting none => "{\"state\": \"waiting\", \"held\": null}"
  | .waiting (some h) =>
    s!"\{\"state\": \"waiting\", \"held\": \{\"epoch\": {h.epoch}, \"blocks\": {held h.blocks}}}"

def traceJson (t : Trace) : String :=
  let (_, out) := t.steps.foldl (fun (s, out) st =>
    let s' := step blocks s st
    let j := "{" ++ stepJson st ++ ", \"sent\": " ++ arr ((linesOf s st).map lineJson) ++
      s!", \"hub\": \{\"epoch\": {s'.hub.epoch}, \"seq\": {s'.hub.seq}, \"dropped\": {s'.hub.dropped}, " ++
      s!"\"blocks\": {nums s'.hub.doc}}, \"replica\": {repJson s'.rep}, \"asks\": {s'.asks}}"
    (s', out ++ [j])) (Sys.init, [])
  "    {\"name\": " ++ str t.name ++ ",\n      \"steps\": [\n        " ++
    ",\n        ".intercalate out ++ "]}"

def json : String :=
  "{\n  \"about\": \"written by dev/spec/Shim/BlockVectors.lean (dev/neom-spec vectors): do not edit\",\n" ++
    "  \"start\": {\"replica\": {\"state\": \"waiting\", \"held\": null}, \"asks\": 1},\n" ++
    "  \"traces\": [\n" ++ ",\n".intercalate (traces.map traceJson) ++ "]\n}"

end Shim.Blocks.Vectors

def main : IO Unit := IO.println Shim.Blocks.Vectors.json
