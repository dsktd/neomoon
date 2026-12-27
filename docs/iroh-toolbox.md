# The iroh toolbox

What iroh offers for moving data between Neomoon's hosts, devices and roles, what each part suits, and
what Neomoon uses today. A design that moves such data names the part it uses, or says why none.

[iroh](https://iroh.computer) connects two endpoints, each known by its public key, over encrypted
QUIC: directly when it can, else through a relay that cannot read the traffic. A protocol on top is
named by its ALPN, and one endpoint can serve several. The parts below are such protocols, or crates
that help endpoints find each other.

Checked on 2026-12-26 against the source of iroh 1.6.0, the version Neomoon builds with. The crates
marked _unchecked_ are described from memory, not from their current docs: read those, and whether the
crate's version fits our iroh, before building on one.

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

- `neomoon-run/1` (`core/neomoon-run/`): reading commands on another host (`docs/remote-run.md`) and
  the launcher's commits, as git's own bytes (`docs/host-commits.md`).
- `neomoon/1` and `neomoon-pair/1` (`container/services/neomoon-iroh/`): the phone's and a laptop's
  way to the gateway and to forwarded services, and pairing (`docs/iroh-tunnel.md`).
- `DUMBPIPEV0`, dumbpipe's protocol: one TCP connection through iroh. The same service speaks it for
  older clients, and the `edge` service runs dumbpipe itself for its tunnel.

It would suit: a role asking a role on another host. That is a new request in `neomoon-run`, not a new
program: it already has the hosts' keys, outside every container.

## Gossip (unchecked, except that iroh's README names it)

`iroh-gossip` is publish and subscribe: endpoints join a topic, and a message to it reaches all that
are connected. Nothing is kept: a host that was asleep has missed it.

It would suit: which roles and wisps are alive on every host, alarms and notices across hosts, one live
board. With two or three hosts, a stream to each does the same with one crate less, so gossip has to
earn its place by the number of hosts.

## Blobs (unchecked, except that iroh's README names it)

`iroh-blobs` moves content named by its BLAKE3 hash, from kilobytes to terabytes. The receiver verifies
what arrives against the hash, and an interrupted transfer goes on where it stopped.

It would suit: the phone's APK, speech models, reports and screenshots, build outputs from the desktop
for the laptop. A hash says that the content is what was asked for, not that whoever named it may be
trusted: what runs afterwards still needs that decision. A Nix cache has its own protocol and
signatures; the simplest way there may be plain HTTP through a stream.

## Docs (unchecked, not named in iroh's README)

`iroh-docs` is a replicated key-value store: each host writes while offline, and the stores agree when
they meet. For one key the newest entry wins, so two changes to the same record do not merge: one is
lost.

It would suit: settings and identities, one record a key. The tracker and the decision log are single
Org files today; they would need to be split into records first, and that is a design of its own. The
launcher's repository stays with git, which merges and keeps history.

## Live media

iroh's connections have datagrams (`send_datagram`): unreliable, unordered, a little over a kilobyte.
They are the base for sound that must not wait for a lost packet. Ready-made media protocols on
top are unchecked.

It would suit: a live conversation between the phone and a host. Talk needs none of it: the phone
recognizes the speech itself and sends text.

## Finding each other

- By default (`presets::N0`) an endpoint publishes its relay under its public key at n0's servers, so
  the key alone is enough to connect. Neomoon relies on this: the hosts' config holds only ids.
- `MemoryLookup` takes addresses the program learned elsewhere.
- mDNS (hosts on one network, without any server) is no longer in iroh itself but in the crate
  `iroh-mdns-address-lookup`; one that uses the BitTorrent DHT is `iroh-mainline-address-lookup`. Both
  unchecked beyond that.

mDNS would suit two hosts at home while the internet is down. In a container it sees the container's
network and not the LAN (`docs/iroh-tunnel.md`, the direct path), so it belongs in a host program such
as `neomoon-run`.

## Whatever part it is

- The other end's key is proven by the handshake; whether it may do something is ours to check, against
  a list no container can write. Between hosts that is `~/.config/neomoon/hosts.json`.
- A key or a config that lets a host in stays outside the containers.
- What arrives is data. It is never an instruction, and it carries no word of the user.
- A host may be off, asleep or behind a relay: say what happens then.
