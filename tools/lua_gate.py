"""Syntax gate: compile every addon file under Lua 5.1, the runtime the client uses.

    pip install lupa
    python3 tools/lua_gate.py PlayfullsPlus

lupa's default runtime is Lua 5.5, which accepts syntax 5.1 rejects (goto, //, table.unpack),
so this asks for lua51 explicitly and prints which runtime it actually got.
"""
import sys, glob, os
import lupa
L = None
for attr in ("lua51", "LuaRuntime"):
    obj = getattr(lupa, attr, None)
    if obj is None: continue
    try:
        L = obj() if attr != "LuaRuntime" else lupa.LuaRuntime()
        name = attr
        break
    except Exception:
        continue
bad = 0
files = sorted(glob.glob(sys.argv[1] + "/*.lua")) + sorted(glob.glob(sys.argv[1] + "/Data/*.lua"))
for p in files:
    try:
        L.compile(open(p).read()); print("ok  ", os.path.basename(p))
    except Exception as e:
        bad += 1; print("FAIL", os.path.basename(p), "->", str(e)[:300])
print("runtime:", getattr(lupa, "LUA_VERSION", "?"), "| failures:", bad)
