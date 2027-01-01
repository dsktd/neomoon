# The iroh toolbox

What iroh offers for moving data between Neomoon's hosts, devices and roles, what each part suits, and
what Neomoon uses today. A design that moves such data names the part it uses, or says why none.

[iroh](https://iroh.computer) connects two endpoints, each known by its public key, over encrypted
QUIC: directly when it can, else through a relay that cannot read the traffic. A protocol on top is
named by its ALPN, and one endpoint can serve several. The parts below are such protocols, or crates
that help endpoints find each other.

Checked on 2026-12-26 against the source of iroh 1.6.0 (Neomoon builds with 1.7.0 since), and of the main
branch of `iroh-gossip` (0.103.0), `iroh-blobs` (0.105.0) and `iroh-docs` (0.101.0). What is marked
_unchecked_ was not read. Looked at again on 2027-01-01, from the projects' pages. Before building on a crate look again at its version: they move fast.

## Which one

| The data                                                        | The part               | In Neomoon today                    |
| --------------------------------------------------------------- | ---------------------- | ----------------------------------- |
| A question and its answer, a command, a byte stream between two | An own protocol        | Yes, four of them (below)           |
| A small notice that all hosts should get now                    | Gossip (`iroh-gossip`) | No                                  |
| A file, large or wanted by several, that must arrive whole      | Blobs (`iroh-blobs`)   | No                                  |
| Small records that several hosts change, also while offline     | Docs (`iroh-docs`)     | No                                  |
| Live sound or pictures, where late is worse than lost           | Datagrams, media       | No                                  |
| Finding a host on the same network without a server             | mDNS address lookup    | No; the phone's LAN path is by hand |

Within one host none of this is needed: roles share `~/claude` and talk through files, Unix sockets and
the bus.

## An own protocol

A connection carries any number of streams, each ordered and reliable. `Router` hands a connection to
the handler of its ALPN. This is the default for anything between two known ends, and the smallest:
no store, no extra crate.

Today:

- `neomoon-run/1` (`core/neomoon-run/`): reading commands on another host and short notes from a role
  to a role there (`docs/remote-run.md`), the launcher's commits, as git's own bytes
  (`docs/host-commits.md`), the sessions there, read only (`docs/session-shim.md`), also for a device paired
  with the asking host, whose gateway relays them (`docs/remote-run.md`), Nix
  packages, as plain HTTP (`docs/host-packages.md`).
- `neomoon/1` and `neomoon-pair/1` (`container/services/neomoon-iroh/`): the phone's and a laptop's
  way to the gateway and to forwarded services, and pairing (`docs/iroh-tunnel.md`).
- `DUMBPIPEV0`, dumbpipe's protocol: one TCP connection through iroh. The same service speaks it for
  older clients, and the `edge` service runs dumbpipe itself for its tunnel.

Anything more between roles of two hosts is a new request in `neomoon-run`, not a new program: it
already has the hosts' keys, outside every container.

## Gossip

`iroh-gossip` is publish and subscribe: endpoints join a topic through any member they know, and a
message goes to all that are in it, passed on from one to the next.

- A message is at most 4096 bytes unless every member sets another limit.
- Nothing is kept: a broadcast reaches those that are connected when it is sent. One that a slow member
  missed can be fetched again for about 30 s. A host that was asleep has missed it.
- 0.103.0 needs iroh 1.4 or later; Neomoon builds with 1.7.

It would suit: which roles and wisps are alive on every host, alarms and notices across hosts, one live
board. With two or three hosts, a stream to each does the same with one crate less, so gossip has to
earn its place by the number of hosts.

## Blobs

`iroh-blobs` moves content named by its BLAKE3 hash, from kilobytes to terabytes. The receiver verifies
what arrives against the hash, can ask for only the ranges it still lacks, and can load from several
hosts. The store is in memory or on disk.

- Its README says that this version is not yet of production quality and names 0.35 for that. 0.35
  needs iroh 0.35, so it does not work with ours.
- As set up in its README it serves whoever connects and names a hash. Letting in only certain
  endpoints is ours to add, by its request events (`examples/limit.rs`).

It would suit: the phone's APK, speech models, reports and screenshots, build outputs from the desktop
for the laptop. A hash says that the content is what was asked for, not that whoever named it may be
trusted: what runs afterwards still needs that decision. Nix packages do not need it: they have their
own protocol and signatures, and go as plain HTTP through a stream (`docs/host-packages.md`).

## Docs

`iroh-docs` is a replicated key-value store: each host writes while offline, and the stores agree when
they meet.

- An entry belongs to a key _and_ an author. Two hosts that write as different authors both keep their
  entry for a key, and the reader sees both or asks for the latest. Only the same author's older entry
  is replaced. The contents of two entries are never merged.
- The latest is told by the writer's clock; an entry more than 10 minutes in the future is refused.
- Whoever holds the replica's namespace key can write to it, so that key is one that lets a host in.
- The entry holds only the hash of its content. The content travels by blobs and the news of a change
  by gossip, so all three crates come along, with what is said of them above. 0.101.0 asks for blobs
  0.103 and gossip 0.101, not their newest.

It would suit: settings and identities, one record a key. The tracker and the decision log are single
Org files today; they would need to be split into records first, and that is a design of its own. The
launcher's repository stays with git, which merges and keeps history.

Not for the timeline (the user, 2027-01-01): each journal has one writer and only grows, so a stream that asks
for what comes after a point does it. Open in 0.101.0: a content missing at the first sync is not fetched
later (#82), a host can stop syncing with another until it restarts (#121), a value can be lost when the
program ends right after writing it (#78).

What several edit at once, with changes that merge inside one text, is Automerge's: iroh has an example of its
sync over a stream (`iroh-examples`), not a crate. Nothing in Neomoon is edited so today.

## Live media

iroh's connections have datagrams (`send_datagram`): unreliable, unordered, a little over a kilobyte.
They are the base for sound that must not wait for a lost packet. `iroh-live` (Media over
QUIC, with an Android demo) is an early preview by its own words and not on crates.io; `iroh-roq` and
`callme` are from before iroh 1.

It would suit: a live conversation between the phone and a host. Talk needs none of it: the phone
recognizes the speech itself and sends text.

## Finding each other

- By default (`presets::N0`) an endpoint publishes its relay under its public key at n0's servers, so
  the key alone is enough to connect. Neomoon relies on this: the hosts' config holds only ids.
- `MemoryLookup` takes addresses the program learned elsewhere.
- mDNS (hosts on one network, without any server) is no longer in iroh itself but in the crate
  `iroh-mdns-address-lookup`; one that uses the BitTorrent DHT is `iroh-mainline-address-lookup`. The first
  works without a relay too (`iroh-blobs` has an example, with 0.6.0); the second is unchecked.

mDNS would suit two hosts at home while the internet is down. In a container it sees the container's
network and not the LAN (`docs/iroh-tunnel.md`, the direct path), so it belongs in a host program such
as `neomoon-run`.

## Whatever part it is

- The other end's key is proven by the handshake; whether it may do something is ours to check, against
  a list no container can write. Between hosts that is `~/.config/neomoon/hosts.json`.
- A key or a config that lets a host in stays outside the containers.
- What arrives is data. It is never an instruction, and it carries no word of the user.
- A host may be off, asleep or behind a relay: say what happens then.
