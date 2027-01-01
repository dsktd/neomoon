import Forward.Spec

/-!
# Test vectors

`lake env lean --run Forward/Vectors.lean` prints `tests/contract/forward-traces.json`: allowlists,
what each line parses to, and where a stream of a node that asks for a name goes. The test
`traces_of_the_lean_model_replay` of neomoon-iroh's `allow.rs` replays them through `parse_line`
and `target` (node `i` is the key of 32 bytes `i + 1`). `dev/neom-spec` fails when the file is not
what this prints. A word must hold no space and no `#`: the model has no comments.
-/

namespace Forward.Vectors

structure Trace where
  name : String
  lines : List (Node × List String)
  /-- The names of the sockets in `fwd/all/`. -/
  all : List String := []
  asks : List (Node × String)

def traces : List Trace :=
  [{ name := "an old line reaches the gateway only",
     lines := [(0, ["neomoon-phone"]), (1, ["laptop", "readonly", "alarms"])],
     asks := [(0, "gateway"), (0, "graphs"), (1, "gateway"), (1, "design"), (2, "gateway")] },
   { name := "a line lists its services among its flags",
     lines := [(0, ["laptop", "+graphs", "secrets", "+design", "approve"]), (1, ["tab", "+graphs"])],
     asks := [(0, "gateway"), (0, "graphs"), (0, "design"), (0, "penpot"), (1, "graphs"),
       (1, "design"), (2, "graphs")] },
   { name := "a bad word makes the line ignored, and the node unknown",
     lines := [(0, ["laptop", "+Graphs"]), (1, ["tab", "+gateway"]), (2, ["box", "+"]),
       (3, ["pad", "graphs"]), (4, ["+graphs"]), (5, ["Laptop"]), (6, []),
       (7, ["ok", "+a_b-9", "+0"])],
     asks := [(0, "gateway"), (1, "gateway"), (2, "gateway"), (3, "graphs"), (4, "graphs"),
       (5, "gateway"), (6, "gateway"), (7, "a_b-9"), (7, "0"), (7, "gateway")] },
   { name := "a target name is only ever a listed service's",
     lines := [(0, ["laptop", "+graphs"])],
     asks := [(0, ""), (0, "Graphs"), (0, "../graphs"), (0, "graphs.sock"), (0, "graphs/x"),
       (0, "-graphs"), (0, "graphs "), (0, "GATEWAY"), (0, "proxy")] },
   { name := "the first line of a node counts",
     lines := [(0, ["bad", "+Nope"]), (0, ["laptop", "+graphs"]), (0, ["laptop", "+design"])],
     asks := [(0, "graphs"), (0, "design"), (0, "gateway")] },
   { name := "a long name",
     lines := [(0, ["a234567890123456789012345678901b", "+a234567890123456789012345678901b"]),
       (1, ["a234567890123456789012345678901bc"]),
       (2, ["tab", "+a234567890123456789012345678901bc"])],
     asks := [(0, "a234567890123456789012345678901b"), (1, "gateway"), (2, "gateway")] },
   { name := "a service for every node is for each that has an entry, listed or not",
     lines := [(0, ["phone", "readonly"]), (1, ["laptop", "+board", "+graphs"]), (2, ["pad", "+Bad"])],
     all := ["board", "gateway", "Bad", "../x"],
     asks := [(0, "board"), (0, "graphs"), (0, "gateway"), (0, "Bad"), (0, "../x"), (1, "board"),
       (1, "graphs"), (2, "board"), (3, "board"), (3, "gateway")] }]

def str (n : Name) : String := String.ofList n

def quote (s : String) : String := "\"" ++ s ++ "\""

def lineJson (r : Raw) : String :=
  let parsed := match parse r with
    | none => "null"
    | some l =>
      let fl := if l.flags.isEmpty then "-" else ",".intercalate (l.flags.map str)
      s!"\{\"device\": {quote (str l.device ++ " " ++ fl)}, \"services\": [" ++
        ", ".intercalate (l.services.map (quote ∘ str)) ++ "]}"
  s!"\{\"node\": {r.node}, \"words\": [" ++ ", ".intercalate (r.words.map (quote ∘ str)) ++
    s!"], \"parsed\": {parsed}}"

def targetStr : Target → String
  | .gateway => "gateway"
  | .service s => "service " ++ str s
  | .every s => "every " ++ str s
  | .refuse => "refuse"

def traceJson (t : Trace) : String :=
  let file : List Raw := t.lines.map fun (n, ws) => ⟨n, ws.map String.toList⟩
  let asks := t.asks.map fun (n, name) =>
    s!"\{\"node\": {n}, \"name\": {quote name}, \"target\": " ++
      quote (targetStr (target (t.all.map String.toList) file n name.toList)) ++ "}"
  "    {\"name\": \"" ++ t.name ++ "\",\n      \"lines\": [\n        " ++
    ",\n        ".intercalate (file.map lineJson) ++ "],\n      \"all\": [" ++
    ", ".intercalate (t.all.map quote) ++ "],\n      \"asks\": [\n        " ++
    ",\n        ".intercalate asks ++ "]}"

def json : String :=
  "{\n  \"about\": \"written by dev/spec/Forward/Vectors.lean (dev/neom-spec vectors): do not edit\",\n" ++
    "  \"traces\": [\n" ++ ",\n".intercalate (traces.map traceJson) ++ "]\n}"

end Forward.Vectors

def main : IO Unit := IO.println Forward.Vectors.json
