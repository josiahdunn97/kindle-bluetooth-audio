-- Host-side smoke test for KOReader plugin entry point and controls.

local shown_message
local shown_dialog
local executed_commands = {}

package.preload["ui/widget/container/widgetcontainer"] = function()
    local WidgetContainer = {}
    function WidgetContainer:extend(definition)
        definition = definition or {}
        definition.__index = definition
        return setmetatable(definition, { __index = self })
    end
    return WidgetContainer
end

package.preload["ui/widget/infomessage"] = function()
    return { new = function(_, args) return { text = args.text } end }
end

package.preload["ui/widget/inputdialog"] = function()
    return {
        new = function(_, args)
            shown_dialog = {
                args = args,
                getInputText = function() return "AA:BB:CC:DD:EE:FF" end,
                onShowKeyboard = function() end,
            }
            return shown_dialog
        end,
    }
end

package.preload["ui/uimanager"] = function()
    return {
        show = function(_, widget)
            if widget and widget.args then shown_dialog = widget else shown_message = widget end
        end,
        close = function() end,
    }
end

io.popen = function(command)
    table.insert(executed_commands, command)
    return {
        read = function() return "mock response" end,
        close = function() return true end,
    }
end

_G._ = function(value) return value end

local Plugin = dofile("koreader-plugin/bluetoothaudio.koplugin/main.lua")
assert(type(Plugin) == "table", "plugin module did not return a table")
local menu = {}
Plugin:addToMainMenu(menu)

local expected = {
    bluetooth_audio_status = "status",
    bluetooth_audio_enable = "start",
    bluetooth_audio_scan = "/scan",
    bluetooth_audio_disconnect = "/disconnect",
    bluetooth_audio_restore = "stop",
    bluetooth_audio_recover = "recover",
}
for key, action in pairs(expected) do
    assert(type(menu[key]) == "table", "missing menu action: " .. key)
    menu[key].callback()
    assert(shown_message and shown_message.text, "callback did not display output: " .. key)
    assert(executed_commands[#executed_commands]:find(action, 1, true),
        "callback invoked wrong action: " .. action)
end

assert(type(menu.bluetooth_audio_connect) == "table", "missing connect action")
menu.bluetooth_audio_connect.callback()
assert(shown_dialog and shown_dialog.args.buttons, "connect dialog not shown")
local connect_button = shown_dialog.args.buttons[1][2]
connect_button.callback()
assert(executed_commands[#executed_commands]:find("/connect?addr=AA:BB:CC:DD:EE:FF", 1, true),
    "connect dialog did not invoke engine API with validated address")

print("PASS: plugin exposes takeover, scan, connect, disconnect, restore, and recovery controls")
