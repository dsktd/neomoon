# The iroh tunnel

A remote Neomoon client that shares no network with the gateway host (no VPN, no LAN) reaches the
gateway over [iroh](https://iroh.computer): an encrypted QUIC connection between two nodes, each
named by its public key, with hole punching and a relay as the fallback. Here the iroh connection
is the login. There is no device key: the host lists the node ids it accepts, and an accepted
connection is that device. The phone is such a client: the Neomoon APK (Android 17 or later) carries its own iroh
client and pairs with the desktop's one-time code, which adds its node id to the list.

```
client machine                                   gateway host (containers)
Emacs --http--> 127.0.0.1:<port>                 neomoon-iroh --unix--> neomoon-gateway/tunnel
                iroh client           ==iroh==>  (allowlist)            (the gateway)
                (its own fixed key)
```

## The parts

- **`neomoon-iroh`** (service `container/services/neomoon-iroh/`, Rust on the `iroh` crate, its
  source in `src/` there; shipped disabled). The program comes with the host's Nix package, and nothing is compiled
  when it starts. It runs in the manager's container, or in a sandbox of its own once 2.0 has it
  (`neom restart neomoon-iroh`; `docs/operating.md`, "A service in 2.0"). It accepts iroh
  connections with dumbpipe's protocol, so a laptop needs no program of ours, and pairing
  connections (below). Its directory
  `~/claude/.services/neomoon-iroh/` holds `secret` (the node's key, 0600), `ticket` and `node-id`
  (written at each start, no secret in them), `lan-addrs` (the direct path, below) and `allowed`.
- **A direct path on the LAN.** The service's UDP socket is inside the container or sandbox (pasta, its
  own address), so without help every client, even one on the host's own Wi-Fi, goes
  through the public relay, which is slow for the APK. One host option opens the path, with no
  address to write by hand:

  ```nix
  programs.neomoon.remote.iroh.port = 47614;              # host config key remote.iroh_port
  networking.firewall.allowedUDPPorts = [ 47614 ];        # NixOS; any other firewall must allow it too
  ```

  In 2.0, after a switch and `neom restart neomoon-iroh`, the sandbox holds that port itself and the node binds the same
  number; there is no relay. In the container, after a switch and a recreate of it (`neom restart`):
  - the node binds the port after it inside the container (47615; `NEOMOON_IROH_PORT`, and a value in
    the service's `env` wins, so leave it out there): pasta sends from the same port number on the
    host, where the relay holds the configured one, and would drop what the node sends;
  - the host service keeps a relay to it from every IPv4 interface (0.0.0.0), as `neom port add
<port>:<port + 1>/udp --lan` would, for as long as the container has the node (`lib/ports.nu`).

  On both:
  - the host service writes the host's current addresses to `lan-addrs` in the service directory,
    one `ip:port` a line, within about 30 s of a change of network (and removes the file when the
    option goes). It takes the global IPv4 addresses of interfaces that are up, not loopback,
    link-local, veth or a container or VM bridge (`docker*`, `podman*`, `virbr*` and the like). A VPN
    interface counts: a phone on the same VPN gets a direct path by it, and elsewhere the address
    is one candidate that fails;
  - the node reads the file every 5 s and offers its addresses to clients when they hole-punch,
    adding and dropping them without closing a connection. `NEOMOON_IROH_ADDRS=<ip>:<port>`
    (comma-separated, in the service's `env`) adds fixed ones. A line that is no `ip:port` is
    logged and skipped.

  The host must allow the UDP port in its firewall, or clients stay on the relay. The port listens
  on every network the machine joins, not only at home, so it is off unless set; what answers there
  is the node, which refuses every key not in `allowed` at the handshake. The addresses are told
  only to connected clients, inside the encrypted connection. IPv4 only.

  The phone needs Android's local network permission (`ACCESS_LOCAL_NETWORK`, in the "Nearby
  devices" group of the app's settings): Android 17 blocks an app's traffic to LAN addresses
  without it, and the phone stays on the relay. The app asks at its first start, and pairs only once
  the questions are answered (the file `nm-remote/asking` is there until then, two minutes at most).

  The log says each client's path when it changes:
  `neomoon-iroh: <device>: path direct ip:<addr>, rtt <ms> ms` or `path relay relay:<url>, ...`.
  The connected clients' current paths are also in `paths.json` of the service directory (device to path, address, rtt in ms; an entry goes when the client disconnects); the gateway's `GET /client/path` answers a device its own entry, or `{"path":"lan"}` off the tunnel, and the phone's settings page shows it ("Path: direct 10.0.2.50:47614 · 38 ms", a Refresh button, no polling).

- **`allowed`**: one client a line, `<node id> <device> [readonly] [secrets] [alarms] [+service ...]`;
  `#` starts a comment. The device name is the gateway's (`[a-z0-9][a-z0-9-]{0,31}`), the words
  after it are the device's rights as `neom device add` gives them (none: it reads and
  composes). The file is read for every connection and every 5 s while a stream is open: a
  removed line refuses the node at once and ends its open streams within 5 s. A line that does
  not parse is logged and ignored. A `+service` word lists a service the device may reach besides
  the gateway and what every device may (see "Service forwards").
- **The gateway's tunnel door** (`container/neomoon-gateway/tunnel.go`): a second Unix socket,
  `~/claude/.services/neomoon-gateway/tunnel`, mode 0600. Every connection starts with one line
  from `neomoon-iroh`, `neomoon-tunnel 1 <device> <flags>`, and goes on as plain HTTP. A request
  on it is that device's, with no device key; one the client sends is ignored.
  The client (`container/emacs-next/remote/INSTALL.md`) gets its `init.el` block from
  `GET /client/boot` there, configured for the address it asked on and with no key at all, so a
  new client needs nothing but the tunnel; its first start fetches `GET /client/boot.el`, then the
  versioned bundle.
- **The client** on a laptop: the same `neomoon-iroh` as the phone's, run by Emacs (`nm-boot`)
  and nothing else. `neom remote open` (`container/emacs-next/remote/INSTALL.md`) starts a Neomacs
  with an init directory of its own and the flake's `packages.<system>.neomoon-iroh` on its `PATH`.
  It runs in `<init dir>/nm-remote/iroh/` with the phone's files (`secret`, `host-ticket`) and
  Emacs on `http://127.0.0.1:18443/`; the block is the phone's (`:url`, a local `:key`, `:device`).
  Given a `neomoon://pair?...` link (with `ticket=`), `neomoon-boot-tunnel-setup` pairs as the
  phone does; the first boot fetches the rest. In that Emacs, `M-x neomoon-boot-tunnel-setup` also
  takes the file of a 64-hex secret from an earlier `dumbpipe` setup (`IROH_SECRET`) and the file
  of the host's ticket and keeps both (`neomoon-boot-tunnel-adopt`).
  A missing client, a laptop that is not paired, a host that refuses the node and a client that
  keeps ending are said as errors (`nm-boot--fail`: the report and the `failed` file), never
  answered with another tunnel. TLS is iroh's: both ends prove their key in the handshake.
- **The client** on the phone: the same binary as the service, cross-built for aarch64 Android
  and shipped in the APK as `lib/arm64-v8a/libneomoon-iroh.so` (`container/android/build.sh`).
  `neomoon-boot-tunnel-program` lists the names `nm-boot` looks for on `exec-path`, in order:
  `neomoon-iroh` (a laptop), then `libneomoon-iroh.so` (the APK).
  It runs in `~/.emacs.d/nm-remote/iroh/` on the phone, which holds its `secret` (0600, made on
  the first run) and `host-ticket`. `pair <ticket> <code>` pairs (below); `connect <port>` serves
  `127.0.0.1:<port>` as `dumbpipe connect-tcp` does, one iroh connection per TCP connection,
  but only for a connection whose first request carries `X-Neomoon-Key:` the value of
  `NEOMOON_TUNNEL_KEY`, a secret the phone's Emacs got from the client's `key` at pairing and
  keeps as the `:key` of its init.el block. Any app on a phone can open a local port; that key
  is what keeps the others out. It travels on to the gateway, which ignores it on the tunnel.
  `connect <port>=<service> ...` also serves each listed service on its own port (`connect 18443
18444=graphs`): one iroh connection over ALPN `neomoon/1` for all of them, a stream per TCP
  connection that opens with `neomoon 1 <service>` and is answered `ok` or `no <reason>`. A service
  port has its own random key, which lasts over restarts of the client and of the app until the service
  goes off the device's list; a browser opens `http://<service>.localhost:<port>/.neomoon/open?k=<key>`,
  which the client answers with a redirect to `/<service>/` (with `&to=/<path>`, to that path) and a cookie `neomoon_fwd_<port>`, and later
  requests pass with that cookie or the `X-Neomoon-Key` header. The cookie is `SameSite=Lax`: the
  browser sends it when another app or site opens a page of the service (this is how Neomoon opens it),
  and with nothing else that another site asks for. The links and keys are in
  `forwards.json` beside the secret (`{"<service>": {"port", "key", "url"}}`, 0600) and in no output of the client;
  each start takes the keys from there. The app starts the client with the services of that file and
  asks the gateway for the list after it. Against an older host (no `neomoon/1`) only the gateway port works, over
  dumbpipe's protocol as before; service ports are closed with a log line. The client reconnects
  with backoff when the connection ends and keeps its ports.
  `act deny <id>` is the Deny button of a push notification (`NeomoonPush.java`), which runs with
  Emacs closed: one connection with the same key and ticket, one `POST /act` of kind `approve`
  (answer deny, request id `push-deny-<id>`, so it acts once), the outcome (`denied`, `already
answered`, or an error) on stdout, within 15 s. The gateway treats it as any request of that
  device: a read-only device is refused (and is not sent the button). There is no Approve button:
  an allow from a phone is the terminal's (`docs/ask-sign.md`; the session shim also refuses it).
  `nm-boot` starts the client before it fetches and starts it again when it ends (at once after
  a minute of running, else after 2, 4, 8 ... 60 s).

## Pairing the phone

1. On the host, once: `programs.neomoon.remote.iroh.enable = true`, or `claude-services start neomoon-iroh` in
   the manager's container (remove its `disabled` marker). Its first start writes `ticket`.
2. On the desktop, `M-x neomoon-devices-pair`. With the service's `ticket` present, the QR code's
   stamped APK link carries `ticket=` beside the HTTPS fields (the install steps are in
   `container/emacs-next/remote/INSTALL.md`).
3. Scan it and press "Pair this phone": it opens the app, or downloads the APK to install where there is none. The app runs `libneomoon-iroh.so pair <ticket> <code>`: it connects to
   the host on the ALPN `neomoon-pair/1` and sends the code, one line. `neomoon-iroh` claims the
   pairing in the gateway's `pair/` directory the way the gateway does (renamed first, so a code
   is used once, and a wrong secret uses it up; a failure costs a second) and writes
   `<node id> <device> [flags]` to `allowed`, the node id being the one the handshake proved and
   the device and flags the pairing's. A line of the same node or the same device name goes, so
   a phone paired again has only its new key. The client keeps the ticket, Emacs writes its
   block for `http://127.0.0.1:18443/` with the local key, starts the client and boots. When
   another program holds that port (a second app on the phone, paired with another host), the
   client takes the first free one of 18543, 18643, ... and the block keeps it; the forwards
   follow it (18544 and up).

Nobody edits `allowed` for this. The pairing does not touch the device's HTTPS key in the
gateway's `devices/`; a phone that had one keeps it until it is removed there.

A phone paired with one host pairs a second one with that host's own code, on the same protocols
(`neomoon-pair/1`, then `neomoon/1`): a _side link_ (`container/emacs-next/remote/INSTALL.md`, "One app,
several hosts"). It is a further client process in `nm-remote/links/<host>/` with its own key, ticket
and local port (19443 and up, 100 apart) and local key; the second host sees one more device line in its
`allowed`. The two tunnels share nothing, so either host can be off.

## Adding and removing a client by hand

1. On the client, make the key and print its node id (the Ed25519 public key of the secret; it
   is not a secret).
2. On the host: `claude-services start neomoon-iroh` once (remove its `disabled` marker), add
   the line `<node id> <device>` to `~/claude/.services/neomoon-iroh/allowed`, and give the
   client the content of `ticket`.
3. On the client, start the tunnel and the client. Its first start fetches `/client/boot`.

Removing the line revokes the client. `claude-services logs neomoon-iroh` names every refused
node id, which is also a way to read a new client's id.

## Service forwards

A device may reach, besides the gateway, two kinds of services:

- **Those for every paired device**: each with a socket `~/claude/.services/proxy/fwd/all/<name>.sock`. No
  command, no grant: a device has them from its pairing on, a `readonly` one too. Whoever declares such
  an app puts its socket there and takes it away again; the proxy makes and removes nothing in `all/`.
  The board is one (below).
- **Those its line of `allowed` lists** as `+name` words: `<node id> laptop readonly +graphs +design`. None
  by default; a pairing (or a pairing again) takes them off the line.

A name that is both goes to the socket in `all/`. A node that is not in `allowed` reaches neither. The
list of a line is the user's to change, never an agent's:

    neom device forward add <device> <service>
    neom device forward del <device> <service>
    neom device forward show [<device>]

(host commands in Nushell; they run `neomoon-iroh forward add|del|list` in the manager's container, also while 2.0 has
the node, as the proxy is there; that
edits `allowed` in one step, keeping comments and other lines, and runs
`claude-services proxy-config`. There the same `neomoon-iroh forward ...` works in
`~/claude/.services/neomoon-iroh/`; if the proxy did not follow, run `claude-services proxy-config`.)

While 2.0 runs the proxy (`docs/operating.md`, "A service in 2.0") there is nothing to follow: it has a socket in `proxy/fwd` for each page that it
can reach, listed or not, and the node alone decides, by the line. A service that only has a port in the container is not among them.

How it is held (tracker 642): a client on ALPN `neomoon/1` opens one stream per local connection
and names its target in the first line, `neomoon 1 <target>`; `gateway` is always allowed for an
allowed node, any other name only when `all/` has a socket of it or it is on the node's line. The
node never dials TCP for a forward: it dials the socket in `all/`, or for a listed service the Unix
socket `~/claude/.services/proxy/fwd/<name>.sock`, a site the proxy's
Caddyfile (`claude-services proxy-config`) makes for each listed service that has a proxy route,
mode 0600, plain HTTP, serving that service's own route alone (`/` redirects to it, everything
else is 404: no other service, no `/downloads/`, no login page). The service sees an anonymous
local caller. Taking a name off the line ends that device's streams within 5 s, and the next
`proxy-config` ends its site and socket when no line lists it. The gateway answers a device its own list
at `GET /client/forwards` (`{"forwards":["graphs","board"]}`): what its line lists, then what every
device has. DUMBPIPEV0 clients reach the gateway only. A stolen device key gets the gateway, what
every device has and the services on its line, until the line changes: keep lists short, and put in
`all/` only what each of your devices may use.

### The board

`board` is for every paired device and needs no proxy: on a host with `programs.neomoon.board.enable`, systemd itself holds
`proxy/fwd/all/board.sock` (the second listener of `neomoon-board.socket`, mode 0600) from the switch on. A device that is not
paired is refused at the handshake, and nothing opens on the LAN.

The phone asks for its list when the app starts: after the board was switched on, close the app and open it again, then
Settings has the button Board, which opens the board in the phone's browser. The bytes pass as the browser sends them, so the board sees
`Host: board.localhost:<port>` and that `Origin`. It takes this name beside the loopback ones, and still refuses every other
name and every `Origin` that is not the page's own; its WebSocket passes the same check.

**Every paired device can read and change every card, a read-only one too**: `readonly` is a rule of the gateway, and the
board does not know who asks. To keep a device from the board, remove the device.

A link of the host itself, `http://<service>.localhost:<port>/<path>` (a page named in a reply), opens from Neomoon
on a paired device through its forward of that name, at that path. A link clicked inside a browser on the device
does not pass through Neomoon.

### Device links

A device link is `https://<host>/d/<service>`. `<host>` is a short-link domain of the host's own,
set as `NEOMOON_DEVICE_LINK_HOST` in the gateway's env (`~/claude/.services/neomoon-gateway/env`, a
bare host name); a page there, served outside this repository, answers every path with a fallback
that offers `neomoon://d/<service>`. The gateway adds `"link": "https://<host>/d/"` to
`GET /client/forwards`. On a device that has the service forwarded, a Neomoon client opens that
link, or `neomoon://d/<service>` (the phone's intent), as the forward's own URL: it takes only the
exact forms, no path, query or other host. A device that may not reach the service is told how to get it
(`neom device forward add <device> <service>`). Making a link grants nothing and is no
credential: the device's place in `allowed` and the per-forward key are. `claude-services link
<service>` prints the link (it refuses without a host); `M-x neomoon-devices-link` copies it; the
Settings Forwards group and `M-x neomoon-devices-forwards` have a Link button per service.

## Threat model

What an attacker may hold, and what it gets:

- **The ticket, or the node id of the host.** No access. They only say where the node is. The
  handshake ends with the client's public key, and a key that is not in `allowed` is refused there
  (`EndpointHooks::after_handshake`), before any stream is accepted and before a byte reaches the
  gateway, unless it comes on the pairing ALPN: then it may send one line of at most 128 bytes,
  read as a pairing code. Without a live code that is a guess against a 64-bit id and a 128-bit
  secret, each try costs a second, and a right id with a wrong secret uses the code up. Nothing
  of the gateway is reachable on that ALPN.
- **The pairing link, while the code is live** (someone who saw the QR code within its ten
  minutes, before the phone used it). The device of that pairing, as with the HTTPS pairing:
  the code is the secret, it is one-time, and a code used by the wrong node shows as a failed
  pairing on the phone and as a `paired` line naming that node in
  `claude-services logs neomoon-iroh`. Removing the line revokes it.
- **The relay or the network path.** Ciphertext and metadata (which node ids talk, when, how
  much). iroh's QUIC is end to end between the two keys; the relay cannot read or alter it, and
  cannot pose as either node without that node's secret.
- **An allowed client's secret key.** That device, with the rights of its line, until the line is
  removed. The key never leaves the client machine and is readable only by its user; whoever
  reads that user's files has the client itself anyway.
- **Another program on the client machine.** On the phone, every other app can open
  `127.0.0.1:18443`; the APK's client carries nothing without the local key, which lives only in
  the app's private files and in its process's environment. A service's port opens with that service's
  own key, which the browser then holds as a cookie. Browsers send a cookie to every port of a name:
  an app that listens on a port of its own and opens `http://board.localhost:<its port>/` in the
  browser is sent that key, and has the service with it until the service goes off the device's list.
  A laptop's `dumbpipe` has no such
  check: any local user of that machine can use its port, so run it only on a machine of your
  own.
- **An allowed client that misbehaves.** The gateway's API as that device, the services for every
  device and those on its line, and nothing more: a stream goes to one of those sockets only, so the proxy's other routes (`/downloads/`, other
  services) are not reachable, and a request cannot name another device because the device comes
  from the line `neomoon-iroh` writes ahead of the client's bytes, never from a header.
- **A request through the proxy** (the phone's path). Unchanged: it needs a device key. The
  tunnel's identity cannot be claimed there, since it is a property of the connection, and the
  placeholder key a tunnel client's `init.el` carries (`tunnel`) is no device's key.
- **A process in a container that mounts `~/claude` and runs as its owner.** It can open the
  tunnel socket and be any device, and it can edit `allowed`. This is not new: the same process
  can already write a device of its own into the gateway's `devices/`, or type into the editor.
  It can also put a socket in `proxy/fwd/all/`, which every paired device then reaches.
  The sockets and `allowed` are held to the same bar as `devices/` (owner only), no lower. A
  boundary between the containers' own processes is the host verifier's job (`docs/ask-sign.md`), not
  this service's. It reaches further where another host has set `devices` for this one
  (`docs/remote-run.md`, "The devices of another host"): as a device such a process reads the sessions
  there and, with `words`, writes to the roles there with the user's authority. That host cannot tell it
  from the phone. The user accepted this risk on 2026-12-27; both options are off by default.

Not covered: a denial of service on the node (connection attempts cost a handshake each), and
traffic analysis through the relay.
