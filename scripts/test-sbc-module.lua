-- Run with KOReader LuaJIT:
-- luajit test-sbc-module.lua /path/to/libsbc.so.1
local plugin_dir = arg[0]:match("^(.*)/[^/]+$") or "."
package.path = plugin_dir .. "/../bluetoothaudio.koplugin/?.lua;" .. package.path

local Encoder = require("sbc")
local enc = Encoder.new({
    frequency = 0x02, -- 44.1 kHz, from negotiated SBC configuration
    blocks = 0x03,    -- 16 blocks
    subbands = 0x01,  -- 8 subbands
    mode = 0x03,      -- joint stereo
    allocation = 0x00,
    bitpool = 35,     -- test fixture only; production must use negotiated bitpool
}, arg[1])

local pcm = string.rep("\0", enc.codesize)
local frame = enc:encode(pcm)
assert(#frame > 0, "empty SBC frame")
print("PASS: reusable SBC module loaded")
print("PASS: PCM codesize = " .. enc.codesize)
print("PASS: SBC frame length = " .. #frame)
enc:close()
print("PASS: encoder closed cleanly")
