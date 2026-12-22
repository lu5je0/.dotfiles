# /// script
# requires-python = ">=3.10"
# dependencies = ["z3-solver==5.5.0"]
# ///
"""Inductive safety obligations for fs-edit. Run with uv run fs_edit_proof.py.

The statements are about a model, not an encoding of the Lua interpreter.
See fs_edit_proof.md for the induction, assumptions and implementation checks.
"""

import itertools
import json
import os
from pathlib import Path as FilePath
import subprocess
import tempfile

import z3 as z


def check(name, assumptions, goal):
    """Reject a vacuous antecedent, a countermodel or an inconclusive solver."""
    solver = z.Solver()
    solver.set(timeout=10000)
    solver.add(*assumptions)
    if solver.check() != z.sat:
        raise AssertionError(f"{name}: inconsistent or unknown assumptions")
    solver.add(z.Not(goal))
    result = solver.check()
    if result != z.unsat:
        detail = solver.model() if result == z.sat else solver.reason_unknown()
        raise AssertionError(f"{name}: {result}\n{detail}")
    print("PROVED", name)


# Pick any one disk ID. An array cell is membership for that ID in one
# immutable fold version, including nested hidden items. A push stores the
# current membership. Undo/redo select an earlier version by its header.
versions = z.Array("versions", z.IntSort(), z.BoolSort())
old, fresh = z.Ints("old fresh")
shown, hidden = z.Bools("shown hidden")
snapshot = z.Store(versions, fresh, z.Or(shown, hidden))
check("fold / restore membership", [], snapshot[fresh] == z.Or(shown, hidden))
check("later folds preserve every undo target", [old < fresh],
      snapshot[old] == versions[old])

# One hidden owner, or exactly one of n visible occurrences for a known ID.
n, owner, i, j = z.Ints("n owner i j")
valid = [n > 0, owner >= 0, owner < n]


def claims(index):
    return z.And(z.Not(hidden), index == owner)


check("single claim even with repeated rows", valid + [i != j],
      z.And(z.Or(hidden, claims(owner)), z.Not(z.And(claims(i), claims(j))),
            z.Implies(hidden, z.Not(claims(i)))))
tracked, parent_live, root_child, retained = z.Bools("tracked parent_live root_child retained")
live = z.Or(hidden, n > 0, retained)
deleted = z.And(tracked, z.Not(live), z.Or(root_child, parent_live))
check("only absent tracked identities get a direct delete", [n >= 0],
      z.Implies(z.Or(hidden, n > 0, retained, z.Not(tracked)), z.Not(deleted)))

# A saved row carries its own unique ID into the next snapshot. Every
# other ID comes from the increasing counter, including new fold versions.
old_id, new_id = z.Ints("old_id new_id")
survives = z.Bool("survives")
assigned = z.If(survives, old_id, new_id)
check("snapshot rebuild separates new entries from old register IDs",
      [old < fresh, old_id < fresh, new_id >= fresh],
      (assigned == old) == z.And(survives, old_id == old))

# Kahn queue: fix any edge u -> v while v is pending. The indegree is
# this edge's contribution plus all other pending incoming edges. Removing
# u or any other vertex preserves this decomposition. Thus v cannot be
# emitted before u. The proof of payload safety below works for *any*
# accepted ordering, even if an edge was omitted from the graph.
pending, pop_u, pop_other = z.Bools("pending pop_u pop_other")
others, degree = z.Ints("others degree")
accounted = [others >= 0, degree == others + z.If(pending, 1, 0)]
check("a queued vertex has no pending predecessor", accounted + [degree == 0],
      z.Not(pending))
remaining = degree - z.If(z.Or(pop_u, pop_other), 1, 0)
rest_edges = others - z.If(pop_other, 1, 0)
check("removing a vertex preserves indegree accounting",
      accounted + [z.Implies(pop_u, pending), z.Implies(pop_other, others > 0),
                   z.Not(z.And(pop_u, pop_other))],
      z.And(rest_edges >= 0, remaining == rest_edges + z.If(z.And(pending, z.Not(pop_u)), 1, 0)))

