# python3 bpf.py <libseccomp.so.2> <seccomp.json> <out> [plain]: the containers' filter as the program
# that `bwrap --seccomp` takes, for a process without any capability. MORE is refused besides.
import ctypes, json, os, sys

MORE = ["keyctl", "add_key", "request_key", "bpf", "perf_event_open", "userfaultfd"]
# Allowed: Nix's build sandbox names its own host and enters its own root; the kernel asks for the capability in the
# caller's own namespace, so neither reaches further
OWN = ["sethostname", "setdomainname", "chroot"]
# `plain`: a container's filter refuses to name the host, so there it does nothing and says it did
NAMED = 0x00050000 if sys.argv[4:] == ["plain"] else 0x7FFF0000
lib = ctypes.CDLL(sys.argv[1])
lib.seccomp_init.restype = ctypes.c_void_p


class Arg(ctypes.Structure):
    _fields_ = [("arg", ctypes.c_uint), ("op", ctypes.c_int), ("a", ctypes.c_uint64), ("b", ctypes.c_uint64)]


OPS = {"SCMP_CMP_NE": 1, "SCMP_CMP_LT": 2, "SCMP_CMP_LE": 3, "SCMP_CMP_EQ": 4, "SCMP_CMP_GE": 5, "SCMP_CMP_GT": 6, "SCMP_CMP_MASKED_EQ": 7}
with open(sys.argv[2]) as f:
    rules = json.load(f)


def action(name, errno):
    return 0x7FFF0000 if name == "SCMP_ACT_ALLOW" else 0x00050000 | (1 if errno is None else int(errno))


def check(r, what):
    if r:
        sys.exit("libseccomp: %s: %s" % (what, os.strerror(-r)))


def add(act, name, args=()):
    nr = lib.seccomp_syscall_resolve_name(name.encode())
    check(lib.seccomp_rule_add_array(ctx, ctypes.c_uint32(act), nr, len(args), (Arg * len(args))(*args)), name)


default = action(rules["defaultAction"], rules.get("defaultErrnoRet"))
ctx = ctypes.c_void_p(lib.seccomp_init(ctypes.c_uint32(default)))
for rule in rules["syscalls"]:
    inc, exc = rule.get("includes") or {}, rule.get("excludes") or {}
    # no capability is held: a rule for holders of one is not for us, one for all but the holders is
    if inc.get("caps") or (inc.get("arches") and not {"amd64", "x86_64"} & set(inc["arches"])) or {"amd64", "x86_64"} & set(exc.get("arches") or []):
        continue
    act = action(rule["action"], rule.get("errnoRet"))
    args = [Arg(a["index"], OPS[a["op"]], a["value"], a.get("valueTwo", 0)) for a in rule.get("args") or []]
    for name in rule["names"]:
        # libseccomp keeps the first rule of a call, so not twice
        if lib.seccomp_syscall_resolve_name(name.encode()) >= 0 and name not in MORE + OWN and act != default:
            add(act, name, args)
for name in OWN:
    add(0x7FFF0000 if name == "chroot" else NAMED, name)
for name in MORE:
    add(action("", None), name)
with open(sys.argv[3], "wb") as f:
    check(lib.seccomp_export_bpf(ctx, f.fileno()), "export")
