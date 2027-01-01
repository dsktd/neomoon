# The remote client

## Pair a phone: scan the QR code, install the stamped APK

On the desktop run `M-x neomoon-devices-pair`. It writes a one-time code (valid ten minutes) and
shows a QR code of the gateway's page `client/pair/neomoon.apk?link=<link>`, where the link is
`neomoon://pair?gw=..&code=..&pin=..` (`&ticket=..` too while the `neomoon-iroh` service runs, and
`&host=..`, what your other hosts call this one, when that is known).
Scan it with the phone's camera and press "Pair this phone". A phone that has the app opens it (whatever
app takes `neomoon:` links, another host's build too), and it pairs, again too when it was paired
before; a link of a host other than the one it is paired with adds that host beside it ("One app, several
hosts", below). A phone without it downloads the APK: install it
(`net.dsktd.neomoon`; allow installs from that source) and start it; once Android's permission questions
are answered it finds the link stamped into it and pairs itself. Nothing is typed.

A pairing that fails says why in "Pair this device", with a Try again button; a code that was refused is
used up, so press "New code" and scan again.

Over iroh (no VPN, no LAN): declare `programs.neomoon.remote.iroh.enable = true` on the host
(`docs/operating.md`, "Remote access"), or start the `neomoon-iroh` service by hand once
(`claude-services start neomoon-iroh` in the Manager's container; its first start builds it). The
gateway itself is `remote.gateway.enable`, or the first `neom device add`. The QR code then carries the
service's ticket and the APK pairs over iroh with the same code; the steps and the threat model
are in `docs/iroh-tunnel.md`. Without the service the APK pairs over HTTPS. Over iroh the proxy needs no
login and no `proxy/hosts`: without a password it serves that one download and answers 403 to the
rest, and the QR code has the host's LAN address from `neomoon-iroh/lan-addrs` (written with
`remote.iroh.port` set; the proxy's TLS port 8443 has to be open to the LAN). The phone's browser warns
about the certificate, which is the proxy's own. A device that has the client already (a laptop, a
phone with the app) needs the link only; without a LAN address the QR code is the link itself,
which the phone's camera opens in the app.

A Neomoon that is not paired, or whose client does not start, starts in "Pair this device", with a Pair button that asks for the URL, code
and pin `neomoon-devices-pair` shows, for a phone without a camera app that opens links.
The gateway serves the plain APK at `client/apk/neomoon.apk` as well. `neom device add <name>`
makes a device key by hand.

**Building the APK.** A host with `programs.neomoon.remote.apk.enable` builds it itself: the user
unit `neomoon-apk` runs the build below after a switch that changed the APK's inputs, in a host-only
directory, and publishes the output where the gateway serves it (`docs/operating.md`, "The phone APK of this host"; its log is
`apk/build.log` in the gateway's directory). The fallback, by hand on an x86_64 host with Nix, from
the repository root:

```sh
NEOMOON_KEYSTORE=/path/on/host/neomoon.keystore nix develop .#android -c container/android/build.sh
```

The output is `container/android/out/neomoon.apk`, `neomoon.apk.version` and `neomoon.apk.app-id`
(`NEOMOON_APK_OUT` moves it); `APP_ID` and `APP_NAME` (default `net.dsktd.neomoon` and `Neomoon`)
make an app of its own, which a phone keeps beside the default one: the push actions come from the
package name and the notification channel, Share entry and default titles from the label. Put all
three where the gateway's `NEOMOON_APK` points (default `apk/neomoon.apk` in its
directory) to offer them as a runtime update. The Emacs source is a pristine pinned fetch
(`flake.nix`, `devShells.android`); the build rebrands a throwaway copy and ships the tree's
`remote/nm-boot.el` as it is at build time. The iroh client is a package of the same shell, cross-built from
`container/services/neomoon-iroh`. The keystore stays on the host and out of git: every
later APK must be signed with the same key, or Android refuses it as an update. A missing file
is created (password `android` unless `NEOMOON_KS_PASS`).

## One app, several hosts

The app is paired with one host, its _home_: the client's code, its updates, the look and the roles' own
tab come from there. A second host is paired once in the same app, by its own `M-x neomoon-devices-pair`
QR code, and gets a _side link_: a second iroh tunnel to that host's own gateway. So a host's roles stay
readable and writable while the other host is off.

- **Which it is.** A link pairs home when the app has no pairing yet, the link has no `host=`, or the host's name,
  the ticket's node or the gateway's address is home's. One with no `host=` and another host's ticket asks first. Any other host is paired as a side link, again
  replacing it. It needs the link's ticket (the `neomoon-iroh` service there). A failed pairing changes
  nothing, and home's pairing is never touched.
- **What goes over it.** Everything about that host's roles, `<host>:<role>`: its own `GET /roles`,
  their documents, what you write and approve, uploads attached to them. Home's word about that host
  (`docs/remote-run.md`) is not used while the link exists, and there is no switching between the two when
  one fails. A side link that does not answer says so on its roles' tabs and on the settings page.
- **What does not.** Push notifications and their Deny button, updates of the app or its code, telemetry,
  services forwarded to the device: home's alone.
- **On the device** `~/.emacs.d/nm-remote/links/<host>/` holds the link's own iroh key, ticket, local port
  and local key (0600). The settings page lists the side links, each with its state and a Remove button
  (the client, the directory and the roles go). On the host the device stays in `allowed` until you take
  its line out.

The rest of this file is how the client works, a laptop (`neom remote open`, under "Fallback")
and the fallback path for another device that runs stock Emacs.

The remote client is the desktop's editor, not a second one: `neomoon-remote` (`remote/neomoon-remote.el`)
sets the transport of `neomoon-shim` to the gateway (`neomoon-remote-link`: `GET /state/<doc>` long polls and
`POST /op`), names the documents that are relayed instead of read from files (`tasks`, `inbox`),
points `neomoon-root` at the device's own directory and calls `neomoon-start`. Everything on screen is the
shared code of `container/emacs-next/`:

- **The shape** comes from the frame's size (`neomoon-region`). A phone gets the narrow shape: one
  window that shows one region at a time under a tab line (Talk, Work, Inbox, Settings), over the
  compose box. A laptop gets the tall or the wide shape, the same four regions as the desktop.
  A narrow frame on the desktop has the same tabs.
- **Talk** is the main region: the transcript, or the detail of the row the board's focus names
  (Back, and Stop with two presses for a running agent, which any device that is not read-only may do).
- **Work** is the board: sessions, running subagents, task records, "N done" folds and the trains;
  in the narrow shape a row is two lines. A tap on a row opens it in Talk.
- **Inbox** is `neomoon-inbox`: Allow (two presses) and Deny on a permission of the session, the
  decisions of a review (a press sends `[decided ENTRY/DECISION=OPTION]`; the manager records it),
  and a permission request of a session in a terminal without buttons.
- **Settings** is the settings page of the `nm` group (the device key is not a setting and is
  never shown). On a device it starts with the update: the version that runs, what the gateway
  has, a failure that is not over, and the button Update. A phone also shows its app's version code and
  the start of the hash of its iroh client's source.
- **The strip**, beside the tabs (in the mode line in the other shapes): a link that is not live
  with its reason and Retry now, "N new" (the catch-up reader: the unread replies one a screen,
  Prev, Next, Done; the marker is the document `ui/read`) and "N for you".

What is the device's own: the transport, `neomoon-remote` (all in `remote/neomoon-remote.el`), the boot (`nm-boot`) and
the apps it names in `neomoon-apps`: `remote-telemetry` (new error signatures of `neomoon-heal` go to the gateway as
telemetry), `remote-update` (the update, below) and, on Android, `phone-touch` in `phone/neomoon-phone.el` (the compose
box is as tall as its text, with the keyboard while it is selected) and `phone-attach` (`SPC A` attaches a file, `SPC I` the newest
screenshot of the system's folder, as the box's + does; sharing to Neomoon asks which session gets it; "Open with" from another app attaches the file to the compose box through
`POST /upload`). Nothing goes through the desktop's editor. A
document whose owner is down is named on the strip; `tasks` and `inbox` need the `docs` service
(see `docs/session-shim.md`). The doctor's summary and the tracker queue are not relayed
yet, so they have no row. Files live under `~/.emacs.d/nm-remote/`, in a directory of their own:
`nm-boot.el`, `ca.pem`, `versions/<version>/` (the code), the pointers `current`,
`good` and `failed`, and under `.services/editor/a/ui/` the pending messages, drafts and settings. What was
read is not the device's: each session keeps it (`docs/session-shim.md`).

## The boot

A device's `init.el` holds one small block (between `;; nm-boot begin` and `;; nm-boot end`): its
link (`nm-boot-conf`: the gateway's address, the device key, the pin of the proxy's certificate,
the device's name) and the two calls that load `~/.emacs.d/nm-remote/nm-boot.el` and run
`(nm-boot)`. `nm-boot.el` needs Emacs only.

- **The bundle.** The gateway serves the client as one version: `GET /client/bundle/manifest` is
  `neomoon-bundle 1 <version>` and a `<sha256> <name> <length>` line per file, in load order, and
  `GET /client/bundle[?files=a.el,b.el]` is the files, framed. The version is the first 12 hex
  digits of the SHA-256 of the file lines. The load order is `remote/bundle.order`, written by
  `bin/neomoon-next-bundle` with the dependency sort of the desktop's live reload
  (`neomoon-reload-order`); the gate fails when it is stale, and the gateway serves nothing when it and
  the files disagree.
- **A start** loads the current version, every file in manifest order, and starts `neomoon-remote`.
  With no version yet it fetches one first. When the load or the start fails it loads the good
  version (the last one that started cleanly) the same way.
- **An update** (`neomoon-remote-update`: once at each start, and the Update button) asks for the
  manifest, fetches only the files whose hash differs from the ones held, builds the new version's
  directory from those and the files it has, checks every file against the manifest, then loads
  the whole set in manifest order, never the changed files alone. A load that fails loads the good
  version whole again, so what runs is never a mix of two.
- **A failure is said**: in the file `failed` (the settings page shows it until a later version
  loads), in `*Messages*`, and as a telemetry entry of type `error` at the gateway (the device's
  log). The version that failed is not installed by itself
  again; the Update button tries it.
- **A runtime update** (the Neomoon APK only, which ships its version code as `nm-apk`): the
  same check asks `client/apk/manifest` (version code, sha256, URL of the APK the host built;
  `NEOMOON_APK` names the file, default `apk/neomoon.apk` in the gateway's directory, its version
  code in `<apk>.version` and its app id in `<apk>.app-id` beside it). An APK of another app id
  than the running one's (`nm-apk-app-id`, which the build writes into `nm-apk`) is never offered:
  the settings page says "the gateway's runtime is another app's". A higher code shows "runtime update available" beside the
  version; Update then fetches the APK (with its progress), checks its hash and the app replaces itself with it (`NeomoonInstall.java`: only its own app id; Android asks once whether Neomoon may install apps, and seldom again) and closes; the user opens the new one. An APK from before that opens Android's installer; a tap while an update runs says what it is doing, and an error shows as "runtime update failed: why".
  Android only takes an APK signed with the same key, which stays on the host.
  The gateway keeps the last 4 builds it served (hard links in `apk/old/`). When the phone's build
  is among them, Update fetches only the difference (about 2 of 26 MB) and rebuilds the file from
  the installed APK; if that fails or its hash is wrong, the device's log says so and the whole APK
  is fetched.
- **The link** is HTTPS with the device key and the pinned CA (a phone, a laptop on the VPN), or
  plain HTTP to the local end of the iroh tunnel (`docs/iroh-tunnel.md`): the block's address
  says which. Over the tunnel the gateway asks no key; a phone paired over iroh still has one in
  its block, its own secret that only the APK's local iroh client checks, which `nm-boot` starts
  before it fetches. A fetch of the files may take ten minutes, any other request one.

## Fallback: putting it on a device without the APK

**A new device that is not a phone, by pairing.** `M-x neomoon-devices-pair` (`neomoon-devices-pair-device`
names the device, `neomoon-phone` unless set) also serves a pairing page at the address shown below
the code. Its one button copies a line; pasted into the device's `*scratch*` and evaluated from the
menu, it writes `nm-boot.el`, puts the block with the code into `init.el` and starts: the boot
trades the code for the device key, once, and writes the key into the block.

**Forwards.** A device whose host lists services for it (`neom device forward add`) gets them on the local ports after its tunnel's by itself (18444 and up; a second app on the same phone has its own, 18544 and up); the Settings page lists them and `M-x neomoon-remote-forward-open` opens one. When the host sets a device link host the gateway tells the device, and a link `https://<host>/d/<service>` or `neomoon://d/<service>` opens that forward (the Settings page says "device links: off" otherwise).

**A laptop on the iroh tunnel.** On the desktop, `M-:` `(setq neomoon-devices-pair-device
"neomoon-laptop")` (else the pairing takes the phone's name and replaces it) and then `M-x
neomoon-devices-pair`. Within ten minutes, on the laptop:

```nu
neom remote open 'neomoon://pair?gw=..&code=..&pin=..&ticket=..'
```

Later starts are `neom remote open`. It needs `neomacs` on the laptop (on `PATH`, or the host
config's `neomoon.neomacs_store`) and Nix, and opens a Neomacs of its own whose init directory is
`~/.local/share/neomoon-remote` (`$XDG_DATA_HOME`), apart from the laptop's own Neomoon. It builds
the flake's `neomoon-iroh` and puts it on that Emacs's `PATH`, and puts `nm-boot.el` under
`nm-remote/` there; the first start fetches the bundle.

The session must have a shim socket and take input: see `docs/session-shim.md`. A role
without one shows "link down: the owner does not answer" on the strip; a role with input off shows
a refused message (`input disabled`) with Retry and Edit.
