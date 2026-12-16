local ffi = require("ffi")

ffi.cdef[[
typedef unsigned char uint8_t;
typedef long ssize_t;
typedef unsigned long size_t;

typedef struct {
    unsigned long flags;
    uint8_t frequency;
    uint8_t blocks;
    uint8_t subbands;
    uint8_t mode;
    uint8_t allocation;
    uint8_t bitpool;
    uint8_t endian;
} sbc_config_prefix;

int sbc_init(void *sbc, unsigned long flags);
ssize_t sbc_encode(void *sbc, const void *input, size_t input_len,
                   void *output, size_t output_len, ssize_t *written);
void sbc_finish(void *sbc);
]]

local path = assert(arg[1], "usage: luajit test-libsbc.lua /path/to/libsbc.so.1")
local lib = ffi.load(path)
local state = ffi.new("uint8_t[1024]")
assert(lib.sbc_init(state, 0) == 0, "sbc_init failed")

local cfg = ffi.cast("sbc_config_prefix *", state)
cfg.frequency = 0x02  -- 44.1 kHz
cfg.blocks = 0x03     -- 16 blocks
cfg.subbands = 0x01   -- 8 subbands
cfg.mode = 0x03       -- joint stereo
cfg.allocation = 0x00 -- loudness
cfg.bitpool = 35
cfg.endian = 0

local pcm = ffi.new("uint8_t[512]") -- one 16x8 joint-stereo PCM block
local encoded = ffi.new("uint8_t[256]")
local written = ffi.new("ssize_t[1]")
local rc = lib.sbc_encode(state, pcm, 512, encoded, 256, written)
lib.sbc_finish(state)
assert(rc > 0 and written[0] > 0, "SBC frame encoding failed")
print("PASS: libsbc loaded")
print("PASS: encoded one SBC frame (" .. tonumber(written[0]) .. " bytes)")
