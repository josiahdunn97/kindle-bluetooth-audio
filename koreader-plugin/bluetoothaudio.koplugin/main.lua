-- Safe KOReader plugin shell.
-- No FFI/native library is loaded in KOReader's process. The previous
-- prototype loaded libsbc through LuaJIT FFI and was reported to crash KOReader.
-- Keep native code out of the reader process until independently validated.

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local BluetoothAudio = WidgetContainer:extend{
    name = "bluetoothaudio",
}

function BluetoothAudio:init()
    self.ui.menu:registerToMainMenu(self)
end

function BluetoothAudio:addToMainMenu(menu_items)
    menu_items.bluetooth_audio = {
        text = _("Bluetooth Audio (safe mode)"),
        sorting_hint = "tools",
        callback = function()
            UIManager:show(InfoMessage:new{
                text = _(
                    "Bluetooth Audio — safe mode\n\n" ..
                    "Native SBC loading is disabled because the previous " ..
                    "prototype caused KOReader to crash. This version does " ..
                    "not load FFI or native libraries, open the Bluetooth " ..
                    "controller, or change system audio services.\n\n" ..
                    "A2DP transport is not yet available. No audio is streamed."
                ),
            })
        end,
    }
end

return BluetoothAudio
