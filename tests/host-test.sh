#!/bin/sh
# The host service (bin/neom-host, lib/pin.nu) in a throwaway HOME against tests/fake: each kind
# of request through the spool, the writers inside the
# containers, the supervise tick and the pin. The service runs from a clean clone of this tree,
# so that its checks of the checkout pass and the pin has something to move. Nothing real is
# touched. Run it alone: sh tests/host-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d --suffix -neom-host-test); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   $*"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# --- a published history like the real one: every publish is one parentless commit ---
mkdir -p "$tmp/src" "$tmp/bin" "$tmp/state" "$tmp/runtime"
(cd "$here" && git ls-files -co --exclude-standard -z | tar --null -T - -cf - 2>/dev/null) | tar -xf - -C "$tmp/src"
git init -q -b main --bare "$tmp/origin.git"
git -C "$tmp/src" init -q -b main
git -C "$tmp/src" remote add origin "$tmp/origin.git"
publish() { # publish <marker>: replace the remote's main with one new parentless commit; prints it
	git -C "$tmp/src" checkout -q --orphan next
	echo "$1" > "$tmp/src/.publish"
	git -C "$tmp/src" add -A
	git -C "$tmp/src" commit -q -m Homun
	git -C "$tmp/src" branch -q -M main
	git -C "$tmp/src" push -q -f origin main
	git -C "$tmp/src" rev-parse HEAD
}
A=$(publish a)
clone=$tmp/clone
git clone -q "$tmp/origin.git" "$clone"

# --- fakes ---
for n in podman pgrep pkill systemctl loginctl journalctl systemd-run xdg-dbus-proxy notify-send; do ln -s "$here/tests/fake" "$tmp/bin/$n"; done
printf '#!/bin/sh\necho "neomoond $*" >> "$FAKE_LOG"\n' > "$tmp/bin/neomoond"; chmod +x "$tmp/bin/neomoond"
printf '#!/usr/bin/env nu\ndef main [...a] { $"update ($a | str join " ")\\n" | save -a $env.FAKE_LOG }\n' > "$tmp/update"

home=$tmp/home; s=$home/claude/.services; host=$s/host
mkdir -p "$s/mechanic" "$s/scheduler" "$home/.config/claude" "$home/.config/neomoon"
run() {
	env HOME="$home" XDG_RUNTIME_DIR="$tmp/runtime" XDG_CONFIG_HOME="$home/.config" XDG_STATE_HOME="$home/.local/state" \
		NEOMOON_CONTAINERENV="$tmp/not-a-container" NEOMOON_FLAKE=1 CLAUDE_SERVICES_DIR="$s" \
		DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/bus NEOMOON_UPDATE_SCRIPT="$tmp/update" \
		PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/log" FAKE_STATE="$tmp/state" "$@"
}
once() { run nu "$clone/bin/neom-host" once > "$tmp/out" 2>&1 || fail "once: $(cat "$tmp/out")"; }
now() { date +%s; }
ask() { # ask <dir> <id> <json fields after id>
	printf '{"id":"%s",%s}' "$2" "$3" > "$1/.$2.tmp" && mv "$1/.$2.tmp" "$1/$2.json"
}
result() { cat "$host/results/$1.json" 2>/dev/null || echo "(no result for $1)"; }
has() { case "$(result "$1")" in *"$2"*) ;; *) fail "$3: $(result "$1") | $(cat "$tmp/out")" ;; esac; }

# --- the first pass: the spool appears, the supervise tick runs, the state is written ---
: > "$tmp/log"
once
[ -d "$host/requests/cockpit" ] && [ -d "$host/results" ] || fail "no spool after the first pass"
grep -q "podman inspect .*claude-manager" "$tmp/log" || fail "supervise did not look at the manager: $(cat "$tmp/log")"
grep -q "^neomoond task sweep" "$tmp/log" || fail "the task list was not swept: $(cat "$tmp/log")"
grep -q '"pin_state":"none"' "$host/state.json" || fail "state: $(cat "$host/state.json")"
grep -q "^update sync" "$tmp/log" && fail "a host without a pin synced by itself"
ok "first pass: spool, supervise tick, state; no sync without a pin"
grep -q "enable-linger" "$tmp/log" && grep -q '"linger":true' "$host/status.json" || fail "lingering was not turned on: $(cat "$tmp/log")"
: > "$tmp/log"; once
grep -q "enable-linger" "$tmp/log" && fail "lingering that is on was turned on again"
echo no > "$tmp/state/linger"; touch "$tmp/state/linger-refused"; once
grep -q "Access denied.*Run: sudo loginctl enable-linger" "$tmp/out" || fail "a refusal does not say the command: $(cat "$tmp/out")"
grep -q '"linger":false' "$host/status.json" || fail "status.json does not say that lingering is off"
rm "$tmp/state/linger-refused"; echo yes > "$tmp/state/linger"
ok "lingering is turned on once; a refusal names the command"
grep -q "systemctl --user enable --now claude-dbus-proxy" "$tmp/log" || fail "the host service did not enable the bus bridge: $(cat "$tmp/log")"
grep -q "^Restart=always" "$home/.config/systemd/user/claude-dbus-proxy.service" || fail "the bridge unit does not restart itself"
ok "first pass: the bus bridge is enabled once, as a unit systemd restarts"
for k in '"host":{"pid":' '"name":"claude-manager"' '"name":"claude-emacs"' '"units":' '"what":"workspace"' '"staged":'; do
	grep -q "$k" "$host/status.json" || fail "status.json lacks $k: $(cat "$host/status.json" 2>&1)"
done
ok "first pass: the status snapshot names the host service, the containers, the units and the disk"

