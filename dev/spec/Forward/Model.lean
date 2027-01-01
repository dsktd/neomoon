/-!
# Service forwards over iroh, as a model

What a stream of a remote client may reach (`allow.rs` and `serve` of
`container/services/neomoon-iroh`, tracker 642). The allowlist is a list of lines; a line names a
node, its device, its flags and the services (`+name` words) it may reach besides the gateway. A
line with a word the parser does not know is ignored, and a node's entry is its first line that
parses. A stream comes on the old ALPN (dumbpipe's, which names no target and is the gateway's) or
on `neomoon/1` with a target name; it goes to the gateway's socket, to the socket of one service in
the proxy's `fwd/` directory, to one in its `fwd/all/`, which holds those for every node with an
entry, or nowhere. A connection keeps the entry it was opened with, and its
watcher, on each tick, closes it when the node's entry in the file is no longer that one.

Names are lists of characters (so the kernel can evaluate them); node ids are numbers.

Left out: the wire (the target line, its length and timeout, `ok`/`no`), the stream cap, the
gateway's own rules (the flags), the proxy behind a service's socket, the clock (a tick is the
watcher's 5 s), and several connections of one node (each is its own copy).
-/

namespace Forward

abbrev Node := Nat
abbrev Name := List Char

def gateway : Name := ['g', 'a', 't', 'e', 'w', 'a', 'y']

def flags : List Name :=
  [['r', 'e', 'a', 'd', 'o', 'n', 'l', 'y'], ['s', 'e', 'c', 'r', 'e', 't', 's'],
   ['a', 'p', 'p', 'r', 'o', 'v', 'e'], ['a', 'l', 'a', 'r', 'm', 's']]

def lowerDigit (c : Char) : Bool := ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9')

/-- `[a-z0-9][a-z0-9-]{0,31}`. -/
def deviceName (s : Name) : Bool :=
  match s with
  | [] => false
  | c :: _ => lowerDigit c && s.length ≤ 32 && s.all (fun c => lowerDigit c || c = '-')

/-- `[a-z0-9][a-z0-9_-]{0,31}`, and not `gateway`. -/
def serviceName (s : Name) : Bool :=
  match s with
  | [] => false
  | c :: _ => lowerDigit c && s.length ≤ 32 && s.all (fun c => lowerDigit c || c = '-' || c = '_') &&
      s != gateway

/-- A line of the file as written: the node, then the words after its id. -/
structure Raw where
  node : Node
  words : List Name
deriving DecidableEq, Repr

/-- A line that parsed. -/
structure Line where
  node : Node
  device : Name
  flags : List Name
  services : List Name
deriving DecidableEq, Repr

/-- The words after the device name, sorted into flags and services, or none on a word that is
neither a known flag nor `+` and a service's name. -/
def words : List Name → Option (List Name × List Name)
  | [] => some ([], [])
  | w :: rest =>
    (words rest).bind fun (fs, ss) =>
      if w ∈ flags then some (w :: fs, ss)
      else match w with
        | '+' :: s => if serviceName s then some (fs, s :: ss) else none
        | _ => none

def parse (r : Raw) : Option Line :=
  match r.words with
  | [] => none
  | d :: rest =>
    if deviceName d then (words rest).map fun (fs, ss) => ⟨r.node, d, fs, ss⟩ else none

/-- The node's entry: its first line that parses. -/
def lookup (file : List Raw) (n : Node) : Option Line :=
  (file.filterMap parse).find? (·.node == n)

inductive Target where
  | gateway
  | service (s : Name)
  /-- A service that every node with an entry may reach. -/
  | every (s : Name)
  | refuse
deriving DecidableEq, Repr

/-- `Entry::target`: where a stream of the line's node that asks for `name` goes, when `all` are the
names of the sockets in `fwd/all/`. -/
def Line.target (l : Line) (all : List Name) (name : Name) : Target :=
  if name = gateway then .gateway
  else if serviceName name = false then .refuse
  else if name ∈ all then .every name
  else if name ∈ l.services then .service name
  else .refuse

/-- `allow::target`. -/
def target (all : List Name) (file : List Raw) (n : Node) (name : Name) : Target :=
  match lookup file n with
  | none => .refuse
  | some l => l.target all name

/-- What a stream starts with. -/
inductive Ask where
  /-- dumbpipe's ALPN, `hello`: no target. -/
  | dumbpipe
  /-- `neomoon/1`, `neomoon 1 <name>`. -/
  | neomoon (name : Name)
deriving DecidableEq, Repr

/-- What the server dials: the gateway's tunnel socket, or a socket of the proxy's `fwd/` or of its
`fwd/all/`. There is no other kind of address: no TCP, no path a client names. -/
inductive Addr where
  | gatewaySock
  | fwd (s : Name)
  | fwdAll (s : Name)
deriving DecidableEq, Repr

/-- A server: where a stream goes, what it dials for that, when the watcher keeps a connection
open, and what a pairing makes of the file. -/
structure Impl where
  route : List Name → List Raw → Node → Ask → Target
  dial : Target → Option Addr
  /-- Keep a connection of the node, opened with this entry, open under the file? -/
  keep : List Raw → Node → Line → Bool
  /-- The file after the node pairs as the device with the flags. -/
  pair : List Raw → Node → Name → List Name → List Raw

def route (all : List Name) (file : List Raw) (n : Node) : Ask → Target
  | .dumbpipe => target all file n gateway
  | .neomoon name => target all file n name

def dial : Target → Option Addr
  | .gateway => some .gatewaySock
  | .service s => some (.fwd s)
  | .every s => some (.fwdAll s)
  | .refuse => none

/-- A line `pair::allow` keeps when node `n` pairs as device `d`: one of another node and another
device, or one that does not parse. -/
def kept (n : Node) (d : Name) (r : Raw) : Bool :=
  match parse r with
  | some l => l.node != n && l.device != d
  | none => true

/-- `pair::allow`: lines of the same node or the same device go, the new one is appended. -/
def pair (file : List Raw) (n : Node) (d : Name) (fs : List Name) : List Raw :=
  file.filter (kept n d) ++ [⟨n, d :: fs⟩]

/-- The server as it is. -/
def server : Impl :=
  ⟨route, dial, fun file n l => lookup file n == some l, pair⟩

/-! ## A connection and its watcher -/

structure Conn where
  file : List Raw
  node : Node
  /-- The entry it was opened with; none once it is closed. -/
  entry : Option Line

inductive Event where
  /-- The file is written. -/
  | edit (file : List Raw)
  /-- The watcher looks. -/
  | tick
deriving DecidableEq, Repr

def step (I : Impl) (c : Conn) : Event → Conn
  | .edit f => { c with file := f }
  | .tick =>
    match c.entry with
    | none => c
    | some l => if I.keep c.file c.node l then c else { c with entry := none }

def run (I : Impl) (c : Conn) (es : List Event) : Conn := es.foldl (step I) c

end Forward
