-- Host-side smoke test for the KOReader plugin entry point.
-- KOReader modules are stubbed so this checks plugin wiring, not device APIs.

local shown_message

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

_G._ = function(value) return value end

local Plugin = dofile("koreader-plugin/bluetoothaudio.koplugin/main.lua")
assert(type(Plugin) == "table", "plugin module did not return a table")
assert(type(Plugin.addToMainMenu) == "function", "missing addToMainMenu")

local menu = {}
Plugin:addToMainMenu(menu)
assert(type(menu.bluetooth_audio) == "table", "menu item was not registered")
assert(menu.bluetooth_audio.text == "Bluetooth Audio (safe mode)", "unexpected menu label")
assert(type(menu.bluetooth_audio.callback) == "function", "menu callback missing")

menu.bluetooth_audio.callback()
assert(type(shown_message) == "table", "menu callback did not show a message")
assert(type(shown_message.text) == "string", "status message has no text")
assert(shown_message.text:find("A2DP transport is not yet available", 1, true),
    "status message must clearly state A2DP is unavailable")
assert(shown_message.text:find("No audio is streamed", 1, true),
    "status message must clearly state no audio is streamed")

print("PASS: plugin loads, registers its Tools menu item, and displays safe-mode status")
