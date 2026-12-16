local ffi = require("ffi")

ffi.cdef[[
typedef unsigned int uint32_t;
const char *bta_probe_version(void);
uint32_t bta_probe_add(uint32_t a, uint32_t b);
]]

local path = assert(arg[1], "usage: luajit test-armv7-probe.lua /path/to/libbta_probe.so")
local lib = ffi.load(path)

local version = ffi.string(lib.bta_probe_version())
assert(version == "kindle-bta-probe/0.1 armv7-glibc", "unexpected probe version: " .. version)
assert(tonumber(lib.bta_probe_add(19, 23)) == 42, "native call returned wrong result")

print("PASS: LuaJIT FFI loaded native library")
print("PASS: version = " .. version)
print("PASS: native function returned 42")
