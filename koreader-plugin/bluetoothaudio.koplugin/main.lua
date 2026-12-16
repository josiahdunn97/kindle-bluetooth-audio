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
        text = _("Bluetooth Audio (experimental)"),
        sorting_hint = "tools",
        callback = function()
            UIManager:show(InfoMessage:new{
                text = _(
                    "Bluetooth Audio is installed as an experimental plugin shell, " ..
                    "but the A2DP transport and safe system integration are not yet " ..
                    "available. No system audio services or binaries have been changed."
                ),
            })
        end,
    }
end

return BluetoothAudio