# --- memory per container, and 2.0's sessions; a program that hangs empties nothing else ---
mkdir -p "$tmp/cgroup/m"; echo 4096 > "$tmp/cgroup/m/memory.current"
printf 'claude-manager\trunning\thealthy\timg\t100\t0\t/m\n' > "$tmp/state/inspect"
printf 'Id=neomoon-host.service\nActiveState=active\n\nId=neomoon-mechanic-0123456789abcdef.service\nActiveState=active\nActiveEnterTimestamp=@200\nMemoryCurrent=8192\n\nId=neomoon-clean.service\nActiveState=failed\nMemoryCurrent=[not set]\nCPUUsageNSec=5000\nNRestarts=2\nInvocationID=ab\n' > "$tmp/state/units-show"
printf 'neomoon-clean.service loaded failed failed Clean\nneomoon-clean.timer loaded active waiting Clean\n' > "$tmp/state/units-list"
v2=$home/.local/state/neomoon-v2; mkdir -p "$v2/state" "$v2/generations/1"
cat > "$tmp/health.py" <<'EOF'
import socket, sys
server = socket.socket(socket.AF_UNIX)
server.bind(sys.argv[1])
server.listen()
kept = []
while True:
    conn = server.accept()[0]
    kept.append(conn)
    if len(sys.argv) > 2:
        conn.recv(100)
        conn.sendall(sys.argv[2].encode() + b"\n")
        conn.close()
