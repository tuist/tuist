# Prints one line per path under a mounted rootfs: mode, owner, size, content
# hash, hard-link group, symlink target and extended attributes. Used by
# imagebuild-parity.sh to compare two template builds; timestamps are left out.
import hashlib, os, stat, sys
root = sys.argv[1]
inodes = {}
for dirpath, dirs, files in os.walk(root):
    dirs.sort()
    for name in sorted(dirs + files) + ([''] if dirpath == root else []):
        p = os.path.join(dirpath, name) if name else dirpath
        rel = '/' + os.path.relpath(p, root) if name else '/'
        if rel == '/lost+found' or rel.startswith('/lost+found/'):
            continue
        st = os.lstat(p)
        kind = stat.S_IFMT(st.st_mode)
        line = [rel, oct(st.st_mode), str(st.st_uid), str(st.st_gid)]
        if stat.S_ISREG(kind):
            h = hashlib.sha256()
            with open(p, 'rb') as f:
                for chunk in iter(lambda: f.read(1 << 20), b''):
                    h.update(chunk)
            line += [str(st.st_size), h.hexdigest()]
            if st.st_nlink > 1:
                line.append('link=' + inodes.setdefault(st.st_ino, rel))
        elif stat.S_ISLNK(kind):
            line.append('-> ' + os.readlink(p))
        try:
            for x in sorted(os.listxattr(p, follow_symlinks=False)):
                line.append(x + '=' + os.getxattr(p, x, follow_symlinks=False).hex())
        except OSError:
            pass
        print('\t'.join(line))
