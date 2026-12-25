# Penpot, the design tool, as five containers on the host (`neom penpot`, and the request kind
# `penpot` of bin/neom-host): http://localhost:9001 on this computer and, through a relay, in every
# live container. Started on demand; a stop frees its memory. The designs stay in the podman volumes
# penpot-postgres and penpot-assets.
#
# Penpot has no switch for "no accounts": a page of ours in its web server (penpot/auto-sign-in.html)
# signs every browser in to one local account, made on the first visit. That is only fit for a port
# nobody else reaches, so it listens on 127.0.0.1 and nothing here is a secret.

use ports.nu
use request.nu
use roles.nu
use store.nu

const FILES = path self penpot
const VERSION = "2.20.0"
const PORT = 9001
export const URL = $"http://localhost:($PORT)"
# The first start downloads the images; the server then needs up to a minute
const READY_S = 180

const SHARED = {
    # Registration stays on: the sign-in page makes the account with it
    PENPOT_FLAGS: "disable-email-verification disable-secure-session-cookies disable-telemetry disable-onboarding disable-admin-console"
    PENPOT_PUBLIC_URI: $URL
    PENPOT_SECRET_KEY: "only-reachable-from-this-computer"
}
const REDIS = "redis://penpot-valkey/0"

# In the order they start. `ready` is a command in the container that succeeds once it answers
def parts []: nothing -> list<record> {
    [
        {
            name: postgres, image: "docker.io/library/postgres:15", memory: 512m
            env: {POSTGRES_INITDB_ARGS: "--data-checksums", POSTGRES_DB: penpot, POSTGRES_USER: penpot, POSTGRES_PASSWORD: penpot}
            # SIGINT is its fast shutdown
            args: ["--stop-signal=SIGINT" "--volume=penpot-postgres:/var/lib/postgresql/data"]
            # Over TCP: while it sets itself up the first time it answers on its socket only
            ready: [pg_isready -h 127.0.0.1 -U penpot]
        }
        {
            name: valkey, image: "docker.io/valkey/valkey:8.1", memory: 192m
            env: {VALKEY_EXTRA_FLAGS: "--maxmemory 128mb --maxmemory-policy volatile-lfu"}
            args: [], ready: [valkey-cli ping]
        }
        {
            name: backend, image: $"docker.io/penpotapp/backend:($VERSION)", memory: 1536m
            env: ($SHARED | merge {
                PENPOT_DATABASE_URI: "postgresql://penpot-postgres/penpot"
                PENPOT_DATABASE_USERNAME: penpot
                PENPOT_DATABASE_PASSWORD: penpot
                PENPOT_REDIS_URI: $REDIS
                PENPOT_OBJECTS_STORAGE_BACKEND: fs
                PENPOT_OBJECTS_STORAGE_FS_DIRECTORY: /opt/data/assets
                PENPOT_TELEMETRY_ENABLED: "false"
                JVM_OPTS: "-Xmx768m"
            })
            args: ["--volume=penpot-assets:/opt/data/assets"], ready: []
        }
        {
            # Renders the exports (PNG, SVG, PDF)
            name: exporter, image: $"docker.io/penpotapp/exporter:($VERSION)", memory: 1g
            env: ($SHARED | merge {PENPOT_INTERNAL_URI: "http://penpot-frontend:8080", PENPOT_REDIS_URI: $REDIS})
            args: [], ready: []
        }
        {
            name: frontend, image: $"docker.io/penpotapp/frontend:($VERSION)", memory: 256m
            # One user: by default it reserves memory for 65535 connections on every CPU
            env: ($SHARED | merge {PENPOT_HTTP_SERVER_WORKER_PROCESSES: 2, PENPOT_HTTP_SERVER_WORKER_CONNECTIONS: 1024})
            args: [
                $"--publish=127.0.0.1:($PORT):8080"
                "--volume=penpot-assets:/opt/data/assets"
                ...([[file at]; [http.conf http.d/auto-sign-in.conf] [server.conf server.d/auto-sign-in.conf] [location.conf location.d/auto-sign-in.conf] [auto-sign-in.html pages/auto-sign-in.html]]
                    | each {|f| $"--volume=($FILES | path join $f.file):/etc/nginx/overrides/($f.at):ro" })
            ]
            ready: []
        }
    ]
}

def names []: nothing -> list<string> { parts | get name | each { $"penpot-($in)" } }

def state-file []: nothing -> path { $env.HOME | path join claude .services host penpot.json }

# {state: starting|running|stopped|failed, text, ts}: read by container/cmd/neomoon-penpot
def say-state [state: string, text: string = ""] { {state: $state, text: $text, ts: (request now)} | store json (state-file) }

def answers []: nothing -> bool { try { http get --max-time 3sec $"($URL)/readyz" | ignore; true } catch { false } }

def --wrapped podman [...args: string] {
    let r = ^podman ...$args | complete
    if $r.exit_code != 0 { error make {msg: $"podman ($args | first): ($r.stderr | str trim | lines | last 1 | str join '')"} }
}

# Try `probe` every second for `secs` seconds: whether it said true
def wait [secs: int, probe: closure]: nothing -> bool {
    for _ in 1..$secs {
        if (do $probe) { return true }
        sleep 1sec
    }
    false
}

# Whether another start is at work (this process is not one)
export def starting []: nothing -> bool { (^pgrep -f 'run\.nu.* penpot [s]tart' | complete).exit_code == 0 }

# Start the containers that do not run, wait until Penpot answers and open the relay to it
export def --env start [] {
    say-state starting
    try {
        let up = ^podman ps --format '{{.Names}}' | lines
        podman network create --ignore penpot
        for p in (parts) {
            let name = $"penpot-($p.name)"
            if $name not-in $up {
                # --rm and --replace: nothing but the volumes outlives a stop
                podman run --detach --rm --replace $"--name=($name)" --network=penpot $"--memory=($p.memory)" ...($p.env | items {|k, v| $"--env=($k)=($v)" }) ...$p.args $p.image
            }
            if $p.ready != [] and not (wait 90 { (^podman exec $name ...$p.ready | complete).exit_code == 0 }) {
                error make {msg: $"($name) does not answer; see: podman logs ($name)"}
            }
        }
        ports open-port (roles primary-name) $"($PORT)" host host --keep
        if not (wait ($env.NEOMOON_PENPOT_READY_S? | default $READY_S | into int) { answers }) {
            error make {msg: "Penpot does not answer; see: podman logs penpot-backend"}
        }
    } catch {|err|
        say-state failed $err.msg
        error make {msg: $err.msg}
    }
    say-state running
}

# Stop the containers and close the relay; the designs stay
export def stop [] {
    # The web server first, the database last
    podman stop --ignore ...(names | reverse)
    ports close $"($PORT)" host
    say-state stopped
}

# The containers and what podman says of each: [{name, status}]
export def show []: nothing -> table {
    let seen = ^podman ps --all --format "{{.Names}}\t{{.Status}}" | lines | split column "\t" name status
    names | each {|n| {name: $n, status: ($seen | where name == $n | get -o 0.status | default stopped)} }
}