# Absolute canonical paths are sequences of components. A component is an
# uninterpreted integer. No fixed bound on names, depth, or number of files.
Path = z.SeqSort(z.IntSort())
p, q, src, dst, tail = z.Consts("p q src dst tail", Path)
prefix = z.PrefixOf
cat = z.Concat


def carry(path, old, new):
    rest = z.SubSeq(path, z.Length(old), z.Length(path) - z.Length(old))
    return cat(new, rest)


check("rebasing an arbitrary descendant keeps its suffix", [],
      carry(cat(dst, tail), dst, src) == cat(src, tail))
check("ancestors of one path are comparable", [prefix(p, q), prefix(src, q)],
      z.Or(prefix(p, src), prefix(src, p)))
check("prefix lookup has a unique inverse", [prefix(dst, p)],
      carry(carry(p, dst, src), src, dst) == p)

# Disk contents are origin tokens (>0), a directory (-1), a new file (-2)
# or absence (0). The two maps are the forward filesystem and the result of
# all backwards queries for a prefix of the plan (induction hypothesis).
EMPTY, DIR, NEW = 0, -1, -2
fs, trace = (z.Array(k, Path, z.IntSort()) for k in ("fs", "trace"))
op = z.Int("op")
MOVE, COPY, DELETE, MKDIR, CREATE = range(5)
transfer = z.Or(op == MOVE, op == COPY)
consume = z.Or(op == MOVE, op == DELETE)
writes = op != DELETE
well_formed = [
    op >= MOVE, op <= CREATE,
    z.Implies(transfer, z.And(z.Not(prefix(src, dst)), z.Not(prefix(dst, src)))),
    z.Implies(z.Or(transfer, consume), fs[src] != EMPTY),
]


def forward(path):
    # Remove consumed entries, install the payload of the source subtree,
    # then handle the two single-path operations.
    remaining = z.If(z.And(consume, prefix(src, path)), EMPTY, fs[path])
    moved = z.If(z.And(transfer, prefix(dst, path)), fs[carry(path, dst, src)], remaining)
    return z.If(z.And(op == MKDIR, path == dst), DIR,
                z.If(z.And(op == CREATE, path == dst), NEW, moved))


def lookup(path):
    # safety.before in stat mode, expressed independently as a read query.
    return z.If(z.And(op == CREATE, path == dst), NEW,
                z.If(z.And(op == MKDIR, path == dst), DIR,
                     z.If(z.And(transfer, prefix(dst, path)),
                          trace[carry(path, dst, src)],
                          z.If(z.And(consume, prefix(src, path)), EMPTY, trace[path]))))


# Empty plan: lookup reads the disk directly. For any longer prefix, use
# the hypothesis at whichever path the last action selects.
check("lookup agrees with forward execution after one more step",
      well_formed + [trace == fs], lookup(p) == forward(p))

# A vacant parent cannot have an occupied descendant in a directory tree.
def tree_at(path):
    return z.Implies(z.And(prefix(dst, path), fs[path] != EMPTY), fs[dst] != EMPTY)


admitted = z.Or(z.Not(writes), trace[dst] == EMPTY, z.And(op == MKDIR, trace[dst] == DIR))
safe = well_formed + [trace == fs, admitted]
check("no occupied file changes without explicit consumption",
      safe + [tree_at(p), fs[p] != EMPTY, z.Not(z.And(consume, prefix(src, p)))],
      forward(p) == fs[p])
check("moving or copying preserves each source payload at its new path",
      safe + [transfer, prefix(src, p)], forward(carry(p, src, dst)) == fs[p])

# An accepted final query specifies a backwards chain of locations. q is
# the desired root after the last step. For an opaque directory its suffix
# can be arbitrarily deep.
opaque = z.Bool("opaque")

# Branch 1: q arrives under dst. Write q as dst ++ p. The induction
# hypothesis at src ++ p covers exactly the same suffix, including empty.
check("every affected output can be decomposed at the destination",
      [prefix(dst, q)], cat(dst, z.SubSeq(q, z.Length(dst), z.Length(q) - z.Length(dst))) == q)