EOF
serve() { # serve [<answer>]: 2.0's program, which hangs without one
	rm -f "$v2/state/neomoon.sock"
	python3 -I "$tmp/health.py" "$v2/state/neomoon.sock" "$@" & health=$!
	n=0; while [ ! -S "$v2/state/neomoon.sock" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
}
status() { NEOMOON_CGROUP_ROOT="$tmp/cgroup"; export NEOMOON_CGROUP_ROOT; once; unset NEOMOON_CGROUP_ROOT; }
said() { grep -qF "$1" "$host/status.json" || fail "status.json lacks $1: $(cat "$host/status.json")"; }
seen='"name":"mechanic","unit":"neomoon-mechanic-0123456789abcdef.service","state":"active","started":200,"memory":8192'
serve '{"generation":"1","ok":true,"checks":{},"wanted":{"mechanic":{"alive":true,"failed":0},"errwatch":{"alive":false,"failed":3}}}'
status; kill "$health"
said '"started":100,"restarts":0,"memory":4096'
said "\"v2\":{\"ok\":true,\"generation\":\"1\",\"checks\":{},\"error\":null"
said "$seen,\"health\":{\"alive\":true,\"failed\":0}}"
said '{"unit":"neomoon-clean.service","active":"failed","retired":false,"memory":null,"cpu_ns":5000,"restarts":2,"failed":true,"run":"ab"}'
said '{"unit":"neomoon-clean.timer","active":"active","retired":false}'
said '"name":"errwatch","unit":null,"state":null,"started":null,"memory":null,"health":{"alive":false,"failed":3}}'
serve; begun=$(now); status; kill "$health"
[ "$(($(now) - begun))" -lt 30 ] || fail "a hung program held the round"
said '"memory":4096'
said '"v2":{"ok":null'
said '"error":"no answer: timed out"'
said "$seen,\"health\":null}"
rm -r "$v2" "$tmp/state/inspect" "$tmp/state/units-show" "$tmp/state/units-list"
status; said '"v2":null'
ok "status: memory per container, 2.0's sessions with their health; a hung program leaves the rest"

# --- the iroh node's LAN addresses: written while remote.iroh_port is set, else removed ---
printf '#!/bin/sh\necho %s\n' "'[{\"ifname\":\"eth0\",\"flags\":[\"UP\",\"LOWER_UP\"],\"addr_info\":[{\"family\":\"inet\",\"local\":\"192.0.2.10\",\"scope\":\"global\"}]}]'" > "$tmp/bin/ip"
chmod +x "$tmp/bin/ip"
mkdir -p "$s/neomoon-iroh"
echo '{"remote":{"iroh_port":47614}}' > "$home/.config/claude/config.json"
once
[ "$(cat "$s/neomoon-iroh/lan-addrs" 2>/dev/null)" = 192.0.2.10:47614 ] || fail "lan-addrs: $(cat "$tmp/out")"
grep -q "iroh LAN addresses: 192.0.2.10:47614" "$tmp/out" || fail "the addresses are not said: $(cat "$tmp/out")"
rm "$home/.config/claude/config.json"
once
[ ! -e "$s/neomoon-iroh/lan-addrs" ] || fail "lan-addrs stayed without a port"
ok "tick: the iroh node's LAN addresses follow remote.iroh_port"

# --- a running game: looked for only where `games` is declared; the containers go to low ---
grep -q '"game":null' "$host/status.json" || fail "a host without games looked for one: $(cat "$host/status.json")"
printf '#!/bin/sh\necho "node $*" >> "$FAKE_LOG"\ncat "$FAKE_STATE/game"\n' > "$tmp/bin/games-node"; chmod +x "$tmp/bin/games-node"
printf '{"games":{"node":"%s","arrpc":"/arrpc/src","allow":["My.exe"],"deny":[]}}\n' "$tmp/bin/games-node" > "$home/.config/claude/config.json"
echo '{"running":true,"name":"A Game"}' > "$tmp/state/game"; : > "$tmp/log"
once
grep -q 'node .*/bin/neom-games.mjs /arrpc/src {"allow":\["My.exe"\],"deny":\[\]}' "$tmp/log" || fail "games: $(cat "$tmp/log" "$tmp/out")"
grep -q '"game":{"running":true,"name":"A Game","ts":' "$host/status.json" || fail "status.json lacks the game: $(cat "$host/status.json")"
grep -q '"effective":"low"' "$host/status.json" && grep -q "cpu: low" "$tmp/out" || fail "not low while a game runs: $(cat "$tmp/out")"
echo '{"running":false,"name":null}' > "$tmp/state/game"; once
grep -q '"effective":"full"' "$host/status.json" || fail "still low after the game: $(cat "$host/status.json")"
rm "$tmp/state/game"; once
grep -q "game: the look failed: .*state/game" "$tmp/out" || fail "a failed look is not said: $(cat "$tmp/out")"
rm "$home/.config/claude/config.json"
ok "tick: a running game brings the containers to low, its end undoes it, a failed look is said"

# --- requests through the spool, one per kind ---
printf '{"rev":"%s","url":"%s"}' "$(git -C "$clone" rev-parse HEAD)" "$tmp/origin.git" > "$home/.config/neomoon/pin"
ask "$host/requests" r1 "\"kind\":\"restart\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"reason\":\"heartbeat stale\",\"force\":false}"
once
has r1 '"ok":true' "restart was not granted"
has r1 '"text":"granted ok' "restart has no verdict line"
grep -q "granted ok reason=\"heartbeat stale\" by=mechanic" "$s/mechanic/restart.log" || fail "restart.log: $(cat "$s/mechanic/restart.log")"
grep -q "podman run .*--name=claude-manager" "$tmp/log" || fail "the manager's container was not recreated"
ask "$host/requests" r2 "\"kind\":\"restart\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"reason\":\"again\"}"
once
has r2 '"ok":false' "a second restart within 10 minutes was granted"
has r2 'under 600s' "the restart limiter did not answer"
ask "$host/requests" r3 "\"kind\":\"restart\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"reason\":\"\"}"
once
has r3 'reason is empty' "an empty reason passed"
ok "restart: granted, logged, recreated; limiter and validation as before"

ask "$host/requests" o1 "\"kind\":\"role\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"action\":\"retry\",\"role\":\"nosuch\",\"reason\":\"x\"}"
ask "$host/requests" o2 "\"kind\":\"role\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"action\":\"delete\",\"role\":\"editor\",\"reason\":\"x\"}"
ask "$host/requests" o3 "\"kind\":\"role\",\"from\":\"mechanic\",\"ts\":$(($(now) - 900)),\"args\":{\"action\":\"retry\",\"role\":\"editor-a\",\"reason\":\"x\"}"
once
has o1 'not a role container of this host' "an unknown role passed"
has o2 'action is not retry or rollback' "an unknown action passed"
has o3 's old' "an old role request passed"
grep -q "refused retry nosuch" "$s/mechanic/role-request.log" || fail "role-request.log: $(cat "$s/mechanic/role-request.log")"
ok "role: reaches its script, which refuses and logs as before"

ask "$host/requests" c1 "\"kind\":\"recreate\",\"from\":\"cockpit\",\"ts\":$(now),\"args\":{\"force\":true}"
ask "$host/requests/cockpit" c2 "\"kind\":\"recreate\",\"from\":\"manager\",\"ts\":$(($(now) - 900)),\"args\":{}"
once
has c1 'only taken from the cockpit' "a recreate from the shared spool was taken"
has c2 'stale request' "an old recreate passed"
has c2 '"from":"cockpit"' "the cockpit's part does not set the sender"
ok "recreate: only from the cockpit's part of the spool; age checked"

ask "$host/requests" p1 "\"kind\":\"report\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"op\":\"launch\"}"
ask "$host/requests" p2 "\"kind\":\"report\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"op\":\"file\",\"title\":\"\"}"
once
has p1 'unknown request' "an unknown report op passed"
has p2 'a report needs a title' "a report without a title passed"
printf '{"report":{"repo":"o/r"}}\n' > "$home/.config/claude/config.json"
ask "$host/requests" p5 "\"kind\":\"report\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"op\":\"show\"}"
once
has p5 "report-token (mode 600)" "a missing token is not said"
(umask 077 && echo t > "$home/.config/neomoon/report-token")
printf '#!/bin/sh\necho https://example.invalid/issues/7\n' > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
ask "$host/requests" p3 "\"kind\":\"report\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"op\":\"file\",\"title\":\"t\",\"body\":\"b\"}"
once
has p3 'filed: https://example.invalid/issues/7' "a report was not filed"
printf '#!/nonexistent/sh\n' > "$tmp/bin/gh"
ask "$host/requests" p4 "\"kind\":\"report\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"op\":\"reply\",\"n\":7,\"text\":\"x\"}"
once
has p4 'External command failed: ' "a program that does not start is not named"
rm "$tmp/bin/gh" "$home/.config/claude/config.json" "$home/.config/neomoon/report-token"
ok "report: reaches its script, is filed, and a failure names the program"

printf '{"host_services":{"tool":{"unit":"tool.target","port":9001}}}\n' > "$home/.config/claude/config.json"
: > "$tmp/log"
ask "$host/requests" u1 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"start\",\"name\":\"tool\"}"
ask "$host/requests" u2 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"stop\",\"name\":\"tool\"}"
ask "$host/requests" u3 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"start\",\"name\":\"sshd.service\"}"
ask "$host/requests" u4 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"mask\",\"name\":\"tool\"}"
once
has u1 'start tool.target' "a declared unit was not started"
has u2 'stop tool.target' "a declared unit was not stopped"
has u3 'no such service in the host config' "a unit nobody declared passed"
has u4 'the actions are start and stop' "an unknown action on a unit passed"
grep -q '^systemctl --user start --no-block tool.target' "$tmp/log" || fail "unit: $(cat "$tmp/log")"
! grep -q 'sshd' "$tmp/log" || fail "a refused unit reached systemctl"
grep -q '"services":{"tool":' "$host/status.json" || fail "status.json lacks the host services"
rm "$home/.config/claude/config.json"
ok "unit: only what the host config declares, start and stop only"

mkfifo "$host/requests/pipe.json"
printf '{"kind":"sync","from":"manager","ts":1}' > "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$host/requests/link.json"
once
has pipe 'not a plain file' "a pipe was read"
has link 'not a plain file' "a link was followed"
ok "a request that is no plain file is refused, and the service goes on"

ask "$host/requests" s1 "\"kind\":\"sync\",\"from\":\"manager\",\"ts\":$(now),\"args\":{}"
ask "$host/requests" x1 "\"kind\":\"shell\",\"from\":\"manager\",\"ts\":$(now),\"args\":{}"
ask "$host/requests" x2 "\"kind\":\"restart\",\"from\":\"Not A Role\",\"ts\":$(now),\"args\":{}"
printf '{"kind": [' > "$host/requests/x3.json"
once
has s1 'pin current' "sync with the pin set"
has x1 'kind is not one of' "an unknown kind passed"
has x2 'from is not a role name' "a bad sender passed"
has x3 'not JSON' "a malformed request passed"
[ -z "$(ls "$host/requests"/*.json 2>/dev/null)" ] || fail "requests left in the spool"
ok "sync with the pin set; unknown kind, bad sender and malformed JSON refused with a result"

mkdir -p "$s/proxy" "$s/emacs"; touch "$s/proxy/run" "$s/emacs/run"; echo editor > "$s/emacs/only"
ui=$host/requests/cockpit
ask "$ui" s1 "\"kind\":\"service\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"proxy\"}"
ask "$ui" s2 "\"kind\":\"service\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"emacs\"}"
ask "$ui" s3 "\"kind\":\"service\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"x; id\"}"
ask "$ui" s4 "\"kind\":\"service\",\"ts\":$(now),\"args\":{\"action\":\"stop\",\"name\":\"proxy\"}"
ask "$host/requests" s5 "\"kind\":\"service\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"proxy\"}"
once
has s1 'restarted proxy' "the service was not restarted"
grep -q "podman exec claude-manager claude-services restart proxy" "$tmp/log" || fail "no restart in the manager's container: $(grep 'podman exec' "$tmp/log")"
has s2 'does not run in the manager' "a service of another container was restarted"
has s3 'not a service name' "a bad service name passed"
has s4 'the actions are restart' "another action passed"
has s5 'only taken from the cockpit' "a service restart from the shared spool was taken"
[ "$(grep -c "claude-services restart" "$tmp/log")" = 1 ] || fail "more than one restart ran"
ok "service: one restart in the manager's container, only from the cockpit, names and action checked"

grep -q '"name":"claude-mechanic"' "$host/status.json" && fail "a mechanic that is not enabled is in the status"
echo '{"roles": ["mechanic"]}' > "$home/.config/claude/config.json"; once
grep -q '"name":"claude-mechanic"' "$host/status.json" || fail "the mechanic's container is not watched: $(cat "$host/status.json")"
mkdir -p "$home/.config/neomoon/roles"
echo '{"session": {"v2": true}, "seat": {"kind": "none"}}' > "$home/.config/neomoon/roles/mechanic.json"
ask "$ui" d1 "\"kind\":\"side\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"role\":\"mechanic\"}"
ask "$ui" d2 "\"kind\":\"side\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"role\":\"intake\"}"
once
has d1 'not signed in on 2.0' "side: the restart did not go to the session"
has d2 'refused: intake' "side: a role without a container or a session was restarted"
grep -q '"name":"claude-mechanic"' "$host/status.json" && fail "a container that is switched off is missed"
rm -r "$home/.config/neomoon/roles" "$home/.config/claude/config.json"
ok "a container that the host config switched off is not in the status, and a restart is one of its session"

mkdir -p "$s/wow"; touch "$s/wow/run"
echo '{"role_services": ["wow"]}' > "$home/.config/claude/config.json"
ask "$host/requests" r1 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"stop\",\"name\":\"wow\"}"
ask "$host/requests" r2 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"wow\"}"
ask "$host/requests" r3 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"proxy\"}"
ask "$host/requests" r4 "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"logs\",\"name\":\"wow\"}"
once
has r1 'stopped wow' "a listed service was not stopped"
has r2 'restarted wow' "a listed service was not restarted"
has r3 'refused' "a service that is not listed was restarted"
has r4 'the actions are start, stop, restart' "an unknown action on a listed service passed"
grep -q "podman exec claude-manager claude-services stop wow" "$tmp/log" || fail "no stop in the manager's container"
[ "$(grep -c "claude-services restart proxy" "$tmp/log")" = 1 ] || fail "a role restarted a service that is not listed"
rm "$home/.config/claude/config.json"
ok "unit: a role changes only the services of the manager's container that the host config lists"

mkdir -p "$s/neomoon-iroh" "$s/neomoon-gateway"; touch "$s/neomoon-iroh/run" "$s/neomoon-gateway/run"; echo editor > "$s/neomoon-gateway/only"
run env MECHANIC_DIR="$s/mechanic" CLAUDE_ROLE=mechanic python3 "$here/bin/claude-mechanic-request" link restart neomoon-iroh
ask "$host/requests" k1 "\"kind\":\"link\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"name\":\"neomoon-gateway\"}"
ask "$host/requests" k2 "\"kind\":\"link\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"name\":\"proxy\"}"
ask "$host/requests" k3 "\"kind\":\"link\",\"from\":\"reviewer\",\"ts\":$(now),\"args\":{\"name\":\"neomoon-iroh\"}"
once
grep -q "podman exec claude-manager claude-services restart neomoon-iroh" "$tmp/log" || fail "link: the iroh node was not restarted: $(grep 'podman exec' "$tmp/log")"
has k1 'restarted neomoon-gateway' "link: the gateway was not restarted"
grep -q "podman exec claude-emacs claude-services restart neomoon-gateway" "$tmp/log" || fail "link: not in the editor's container: $(grep 'podman exec' "$tmp/log")"
has k2 'none of the links' "link: a service that is no link was restarted"
has k3 'only the mechanic' "link: another role restarted one"
echo 2.0 > "$s/neomoon-gateway/only"
gen=$home/.local/state/neomoon-v2/generations/1/share/neomoon/core/neomoon/sandbox
mkdir -p "$gen"
echo 'import os, sys; print("service.py", *sys.argv[1:], file=open(os.environ["FAKE_LOG"], "a")); sys.exit(os.environ.get("FAIL"))' > "$gen/service.py"
ask "$host/requests" k4 "\"kind\":\"link\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"name\":\"neomoon-gateway\"}"
once
has k4 'restarted neomoon-gateway on 2.0' "link: a service of 2.0 was not restarted"
grep -q "^service.py neomoon-gateway start" "$tmp/log" || fail "link: not by the generation's service.py: $(cat "$tmp/log")"
ask "$host/requests" k5 "\"kind\":\"link\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"name\":\"neomoon-gateway\"}"
FAIL="no set" once
has k5 '"ok":false,"text":"restart of neomoon-gateway on 2.0 failed: no set"' "link: a failure on 2.0 is not told"

# --- 2.0's services follow a generation that proved good: each tried once, no slot, none that was given back ---
v2=$home/.local/state/neomoon-v2
mkdir -p "$v2/state" "$tmp/store"
for n in 1 2 3; do mkdir -p "$tmp/store/$n"; cp -r "$v2/generations/1/share" "$tmp/store/$n/"; done
rm -r "$v2/generations/1"; for n in 1 2; do ln -s "$tmp/store/$n" "$v2/generations/$n"; done
# it makes the spec as the real one does, but for the service named in $FAIL
for n in 1 2 3; do cat > "$tmp/store/$n/share/neomoon/core/neomoon/sandbox/service.py" <<'EOF'
import os, pathlib, sys
if sys.argv[1] == "list":
    sys.exit(print("docs", "errwatch", "haiku", "metrics", sep="\n"))
name, here = sys.argv[1], pathlib.Path(__file__).parents[5]
print("service.py", here.name, name, file=open(os.environ["FAKE_LOG"], "a"))
if name == os.environ.get("FAIL"):
    sys.exit(f"{name}: it cannot work there; back to the copy before")
(pathlib.Path.home() / ".local/state/neomoon-v2/services" / name / "role.json").write_text(f"{here}/bin")
EOF
done
spec() { mkdir -p "$v2/services/$1" "$s/$1"; echo "$tmp/store/$2/bin" > "$v2/services/$1/role.json"; echo "$3" > "$s/$1/only"; }
spec docs 1 2.0; spec errwatch 1 2.0; spec haiku 2 2.0; spec metrics 1 ""; spec claude-neomacs-b 1 2.0; spec neomoon-gateway 1 2.0
python3 -I - "$v2/state/store.sqlite" <<'EOF'
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as db:
    db.execute("CREATE TABLE wanted (session TEXT PRIMARY KEY, spec TEXT)")
    names = ("docs", "errwatch", "haiku", "metrics", "claude-neomacs-b", "neomoon-gateway")
    db.executemany("INSERT INTO wanted VALUES (?, '')", [(name,) for name in names])
EOF
renewed() { : > "$tmp/log"; for _ in 1 2 3 4 5; do once; cat "$tmp/out" >> "$tmp/said"; done; grep "^${1:-service.py}" "$tmp/log" | sort | tr '\n' ' ' || true; }
echo '{"bad":{},"good":[1]}' > "$v2/generations/verdicts.json"
[ "$(renewed)" = "" ] || fail "renew: a generation that has not proved good was taken: $(cat "$tmp/log")"
echo '{"bad":{},"good":[1,2]}' > "$v2/generations/verdicts.json"
FAIL=errwatch; export FAIL; : > "$tmp/said"
got=$(renewed)
[ "$got" = "service.py 2 docs service.py 2 errwatch service.py 2 neomoon-gateway " ] || fail "renew: $got | $(cat "$tmp/said")"
unset FAIL
grep -q "generation 2: restart of errwatch on 2.0 failed: errwatch: it cannot work there; back to the copy before" "$tmp/said" || fail "renew: a failure is not said: $(cat "$tmp/said")"
[ "$(grep -c "^neomoond .*service-old: errwatch" "$tmp/log")" = 1 ] || fail "renew: a failure is not told once: $(cat "$tmp/log" "$tmp/said")"
spec docs 1 2.0 # as by neom undo
[ "$(renewed)" = "" ] || fail "renew: tried again for the same generation: $(cat "$tmp/log")"
ln -s "$tmp/store/3" "$v2/generations/3"; echo '{"bad":{},"good":[1,2,3]}' > "$v2/generations/verdicts.json"
got=$(renewed)
[ "$got" = "service.py 3 docs service.py 3 errwatch service.py 3 haiku service.py 3 neomoon-gateway " ] || fail "renew: the next generation: $got"
ok "2.0's services start again once on a generation that proved good; a failure is told once; no slot, none that was given back"

for n in docs metrics claude-neomacs-b; do ask "$host/requests" "v-$n" "\"kind\":\"link\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"name\":\"$n\"}"; done
ask "$host/requests" v-other "\"kind\":\"link\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"name\":\"docs\"}"
once
has v-docs 'restarted docs on 2.0' "link: the mechanic could not restart a service of 2.0"
has v-metrics 'refused' "link: a service that was given back was restarted"
has v-claude-neomacs-b 'refused' "link: an editor slot was restarted"
has v-other 'only the mechanic' "link: another role restarted a service of 2.0"
echo '{"role_services": ["docs"]}' > "$home/.config/claude/config.json"
ask "$host/requests" v-listed "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"docs\"}"
ask "$host/requests" v-unlisted "\"kind\":\"unit\",\"from\":\"manager\",\"ts\":$(now),\"args\":{\"action\":\"restart\",\"name\":\"errwatch\"}"
once
has v-listed 'restarted docs on 2.0' "unit: a listed service was not restarted once 2.0 had it"
has v-unlisted 'refused' "unit: a service of 2.0 that is not listed was restarted"
rm "$home/.config/claude/config.json"

# --- the roles' sessions follow it too, each once it is idle; a unit is up while $tmp/state/unit-<role> is there ---
store4() { cp -r "$tmp/store/3" "$tmp/store/4"; ln -s "$tmp/store/4" "$v2/generations/4"; }
# it makes the spec and starts the unit, but that of `breaks` ends at once in generation 4
cat > "$tmp/store/3/share/neomoon/core/neomoon/sandbox/trial.py" <<'EOF'
import os, pathlib, sys
role, here, home = sys.argv[1], pathlib.Path(__file__).parents[5], pathlib.Path.home()
print("trial.py", here.name, role, file=open(os.environ["FAKE_LOG"], "a"))
(home / ".local/state/neomoon-v2" / role / "role.json").write_text(f"{here}/bin")
(home / "claude/.services" / role / "heartbeat").write_text("")
unit = pathlib.Path(os.environ["FAKE_STATE"]) / f"unit-{role}"
unit.unlink(missing_ok=True) if (role, here.name) == ("breaks", "4") else unit.touch()
EOF
store4
mkdir "$tmp/real"; mv "$tmp/bin/systemctl" "$tmp/real/"
cat > "$tmp/bin/systemctl" <<EOF
#!/bin/sh
case "\$*" in "--user is-active neomoon-"*-????????????????.service) n=\${3#neomoon-}; [ -e "$tmp/state/unit-\${n%-*}" ]; exit ;; esac
exec "$tmp/real/systemctl" "\$@"
EOF
chmod +x "$tmp/bin/systemctl"
told="agent breaks command fresh idle manager message monitor rests stopped turn undone"
mkdir -p "$home/.config/neomoon/roles"
for r in $told; do
	mkdir -p "$v2/$r/home/.claude" "$v2/state/sessions/$r" "$s/$r"
	echo '{"session":{"v2":true}}' > "$home/.config/neomoon/roles/$r.json"
	echo "$tmp/store/3/bin" > "$v2/$r/role.json"
	touch "$v2/$r/home/.claude/.credentials.json" "$tmp/state/unit-$r"
	touch -d '10 minutes ago' "$v2/state/sessions/$r/2.journal"
done
touch "$v2/state/sessions/fresh/2.journal"; rm "$tmp/state/unit-rests" "$tmp/state/unit-stopped"
db() { python3 -I -c 'import sqlite3, sys; db = sqlite3.connect(sys.argv[1]); db.executescript(sys.stdin.read()); db.close()' "$v2/state/store.sqlite"; }
{
	cat <<'EOF'
DELETE FROM wanted;
CREATE TABLE sessions (id TEXT, state TEXT); CREATE TABLE runs (session TEXT, n INTEGER);
CREATE TABLE messages (session TEXT, state TEXT); CREATE TABLE agents (session TEXT, what TEXT);
CREATE TABLE jobs (session TEXT, kind TEXT, what TEXT, listed INTEGER); CREATE TABLE live (session TEXT, tasks INTEGER);
EOF
	for r in $told; do
		[ "$r" = stopped ] || echo "INSERT INTO wanted VALUES ('$r', '');"
		echo "INSERT INTO sessions VALUES ('$r', 'idle'); INSERT INTO runs VALUES ('$r', 1), ('$r', 2); INSERT INTO messages VALUES ('$r', 'confirmed');"
	done
	cat <<'EOF'
UPDATE sessions SET state = 'running' WHERE id IN ('turn', 'undone');
INSERT INTO agents VALUES ('agent', 'reads a log'); INSERT INTO messages VALUES ('message', 'written');
INSERT INTO jobs VALUES ('command', 'local_bash', 'make', 1); INSERT INTO live VALUES ('command', 1), ('monitor', 1), ('idle', 0);
EOF
} | db
NEOMOON_MOVE_WAIT=0; export NEOMOON_MOVE_WAIT
echo '{"bad":{},"good":[1,2,3,4]}' > "$v2/generations/verdicts.json"; : > "$tmp/said"
got=$(renewed trial.py)
[ "$got" = "trial.py 3 breaks trial.py 4 breaks trial.py 4 idle " ] || fail "renew: the idle roles: $got | $(cat "$tmp/said")"
[ "$(grep -c "^neomoond .*role-old: breaks .*back on version 3" "$tmp/log")" = 1 ] || fail "renew: a role that failed is not told of once: $(grep neomoond "$tmp/log")"
echo "$tmp/store/2/bin" > "$v2/undone/role.json" # as by neom undo
touch "$tmp/state/unit-rests"; touch -d '10 minutes ago' "$v2/state/sessions/fresh/2.journal"
echo "UPDATE sessions SET state = 'idle'; DELETE FROM agents; DELETE FROM jobs; UPDATE live SET tasks = 0; UPDATE messages SET state = 'confirmed';" | db
got=$(renewed trial.py; renewed trial.py)
[ "$got" = "trial.py 4 agent trial.py 4 command trial.py 4 fresh trial.py 4 message trial.py 4 monitor trial.py 4 rests trial.py 4 turn " ] || fail "renew: the roles that worked: $got | $(cat "$tmp/said")"
# what the user gave a role or took back: when it is idle; what it has already needs nothing
mkdir "$tmp/store/4/bin"; printf '#!/bin/sh\n[ "$1 $2" = "grant show" ] && cat "%s"\n' "$tmp/grants" > "$tmp/store/4/bin/neomoon"; chmod +x "$tmp/store/4/bin/neomoon"
grant() { echo "{\"role\":\"$1\",\"path\":\"/x\",\"rw\":false,\"until\":null,\"has\":$2,\"due\":$3,\"why\":null}"; }
echo "[$(grant agent false true),$(grant turn true true),$(grant idle true false)]" > "$tmp/grants"
echo "UPDATE sessions SET state = 'running' WHERE id = 'turn';" | db
regranted() { : > "$tmp/log"; once; grep "^trial.py" "$tmp/log" | tr '\n' ' ' || true; }
got=$(regranted)
[ "$got" = "trial.py 4 agent " ] || fail "regrant: $got | $(cat "$tmp/out")"
echo "UPDATE sessions SET state = 'idle';" | db
echo "[$(grant turn true true)]" > "$tmp/grants"
got=$(regranted)
[ "$got" = "trial.py 4 turn " ] || fail "regrant: one taken back: $got | $(cat "$tmp/out")"
ok "a role starts again for what the user gave it or took back once it is idle, and no other"
unset NEOMOON_MOVE_WAIT
mv "$tmp/real/systemctl" "$tmp/bin/systemctl"
for r in $told; do rm -r "$s/$r" "$home/.config/neomoon/roles/$r.json"; done
ok "2.0's roles start again once, each when it is idle; a failure is told once; not the manager, nor one that rests, was stopped or put back"

rm -r "$v2"; for n in docs errwatch haiku metrics claude-neomacs-b; do rm -r "$s/$n"; done
ok "link: the mechanic restarts the services between machines, each where it runs, and no other"

ask "$host/requests" mechanic-00000001 "\"kind\":\"build\",\"from\":\"mechanic\",\"ts\":$(now)"
once
has mechanic-00000001 'this host has no queue' "build: a host without the queue does not say so"
printf '#!/bin/sh\necho "pueue $*" >> "%s"\n[ "$1" != status ] || echo %s\n' "$tmp/log" "'{\"tasks\":{},\"groups\":{\"builds\":{\"status\":\"Paused\"}}}'" > "$tmp/bin/neomoon-pueue"
chmod +x "$tmp/bin/neomoon-pueue"
ask "$host/requests" mechanic-00000002 "\"kind\":\"build\",\"from\":\"mechanic\",\"ts\":$(now),\"args\":{\"command\":\"id\"}"
ask "$host/requests" no.ticket "\"kind\":\"build\",\"from\":\"mechanic\",\"ts\":$(now)"
once
has mechanic-00000002 '"ok":true,"text":"the end of the pause"' "build: no place was asked for"
has no.ticket 'that is no ticket' "build: a name that is no ticket passed"
[ "$(grep -c '^pueue add' "$tmp/log")" = 1 ] && grep -q '^pueue add --group builds --priority 0 --label mechanic-00000002 -- .*/neom-turn place mechanic-00000002$' "$tmp/log" || fail "build: $(grep '^pueue' "$tmp/log")"
rm "$tmp/bin/neomoon-pueue"
ok "build: a ticket's name gets a place in the queue, and nothing else of the request goes there"

# --- the writers: the spool when the host service has made it, the old files otherwise ---
req() { run env MECHANIC_DIR="$1/mechanic" CLAUDE_ROLE=mechanic python3 "$here/bin/claude-mechanic-request" restart "why"; }
req "$s"
grep -lq '"kind": *"restart".*"from": *"mechanic".*"reason": *"why"' "$host/requests"/*.json || fail "claude-mechanic-request did not write the spool: $(cat "$host/requests"/*.json)"
rm -f "$host/requests"/*.json
mkdir -p "$tmp/bare/mechanic"; req "$tmp/bare"
grep -q '"reason":"why"' "$tmp/bare/mechanic/restart-request" || fail "claude-mechanic-request without a spool"
(run env CLAUDE_ROLE=manager python3 "$here/bin/neom-report" show > "$tmp/report" 2>&1 || true) &
n=0; while [ -z "$(ls "$host/requests"/*.json 2>/dev/null)" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
grep -lq '"kind": *"report"' "$host/requests"/*.json || fail "neom-report did not write the spool"
once; wait
[ -s "$tmp/report" ] || fail "neom-report got no answer"
ok "writers: claude-mechanic-request and homun-report use the spool, else the old files"

# --- a host on the Nix package has no pin: its store path may act, a checkout with no pin may not ---
unpublished() { run env XDG_CONFIG_HOME="$tmp/nopin" XDG_STATE_HOME="$tmp/nopin" nu -c "use $here/lib/pin.nu; pin unpublished $1 | default ok"; }
[ "$(unpublished /nix/store/0123-source)" = ok ] || fail "a store host may not act: $(unpublished /nix/store/0123-source)"
[ "$(unpublished "$clone")" = "no pin: nothing is published" ] || fail "a checkout with no pin may act: $(unpublished "$clone")"
ok "role and restart requests: allowed from the store without a pin, refused from a checkout without one"

# --- the pin ---
pin() { printf '{"rev":"%s","url":"%s"}' "$1" "${2:-$tmp/origin.git}" > "$home/.config/neomoon/pin"; }
apply() { run nu -c "use $clone/lib/pin.nu; pin apply $clone ${1:-false} | to json --raw"; }
state() { case "$(apply "${2:-false}")" in *"\"state\":\"$1\""*) ;; *) fail "$3: $(apply "${2:-false}")" ;; esac; }
head() { git -C "$clone" rev-parse HEAD; }

# The case that stranded a clean clone: it sits at an older publish, a fetch has moved origin/main
# on to a later one, and no record names its HEAD. Its HEAD then looks like a local commit to
# `rev-list origin/main..HEAD`.
publish b > /dev/null; git -C "$clone" fetch -q; C=$(publish c)
rm -f "$clone/.git/neomoon-pin"
[ "$(head)" = "$A" ] && [ -n "$(git -C "$clone" rev-list origin/main..HEAD)" ] && [ ! -e "$clone/.git/neomoon-pin" ] || fail "the stranded case is not set up"
pin "$C"
state moved false "a clean clone at an older publish was not moved"
[ "$(head)" = "$C" ] && [ "$(cat "$clone/.git/neomoon-pin")" = "$C" ] || fail "not at the pin"
state current false "a second apply"
ok "pin: a clean clone at an older publish, behind a fetched origin/main, moves to the pin"

D=$(publish d); pin "$D"
echo x > "$clone/.publish"
state held false "uncommitted changes were overwritten"
state held true "force moved over uncommitted changes"
git -C "$clone" checkout -q .publish
touch "$clone/untracked"; state moved false "an untracked file held the clone"; rm "$clone/untracked"
E=$(publish e); pin "$E"
echo y > "$clone/mine"; git -C "$clone" add mine; git -C "$clone" commit -q -m mine
state held false "a local commit was discarded"
git -C "$clone" commit -q --amend -m "mine, amended"
state held false "an amended commit was discarded"
state moved true "force did not move over local commits"
pin 0123456789012345678901234567890123456789
state failed false "a commit that cannot be fetched"
[ "$(head)" = "$E" ] || fail "the clone moved off $E"
pin "$E" https://example.invalid/other.git
F=$(publish f); pin "$F" https://example.invalid/other.git
state held false "a checkout of another origin was moved"
ok "pin: uncommitted changes, local and amended commits and another origin hold; force; an unknown commit fails"

# The service follows the pin itself, starts no sync for a failed commit, and syncs once otherwise
pin "$F"; : > "$tmp/log"
once
[ "$(head)" = "$F" ] || fail "the service did not follow the pin: $(cat "$tmp/out")"
grep -q "pin moved" "$tmp/out" || fail "the move is not in the log: $(cat "$tmp/out")"
grep -q "^update sync" "$tmp/log" && fail "synced from the old code instead of starting again first"
once
n=0; while ! grep -q "^update sync" "$tmp/log" && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
grep -q "^update sync" "$tmp/log" || fail "no sync after the move: $(cat "$tmp/out")"
sed '/^update sync/q' "$tmp/log" | grep -q "podman inspect .*claude-manager" || fail "the sync went before the containers, which it holds back: $(cat "$tmp/log")"
grep -q "\"pin_state\":\"current\"" "$host/state.json" || fail "state: $(cat "$host/state.json")"
printf '%s 1\n' "$F" > "$home/.config/claude/sync-failed"; : > "$tmp/log"
once; sleep 0.5
grep -q "^update sync" "$tmp/log" && fail "a failed commit was synced again by itself"
grep -q "failed before" "$tmp/out" || fail "the failed sync is not said: $(cat "$tmp/out")"
run nu "$clone/run.nu" host sync > "$tmp/out" 2>&1 || fail "host sync: $(cat "$tmp/out")"
grep -q "^update sync" "$tmp/log" || fail "host sync did not retry"
echo running "$(now)" > "$s/update/state"; G=$(publish g); pin "$G"
once
[ "$(head)" = "$F" ] || fail "the checkout was moved under a running update"
rm "$s/update/state"; once
[ "$(head)" = "$G" ] || fail "the pin was not followed once the update ended"
ok "service: follows the pin, syncs once after starting again, not a failed commit; host sync retries; waits for a running update"

# --- a role left on its old image because it worked goes on once it has been quiet, by a second sync ---
once; n=0; while ! grep -q "^update sync" "$tmp/log" && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
printf '{"rev":"%s","roles":[{"role":"mechanic","name":"claude-mechanic","work":"a turn"}]}' "$(head)" > "$home/.config/claude/roll-held.json"
echo "running healthy 0" > "$tmp/state/c-claude-mechanic"
echo "command running for 12 min" > "$tmp/state/busy-claude-mechanic"
quiet() { NEOMOON_QUIET_S=$1; export NEOMOON_QUIET_S; once; unset NEOMOON_QUIET_S; }
quiet 0
grep -q "quiet now" "$tmp/out" && fail "recreated over the mechanic's work: $(cat "$tmp/out")"
rm "$tmp/state/busy-claude-mechanic"
quiet 300
grep -q "quiet now" "$tmp/out" && fail "recreated at the first quiet look: $(cat "$tmp/out")"
quiet 0
grep -q "quiet now: claude-mechanic" "$tmp/out" || fail "not recreated once quiet: $(cat "$tmp/out")"
rm "$home/.config/claude/roll-held.json"
ok "a role on hold waits until it is quiet, then for the quiet time, and goes on by itself"

# --- the loop itself: it follows a new pin, starts again from the new code and keeps answering ---
H=$(publish h); pin "$H"; : > "$tmp/log"
run nu "$clone/run.nu" host run > "$tmp/loop" 2>&1 &
loop=$!
n=0; while ! grep -q "^update sync" "$tmp/log" && [ "$n" -lt 150 ]; do sleep 0.1; n=$((n + 1)); done
ask "$host/requests" l1 "\"kind\":\"sync\",\"from\":\"manager\",\"ts\":$(now),\"args\":{}"
n=0; while ! grep -q '"state":"done"' "$host/results/l1.json" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
kill "$loop" 2>/dev/null; wait "$loop" 2>/dev/null || true
[ "$(head)" = "$H" ] || fail "the loop did not follow the pin: $(cat "$tmp/loop")"
[ "$(grep -c "host: started from" "$tmp/loop")" = 2 ] || fail "the loop did not start again after the move: $(cat "$tmp/loop")"
grep -q "systemctl --user disable --now claude-supervise.timer" "$tmp/log" || fail "the replaced units were not stopped"
has l1 'pin current' "the loop did not answer a request within 5 s"
ok "loop: stops the replaced units, follows the pin, starts again from the new code, answers within seconds"

echo "all passed"
