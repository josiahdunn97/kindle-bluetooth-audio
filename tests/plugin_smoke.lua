-- Host-side smoke test for KOReader plugin entry point and controls.

local shown_message
local shown_dialog
local executed_commands = {}
local executed_shell_commands = {}
local scheduled = {}
local original_io_open = io.open
local original_os_remove = os.remove

package.preload["gettext"] = function()
    return function(value) return value end
end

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
        scheduleIn = function(_, _, callback)
            table.insert(scheduled, callback)
        end,
    }
end

io.popen = function(command)
    table.insert(executed_commands, command)
    return {
        read = function() return "mock supervisor output" end,
        close = function() return true end,
    }
end

io.open = function(path, mode)
    if path:find(".done", 1, true) then
        return {
            read = function() return "0" end,
            close = function() end,
        }
    end
    if path:find(".out", 1, true) then
        return {
            read = function() return "mock async response" end,
            close = function() end,
        }
    end
    return original_io_open(path, mode)
end

os.remove = function() end
os.execute = function(command)
    table.insert(executed_shell_commands, command)
    return true
end

local function run_scheduled()
    while #scheduled > 0 do
        local callback = table.remove(scheduled, 1)
        callback()
    end
end

_G._ = function(value) return value end

local Plugin = dofile("koreader-plugin/bluetoothaudio.koplugin/main.lua")
assert(type(Plugin) == "table", "plugin module did not return a table")
local menu = {}
Plugin:addToMainMenu(menu)

menu.bluetooth_audio_status.callback()
assert(shown_message.text:find("Engine API", 1, true), "status did not include engine API")

local async_actions = {
    { key = "bluetooth_audio_enable", action = "start" },
    { key = "bluetooth_audio_restore", action = "restore" },
    { key = "bluetooth_audio_recover", action = "recover" },
}
for _, item in ipairs(async_actions) do
    menu[item.key].callback()
    run_scheduled()
    assert(executed_shell_commands[#executed_shell_commands]:find(
        "bta-supervisor.sh " .. item.action, 1, true
    ), "wrong supervisor action: " .. item.action)
    assert(shown_message.text:find("mock async response", 1, true),
        "supervisor result not displayed")
end

menu.bluetooth_audio_scan.callback()
run_scheduled()
assert(executed_shell_commands[#executed_shell_commands]:find("/scan", 1, true),
    "scan did not invoke engine API")

menu.bluetooth_audio_reconnect.callback()
run_scheduled()
assert(executed_shell_commands[#executed_shell_commands]:find("/reconnect", 1, true),
    "reconnect did not invoke engine API")

menu.bluetooth_audio_disconnect.callback()
run_scheduled()
assert(executed_shell_commands[#executed_shell_commands]:find("/disconnect", 1, true),
    "disconnect did not invoke engine API")

assert(type(menu.bluetooth_audio_connect) == "table", "missing connect action")
menu.bluetooth_audio_connect.callback()
assert(shown_dialog and shown_dialog.args.buttons, "connect dialog not shown")
local connect_button = shown_dialog.args.buttons[1][2]
connect_button.callback()
run_scheduled()
assert(executed_shell_commands[#executed_shell_commands]:find(
    "/connect?addr=AA:BB:CC:DD:EE:FF", 1, true
), "connect dialog did not invoke engine API with validated address")

io.open = original_io_open
os.remove = original_os_remove

print("PASS: plugin exposes async takeover, scan, connect, disconnect, restore, and recovery")
