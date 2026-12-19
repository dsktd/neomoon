# The remote client

## Pair a phone: scan the QR code, install the stamped APK

On the desktop run `M-x neomoon-devices-pair`. It writes a one-time code (valid ten minutes) and
shows a QR code of the gateway's stamped APK download,
`client/pair/neomoon.apk?link=<link>`, where the link is
`neomoon://pair?gw=..&code=..&pin=..` (`&ticket=..` too while the `neomoon-iroh` service runs).
Scan it with the phone's camera, install the APK (`net.dsktd.neomoon`; allow installs from that
source) and start it: it finds the link stamped into it and pairs itself. Nothing is typed. The
link also stays as text, for a phone that already has the app.

Over iroh (no VPN, no LAN): start the `neomoon-iroh` service on the host once
(`claude-services start neomoon-iroh`; its first start builds it). The QR code then carries the
service's ticket and the APK pairs over iroh with the same code; the steps and the threat model
are in `docs/iroh-tunnel.md`. Without the service the APK pairs over HTTPS.

An unpaired Neomoon starts in "Pair this device", with a Pair button that asks for the URL, code
and pin `neomoon-devices-pair` shows, for a phone without a camera app that opens links.
The gateway serves the plain APK at `client/apk/neomoon.apk` as well. `neom device add <name>`
makes a device key by hand.

**Building the APK** (on an x86_64 host with Nix, from the repository root):

```sh
NEOMOON_KEYSTORE=/path/on/host/neomoon.keystore nix develop .#android -c container/android/build.sh
```

The output is `container/android/out/neomoon.apk` and `neomoon.apk.version` (`NEOMOON_APK_OUT`
moves it); put both where the gateway's `NEOMOON_APK` points (default `apk/neomoon.apk` in its
directory) to offer them as a runtime update. The Emacs source is a pristine pinned fetch
(`flake.nix`, `devShells.android`); the build rebrands a throwaway copy, ships the tree's
`remote/nm-boot.el` as it is at build time and cross-builds the iroh client from
`container/services/neomoon-iroh` (Rust from the shell; crates come from crates.io, the target
directory is kept in `~/.cache/neomoon-apk/`). The keystore stays on the host and out of git: every
later APK must be signed with the same key, or Android refuses it as an update. A missing file
is created (password `android` unless `NEOMOON_KS_PASS`).

The rest of this file is how the client works, and the fallback paths for a device that runs
stock Emacs (the old client, a laptop).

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
  has, a failure that is not over, and the buttons Update and, beside the old client, Use the old
  client (two presses).
- **The strip**, beside the tabs (in the mode line in the other shapes): a link that is not live
  with its reason and Retry now, "N new" (the catch-up reader: the unread replies one a screen,
  Prev, Next, Done; the marker is the document `ui/read`) and "N for you".

What is the device's own: the transport, `neomoon-remote` (all in `remote/neomoon-remote.el`), the boot (`nm-boot`) and
the apps it names in `neomoon-apps`: `remote-telemetry` (new error signatures of `neomoon-heal` go to the gateway as
telemetry), `remote-update` (the update, below) and, on Android, `phone-touch` in `phone/neomoon-phone.el` (the compose
box grows while it is selected, with the keyboard) and `phone-attach` (`SPC A` attaches a file, `SPC I` the newest
screenshot of the system's folder, and "Open with" from another app attaches the file to the compose box through
`POST /upload`). Nothing goes through the desktop's editor. A
document whose owner is down is named on the strip; `tasks` and `inbox` need the `docs` service
(see `docs/session-shim.md`). The doctor's summary and the tracker queue are not relayed
yet, so they have no row. Files live under `~/.emacs.d/nm-remote/`, never in the old client's
directory: `nm-boot.el`, `ca.pem`, `versions/<version>/` (the code), the pointers `current`,
`good` and `failed`, and under `.services/emacs/next/` the pending messages, drafts, settings and
the read marker.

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
  code in `<apk>.version` beside it). A higher code shows "runtime update available" beside the
  version; Update then fetches the APK (with its progress), checks its hash and opens Android's installer on it; a tap while an update runs says what it is doing, and an error shows as "runtime update failed: why".
  The installer only takes an APK signed with the same key, which stays on the host.
- **The link** is HTTPS with the device key and the pinned CA (a phone, a laptop on the VPN), or
  plain HTTP to the local end of the iroh tunnel (`docs/iroh-tunnel.md`): the block's address
  says which. Over the tunnel the gateway asks no key; a phone paired over iroh still has one in
  its block, its own secret that only the APK's local iroh client checks, which `nm-boot` starts
  before it fetches. A fetch of the files may take ten minutes, any other request one.

## Fallback: putting it on a device without the APK

**A device that runs the old client** (the switch; it is the user's to make). The old client
stays in `init.el` and on the device, untouched. One expression, evaluated in the old client,
fetches `nm-boot.el` with the old client's request function, takes over its link (address, key,
device name, the certificate it trusts), writes the block before the old client's and starts:

```elisp
(claude-remote--http
 "GET" "client/boot.el" nil nil
 (lambda (reply)
   (if (not (eql (car reply) 200))
       (message "nm-boot: no boot file: %S" reply)
     (let ((file (locate-user-emacs-file "nm-remote/nm-boot.el"))
           (coding-system-for-write 'binary))
       (make-directory (file-name-directory file) t)
       (write-region (cdr reply) nil file nil 'silent)
       (load file nil t)
       (nm-boot-adopt claude-remote-url claude-remote-key
                      claude-remote-device claude-remote-ca-file)
       (nm-boot)))))
```

From then on Emacs starts the new client first: the block is the first thing in `init.el`.
The new tree does not know the old client, so it no longer silences the old client's start;
to run only the new one, delete the old client's block from `init.el`. In the session where the
expression ran, both are loaded and the new one has the frame (`neomoon-remote` takes it over and
`neomoon-stop` gives it back). It is safe to run twice.

**Back to the old client**: the button Use the old client on the settings page, or

```elisp
(if (fboundp 'nm-boot-leave)
    (nm-boot-leave)
  (message "nm-boot is not loaded: the old client is the one that runs"))
```

It takes the block out of `init.el`, stops the new client and runs `nm-boot-leave-hook`, where
the APK's `default.el` starts the old client if it is not running. The files under `~/.emacs.d/nm-remote/`
stay; the switch expression brings the new client back.

**A new device that is not a phone, by pairing.** `M-x neomoon-devices-pair` (`neomoon-devices-pair-device`
names the device, `neomoon-phone` unless set) also serves a pairing page at the address shown below
the code. Its one button copies a line; pasted into the device's `*scratch*` and evaluated from the
menu, it writes `nm-boot.el`, puts the block with the code into `init.el` and starts: the boot
trades the code for the device key, once, and writes the key into the block.

**A laptop on the iroh tunnel.** With the tunnel up (`docs/iroh-tunnel.md`), `GET /client/boot`
on the tunnel's local port answers the block, configured for that address and the device's name,
with no key. Put it in `init.el`: the first start fetches `nm-boot.el` (`GET /client/boot.el`),
then the bundle.

The session must have a shim socket and take input: see `docs/session-shim.md`. A role
without one shows "link down: the owner does not answer" on the strip; a role with input off shows
a refused message (`input disabled`) with Retry and Discard.
