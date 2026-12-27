"""Minimal VCD reader: load(path) -> {hierarchical name: (width, [(time_ps, value or None), ...])}."""
def load(path):
    sig, ids, scope, t = {}, {}, [], 0
    with open(path) as f:
        for line in f:
            w = line.split()
            if not w: continue
            c = line[0]
            if c == '#': t = int(line[1:])
            elif c in '01xz' and len(w) == 1:
                for n in ids.get(line[1:].strip(), ()): sig[n][1].append((t, int(c) if c in '01' else None))
            elif c == 'b':
                v = int(w[0][1:], 2) if not set(w[0][1:]) - {'0', '1'} else None
                for n in ids.get(w[1], ()): sig[n][1].append((t, v))
            elif w[0] == '$scope': scope.append(w[2])
            elif w[0] == '$upscope': scope.pop()
            elif w[0] == '$var':
                n = '.'.join(scope + [w[4]]); sig[n] = (int(w[2]), []); ids.setdefault(w[3], []).append(n)
    return sig
def at(changes, t):
    v = None
    for a, b in changes:
        if a > t: break
        v = b
    return v
