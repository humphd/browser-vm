import hashlib, json, os, stat, subprocess, sys

root, out = sys.argv[1:]
files = os.path.join(out, "files")
os.makedirs(files)
total = 0


def entry(path, name):
    """[name, size, mtime, mode, uid, gid, contents], as v86's LoadRecursive reads it."""
    global total
    st = os.lstat(path)
    head = [name, st.st_size, 1, st.st_mode, 0, 0]
    if stat.S_ISLNK(st.st_mode):
        return head + [os.readlink(path)]
    if stat.S_ISDIR(st.st_mode):
        return head + [[entry(os.path.join(path, n), n) for n in sorted(os.listdir(path))]]
    total += st.st_size
    with open(path, "rb") as f:
        stored = hashlib.sha256(f.read()).hexdigest()[:16] + ".bin.zst"
    target = os.path.join(files, stored)
    if not os.path.exists(target):
        subprocess.run(["zstd", "-q", "--ultra", "-22", "-T1", path, "-o", target], check=True)
        os.chmod(target, 0o644)
    return head + [stored]


tree = [entry(os.path.join(root, n), n) for n in sorted(os.listdir(root))]
with open(os.path.join(out, "fs.json"), "w") as f:
    json.dump({"fsroot": tree, "version": 3, "size": total}, f, separators=(",", ":"))
