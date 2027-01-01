import Shim.Spec

/-!
# Test vectors of the ops

`lake env lean --run Shim/OpsVectors.lean` prints `tests/contract/shim-ops-traces.json`: traces
of `Ops.lean` with the op lines each step sends, the ack it hands the client, and the state of the
client, the owner and the network after it. They are for the client of Neomoon's Emacs
(`neomoon-op-` of `neomoon-link.el`) to replay through its real functions, with a stand-in owner;
the daemon's own dedupe has its test in `session/shim.rs`. `dev/neom-spec` fails when the file is
not what this prints.
-/

namespace Shim.Ops.Vectors

structure Trace where
  name : String
  steps : List Step

def traces : List Trace :=
  [{ name := "an op is pending, then settled; a duplicate ack changes nothing",
     steps := [.act 1, .deliver 0 true, .dupAck 0, .ack 0, .ack 0] },
   { name := "a refused op leaves the view as if it never happened",
     steps := [.act 1, .act 2, .deliver 0 false, .deliver 0 true, .ack 0, .ack 0] },
   { name := "the ack is lost with the link: the op goes again once and is acted on once",
     steps := [.act 1, .deliver 0 true, .reconnect, .dup 0, .deliver 0 false, .deliver 0 false,
       .ack 0, .ack 0] },
   { name := "the line is lost and the editor restarts: the pending op is replayed once",
     steps := [.act 1, .act 2, .lose 0, .deliver 0 true, .restart, .reconnect, .deliver 0 true,
       .deliver 0 false, .ack 0, .ack 0, .reconnect] }]

/-- The op lines the client sends in this step. -/
def sentOf (s : Sys) : Step → List Nat
  | .act x => if (s.client.status x).isSome then [] else [x]
  | .reconnect => (reconnect s.client).2
  | _ => []

/-- The ack the client takes in this step. -/
def ackOf (s : Sys) : Step → Option (Nat × Bool)
  | .ack k => s.down[k]?
  | _ => none

def arr (xs : List String) : String := "[" ++ ", ".intercalate xs ++ "]"
def nums (xs : List Nat) : String := arr (xs.map toString)

def statusJson : Status → String
  | .pending => "\"pending\""
  | .settled => "\"settled\""
  | .refused => "\"refused\""

def ackJson (a : Nat × Bool) : String := s!"\{\"id\": {a.1}, \"ok\": {a.2}}"

def stepJson : Step → String
  | .act x => s!"\"do\": \"act\", \"id\": {x}"
  | .deliver k ok => s!"\"do\": \"deliver\", \"line\": {k}, \"ok\": {ok}"
  | .dup k => s!"\"do\": \"dup\", \"line\": {k}"
  | .lose k => s!"\"do\": \"lose\", \"line\": {k}"
  | .ack k => s!"\"do\": \"ack\", \"ack\": {k}"
  | .dupAck k => s!"\"do\": \"dup ack\", \"ack\": {k}"
  | .loseAck k => s!"\"do\": \"lose ack\", \"ack\": {k}"
  | .reconnect => "\"do\": \"reconnect\""
  | .restart => "\"do\": \"restart\""

def sysJson (s : Sys) : String :=
  let ops := arr (s.client.ops.map fun p => s!"\{\"id\": {p.1}, \"status\": {statusJson p.2}}")
  s!"\"client\": \{\"ops\": {ops}, \"view\": {nums s.client.view}, " ++
    s!"\"inflight\": {nums s.client.inflight}}, " ++
    s!"\"owner\": \{\"applied\": {nums s.owner.applied}, " ++
    s!"\"answered\": {arr (s.owner.answered.reverse.map ackJson)}}, " ++
    s!"\"up\": {nums s.up}, \"down\": {arr (s.down.map ackJson)}"

def traceJson (t : Trace) : String :=
  let (_, out) := t.steps.foldl (fun (s, out) st =>
    let s' := step ops s st
    let j := "{" ++ stepJson st ++ ", \"sent\": " ++ nums (sentOf s st) ++ ", \"took\": " ++
      ((ackOf s st).elim "null" ackJson) ++ ", " ++ sysJson s' ++ "}"
    (s', out ++ [j])) (Sys.init, [])
  "    {\"name\": \"" ++ t.name ++ "\",\n      \"steps\": [\n        " ++
    ",\n        ".intercalate out ++ "]}"

def json : String :=
  "{\n  \"about\": \"written by dev/spec/Shim/OpsVectors.lean (dev/neom-spec vectors): do not edit\",\n" ++
    "  \"traces\": [\n" ++ ",\n".intercalate (traces.map traceJson) ++ "]\n}"

end Shim.Ops.Vectors

def main : IO Unit := IO.println Shim.Ops.Vectors.json
