-- Bluetooth Audio manager UI.
-- The Bluetooth protocol engine is a separate supervised executable. No FFI
-- or controller access is performed from KOReader's Lua process.

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local SUPERVISOR = "/mnt/us/koreader/plugins/bluetoothaudio.koplugin/bin/bta-supervisor.sh"

local BluetoothAudio = WidgetContainer:extend{
    name = "bluetoothaudio",
}

local function run_supervisor(action)
    local command = "sh " .. SUPERVISOR .. " " .. action .. " 2>&1"
    local pipe = io.popen(command)
    if not pipe then
        return "Could not launch Bluetooth supervisor."
    end

    local output = pipe:read("*a") or ""
    local ok, reason, code = pipe:close()
    if not ok then
        output = output .. string.format(
            "\nSupervisor exit: %s %s", tostring(reason), tostring(code)
        )
    end
    if output == "" then
        output = "Supervisor returned no output."
    end
    return output
end

function BluetoothAudio:init()
    self.ui.menu:registerToMainMenu(self)
end

function BluetoothAudio:_show_action(title, action)
    local output = run_supervisor(action)
    UIManager:show(InfoMessage:new{
        text = title .. "\n\n" .. output,
    })
end

function BluetoothAudio:addToMainMenu(menu_items)
    menu_items.bluetooth_audio_status = {
        text = _("Bluetooth Audio: Status"),
        sorting_hint = "tools",
        callback = function()
            self:_show_action(_("Bluetooth Audio Status"), "status")
        end,
    }
    menu_items.bluetooth_audio_enable = {
        text = _("Bluetooth Audio: Take Over"),
        sorting_hint = "tools",
        callback = function()
            self:_show_action(_("Bluetooth Takeover"), "start")
        end,
    }
    menu_items.bluetooth_audio_restore = {
        text = _("Bluetooth Audio: Restore Kindle"),
        sorting_hint = "tools",
        callback = function()
            self:_show_action(_("Restore Kindle Bluetooth"), "stop")
        end,
    }
    menu_items.bluetooth_audio_recover = {
        text = _("Bluetooth Audio: Emergency Recovery"),
        sorting_hint = "tools",
        callback = function()
            self:_show_action(_("Bluetooth Emergency Recovery"), "recover")
        end,
    }
end

return BluetoothAudio
