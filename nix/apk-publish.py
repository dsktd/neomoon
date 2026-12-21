# Publish the phone APK's build output from the host-only build directory into the gateway's
# directory under ~/claude, which every container can write (nix/neomoon.nix, unit neomoon-apk).
#   python3 -I apk-publish.py <root> <dir under root> <file>...
# Every component of <dir> is opened relative to the last with O_NOFOLLOW (a missing one is made),
# so a symlink a container planted anywhere on the way is refused, and each must be the user's own.
# Each file is written to a fresh temp name in that directory (O_CREAT|O_EXCL|O_NOFOLLOW, through
# the directory's descriptor) and renamed over its name, which replaces a symlink there instead of
# following it: nothing outside <root> is ever opened for writing. Files go in the order given.
import os
import sys

D = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


def opendir(root, rel):
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    for part in [p for p in rel.split("/") if p]:
        if part in (".", ".."):
            raise SystemExit(f"apk-publish: {rel}: no . or .. components")
        try:
            os.mkdir(part, 0o755, dir_fd=fd)
        except FileExistsError:
            pass
        try:
            nfd = os.open(part, D, dir_fd=fd)
        except OSError as e:
            raise SystemExit(f"apk-publish: {rel}: {part} is not a plain directory ({e.strerror}); refusing")
        os.close(fd)
        fd = nfd
        if os.fstat(fd).st_uid != os.getuid():
            raise SystemExit(f"apk-publish: {rel}: {part} is not the user's own; refusing")
    return fd


def publish(fd, src):
    name = os.path.basename(src)
    tmp = f".{name}.{os.getpid()}.{os.urandom(6).hex()}"
    out = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o644, dir_fd=fd)
    try:
        with open(src, "rb") as f, os.fdopen(out, "wb") as o:
            while chunk := f.read(1 << 20):
                o.write(chunk)
            o.flush()
            os.fsync(o.fileno())
        os.rename(tmp, name, src_dir_fd=fd, dst_dir_fd=fd)
    except BaseException:
        try:
            os.unlink(tmp, dir_fd=fd)
        except OSError:
            pass
        raise


def main(argv):
    if len(argv) < 4:
        raise SystemExit("usage: apk-publish.py <root> <dir under root> <file>...")
    fd = opendir(argv[1], argv[2])
    for src in argv[3:]:
        if os.path.isfile(src):
            publish(fd, src)


if __name__ == "__main__":
    main(sys.argv)
