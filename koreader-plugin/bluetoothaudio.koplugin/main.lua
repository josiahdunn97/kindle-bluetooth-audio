local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local BluetoothAudio = WidgetContainer:extend{
    name = "bluetoothaudio",
}

-- This is an encoder-only engineering build. It deliberately does not take
-- ownership of /dev/stpbt, stop Amazon services, or replace GStreamer.
local function encoder_smoke_test()
    local Encoder = require("sbc")
    local encoder = Encoder.new({
        frequency = 0x02, -- 44.1 kHz test configuration
        blocks = 0x03,    -- 16 blocks
        subbands = 0x01,  -- 8 subbands
        mode = 0x03,      -- joint stereo
        allocation = 0x00,
        bitpool = 35,     -- test fixture only, NOT a production negotiation
    })

    local ok, result = pcall(function()
        local pcm = string.rep("\0", encoder.codesize)
        local frame = encoder:encode(pcm)
        assert(#frame > 0, "encoder returned an empty frame")
        return {
            codesize = encoder.codesize,
            frame_length = #frame,
        }
    end)
    encoder:close()
    if not ok then error(result) end
    return result
end

function BluetoothAudio:init()
    self.ui.menu:registerToMainMenu(self)
end

function BluetoothAudio:addToMainMenu(menu_items)
    menu_items.bluetooth_audio = {
        text = _("Bluetooth Audio (prototype)"),
        sorting_hint = "tools",
        callback = function()
            local ok, result = pcall(encoder_smoke_test)
            local encoder_status
            if ok then
                encoder_status = string.format(
                    "SBC encoder: PASS\nPCM frame: %d bytes\nEncoded SBC frame: %d bytes",
                    result.codesize, result.frame_length
                )
            else
                encoder_status = "SBC encoder: NOT AVAILABLE\n" .. tostring(result)
            end

            UIManager:show(InfoMessage:new{
                text = _(
                    "Bluetooth Audio engineering prototype\n\n" ..
                    encoder_status .. "\n\n" ..
                    "A2DP transport: NOT IMPLEMENTED\n" ..
                    "Device discovery/pairing: NOT IMPLEMENTED\n\n" ..
                    "No system services, Bluetooth controller, pairing data, " ..
                    "or GStreamer binaries were changed."
                ),
            })
        end,
    }
end

return BluetoothAudio
