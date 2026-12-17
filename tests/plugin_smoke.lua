-- Host-side smoke test for the KOReader plugin entry point.
-- KOReader modules and supervisor I/O are stubbed to avoid device operations.

local shown_message
local executed_command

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
    return {
        new = function(_, args)
            return { text = args.text }
        end,
    }
end

package.preload["ui/uimanager"] = function()
    return {
        show = function(_, widget)
            shown_message = widget
        end,
    }
end

io.popen = function(command)
    executed_command = command
    return {
        read = function() return "mock supervisor output" end,
        close = function() return true end,
    }
end

_G._ = function(value) return value end

local Plugin = dofile("koreader-plugin/bluetoothaudio.koplugin/main.lua")
assert(type(Plugin) == "table", "plugin module did not return a table")
assert(type(Plugin.addToMainMenu) == "function", "missing addToMainMenu")

local menu = {}
Plugin:addToMainMenu(menu)
local expected = {
    bluetooth_audio_status = "status",
    bluetooth_audio_enable = "start",
    bluetooth_audio_restore = "stop",
    bluetooth_audio_recover = "recover",
}
for key, action in pairs(expected) do
    assert(type(menu[key]) == "table", "missing menu action: " .. key)
    assert(type(menu[key].callback) == "function", "missing callback: " .. key)
    menu[key].callback()
    assert(type(shown_message) == "table", "callback did not display status")
    assert(shown_message.text:find("mock supervisor output", 1, true),
        "callback did not show supervisor output")
    assert(executed_command:find(" " .. action .. " ", 1, true),
        "callback invoked wrong supervisor action: " .. action)
end

print("PASS: plugin exposes status, takeover, restore, and emergency recovery actions")
