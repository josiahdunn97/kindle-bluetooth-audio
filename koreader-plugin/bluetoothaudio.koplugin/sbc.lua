-- LuaJIT FFI wrapper for BlueZ libsbc.
-- The caller MUST pass parameters obtained from AVDTP negotiation.
-- This module does not implement AVDTP, RTP, or controller transport.

local ffi = require("ffi")

ffi.cdef[[
typedef unsigned char uint8_t;
typedef struct {
    unsigned long flags;
    uint8_t frequency;
    uint8_t blocks;
    uint8_t subbands;
    uint8_t mode;
    uint8_t allocation;
    uint8_t bitpool;
    uint8_t endian;
} bta_sbc_config_prefix;

int sbc_init(void *sbc, unsigned long flags);
long sbc_encode(void *sbc, const void *input, unsigned long input_len,
                void *output, unsigned long output_len, long *written);
int sbc_get_codesize(void *sbc);
int sbc_get_frame_length(void *sbc);
void sbc_finish(void *sbc);
]]

local Encoder = {}
Encoder.__index = Encoder

local function library_path()
    local source = debug.getinfo(1, "S").source
    local path = source:sub(1, 1) == "@" and source:sub(2) or source
    local dir = path:match("^(.*)/[^/]+$")
    return (dir or ".") .. "/libsbc.so.1"
end

function Encoder.new(config, library)
    assert(type(config) == "table", "negotiated SBC config required")
    local required = { "frequency", "blocks", "subbands", "mode",
        "allocation", "bitpool" }
    for _, key in ipairs(required) do
        assert(type(config[key]) == "number", "missing negotiated SBC field: " .. key)
    end

    local self = setmetatable({}, Encoder)
    self.lib = ffi.load(library or library_path())
    self.state = ffi.new("uint8_t[1024]")
    assert(self.lib.sbc_init(self.state, 0) == 0, "sbc_init failed")

    local cfg = ffi.cast("bta_sbc_config_prefix *", self.state)
    cfg.frequency = config.frequency
    cfg.blocks = config.blocks
    cfg.subbands = config.subbands
    cfg.mode = config.mode
    cfg.allocation = config.allocation
    cfg.bitpool = config.bitpool
    cfg.endian = 0 -- PCM input is S16LE.

    self.codesize = tonumber(self.lib.sbc_get_codesize(self.state))
    self.frame_length = tonumber(self.lib.sbc_get_frame_length(self.state))
    assert(self.codesize > 0 and self.frame_length > 0, "invalid SBC configuration")
    self.closed = false
    return self
end

function Encoder:encode(pcm)
    assert(not self.closed, "SBC encoder is closed")
    assert(type(pcm) == "string", "PCM input must be a byte string")
    assert(#pcm == self.codesize,
        "expected " .. self.codesize .. " PCM bytes, got " .. #pcm)

    local input = ffi.new("uint8_t[?]", #pcm)
    ffi.copy(input, pcm, #pcm)
    local output = ffi.new("uint8_t[?]", self.frame_length + 32)
    local written = ffi.new("long[1]")
    local rc = self.lib.sbc_encode(self.state, input, #pcm,
        output, self.frame_length + 32, written)
    assert(rc >= 0 and written[0] > 0, "sbc_encode failed: " .. tonumber(rc))
    return ffi.string(output, tonumber(written[0]))
end

function Encoder:close()
    if not self.closed then
        self.lib.sbc_finish(self.state)
        self.closed = true
    end
end

return Encoder