check("transfer step preserves any required suffix",
      safe + [transfer],
      forward(cat(dst, p, tail)) == fs[cat(src, p, tail)])

# Branch 2: q stays in place. Strengthen the invariant for each initially
# present suffix: both its token AND its identity query survive. An existing
# directory is unchanged by mkdir -p, so identity queries ignore mkdir.
check("an occupied stationary entry keeps its identity query",
      safe + [tree_at(p), fs[p] != EMPTY, z.Not(z.And(consume, prefix(src, p)))],
      z.And(z.Not(z.And(op == CREATE, p == dst)),
            z.Not(z.And(transfer, prefix(dst, p)))))

# A consumption covering q would fail the root query. Any other consumption
# of q ++ tail must be strictly below q, so we need opaque protection.
target = cat(q, tail)
check("a consuming ancestor below the root requires an opaque query",
      [prefix(src, target), z.Not(prefix(src, q)), z.Or(opaque, z.Length(tail) == 0)],
      z.And(opaque, prefix(q, src), q != src))

# For src = q ++ p and tail = p ++ rest, the prefix p of an originally
# present suffix is itself present. The induction hypothesis therefore
# fixes the identity query of src just before this action. An inserted
# branch can be consumed only if it contains no protected original suffix.
base, rest = z.Consts("base rest", Path)
original = z.Array("original", Path, z.IntSort())
identity = z.Array("identity", Path, Path)
check("a consumed descendant selects a prefix of the protected suffix",
      [cat(q, p, rest) == target], cat(p, rest) == tail)
old_parent = cat(base, p)
old_leaf = cat(old_parent, rest)
ancestor_exists = z.Implies(original[old_leaf] != EMPTY, original[old_parent] != EMPTY)
prior_identity = z.Implies(original[old_parent] != EMPTY, identity[cat(q, p)] == old_parent)
accepted_child = identity[cat(q, p)] != old_parent
check("permitted child edit cannot consume any original suffix",
      [ancestor_exists, prior_identity, accepted_child], original[old_leaf] == EMPTY)

# Atomic publication under interference at the destination. The external
# writer may appear even after a successful check. With ordinary rename
# that interleaving is a counterexample, with exclusive rename it is safe.
snapshot, current, incoming = z.Ints("snapshot current incoming")
race = [snapshot == EMPTY, current > 0, incoming > 0, incoming != current]
published = z.If(current == EMPTY, incoming, current)
check("exclusive publication protects a late arrival", race, published == current)
# Also ask for an actual countermodel if a checked name can be replaced.
counter = z.Solver()
counter.add(snapshot == EMPTY, current > 0, incoming > 0)
ordinary = z.If(snapshot == EMPTY, incoming, current)
counter.add(ordinary != current)
if counter.check() != z.sat:
    raise AssertionError("expected a check-then-rename counterexample")
print("COUNTEREXAMPLE check-then-rename", counter.model())

# A pathname deletion cannot distinguish two files if a different writer
# swaps the entry between the last observation and the unlink operation.
counter = z.Solver()
counter.add(snapshot > 0, current > 0, current != snapshot)
deleted_token = z.If(snapshot != EMPTY, current, EMPTY)
counter.add(deleted_token != snapshot)
if counter.check() != z.sat:
    raise AssertionError("expected a source replacement counterexample")
print("COUNTEREXAMPLE concurrent source replacement", counter.model())

# Undo one step before irreversible cleanup. Deletion is represented by
# a move into an exclusive staging name. The undo of mkdir on an existing
# directory is a no-op. The journal assumes no external interference.
after = z.Array("after", Path, z.IntSort())
reverse = z.If(z.And(op == MOVE, prefix(src, p)), after[carry(p, src, dst)],
               z.If(z.And(writes, prefix(dst, p), fs[dst] == EMPTY), EMPTY, after[p]))
check("undo move, staged delete, copy or creation restores the prior tree",
      safe + [op != DELETE, tree_at(p), after[p] == forward(p),
              after[carry(p, src, dst)] == forward(carry(p, src, dst))],
      reverse == fs[p])


