# Lingering of the user's systemd manager (loginctl). Without it logind ends every user unit, and the
# role containers with them, at the last logout. The host service turns it on itself at its start, so
# no host configuration has to. A user may do that for themselves on most systems, without root.

# $USER is not set in every environment a unit or a script gets
def me []: nothing -> string { ^id -un | str trim }

export def on []: nothing -> bool {
    try { (^loginctl show-user (me) --property=Linger --value | complete | get stdout | str trim) == yes } catch { false }
}

# Turn it on when it is off, and look again. Returns what to tell the user, or null when nothing changed.
export def ensure []: nothing -> any {
    if (on) { return null }
    let err = try { ^loginctl --no-ask-password enable-linger (me) | complete | get stderr | str trim } catch {|e| $e.msg }
    if (on) { return "lingering is on now: the containers keep running after the last logout" }
    $"lingering is off and could not be turned on(if $err == '' { '' } else { $" \(($err)\)" }): the containers stop at the last logout. Run: sudo loginctl enable-linger (me)"
}