def compare_lua():
    """Check actual Lua results against the symbolic lookup, for arbitrary initial tokens."""
    paths = ["/a", "/a/x", "/a/x/y", "/ab", "/b", "/b/x", "/b/x/y", "/b/y"]
    kinds = {"move": MOVE, "copy": COPY, "delete": DELETE, "mkdir": MKDIR, "create": CREATE}
    plans = [[]]
    for path in paths:
        plans.extend([[{"name": "delete", "src": path}],
                      [{"name": "create", "dst": path}],
                      [{"name": "create", "dst": path + "/"}]])
        for other in paths:
            if not (path + "/").startswith(other + "/") and not (other + "/").startswith(path + "/"):
                for name in ("move", "copy"):
                    plans.append([{"name": name, "src": path, "dst": other}])
    for first, second in itertools.product(("move", "copy"), repeat=2):
        plans.append([{"name": first, "src": "/a", "dst": "/b"},
                      {"name": second, "src": "/b/x", "dst": "/ab"}])
    deletions = []
    for name, target, tracked in itertools.product(("move", "copy"), paths, paths):
        deletions.append({"plan": [{"name": name, "src": "/a", "dst": "/b"},
                                   {"name": "delete", "src": target}], "tracked": tracked})
    fields = ["dev", "ino", "type", "birthtime"]
    stats = [dict(zip(fields, values)) for values in itertools.product((1, 2), (1, 2),
                                                                     ("file", "link"), (1, 2))]
    identities = list(itertools.product(stats, repeat=2))
    cases = dict(paths=paths, plans=plans, deletions=deletions, identities=identities)
    with tempfile.TemporaryDirectory() as tmp:
        result = subprocess.run(
            ["nvim", "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l",
             str(FilePath(__file__).with_suffix(".lua"))],
            input=json.dumps(cases), text=True, stdout=subprocess.PIPE, check=True,
            env=dict(os.environ, NVIM_LOG_FILE=os.path.join(tmp, "nvim.log")), timeout=30)
    actual = json.loads(result.stdout)

    def components(path):
        seq = z.Empty(Path)
        for part in path.strip("/").split("/"):
            seq = z.Concat(seq, z.Unit(z.IntVal(int.from_bytes(part.encode(), "big"))))
        return z.simplify(seq)

    def expression(plan, path, initial):
        value = lookup(p)
        # Substitute the last operation first, then supply the previous
        # lookup at exactly the path selected by the simplified expression.
        query = components(path)
        for action in reversed(plan):
            name = action["name"]
            if action.get("dst", "").endswith("/"):
                name = "mkdir"
            step = z.simplify(z.substitute(value, (p, query), (op, z.IntVal(kinds[name])),
                                          (src, components(action.get("src", "/a"))),
                                          (dst, components(action.get("dst", "/b")))))
            if not z.is_select(step):
                return step
            query = step.arg(1)
        return initial(query)

    obligations = []
    tokens = {"absent": EMPTY, "directory": DIR, "file": NEW}
    for plan, row in zip(plans, actual["lookup"], strict=True):
        for path, output in zip(paths, row, strict=True):
            observed = tokens[output] if output in tokens else fs[components(output)]
            obligations.append(expression(plan, path, lambda q: fs[q]) == observed)
    for case, accepted in zip(deletions, actual["deletions"], strict=True):
        first, deletion = case["plan"]
        origin_tracked = expression([first], deletion["src"],
                                    lambda q: z.If(q == components(case["tracked"]), 1, 0))
        obligations.append((origin_tracked == 1) == accepted)
    for (a, b), match in zip(identities, actual["identities"], strict=True):
        obligations.append(z.BoolVal(a == b) == match)
    for index, obligation in enumerate(obligations):
        if z.is_false(z.simplify(obligation)):
            raise AssertionError(f"Lua mismatch at obligation {index}")
    check(f"Lua lookup, deletion and snapshot agreement ({len(obligations)} cases)",
          [], z.And(*obligations))


compare_lua()
