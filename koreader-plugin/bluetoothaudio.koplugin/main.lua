-- Bluetooth Audio manager UI.
-- Native Bluetooth, SBC, and AVDTP code runs in a separate ARM process.

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")

local SUPERVISOR = "/mnt/us/koreader/plugins/bluetoothaudio.koplugin/bin/bta-supervisor.sh"
local API = "http://127.0.0.1:8321"

local BluetoothAudio = WidgetContainer:extend{
    name = "bluetoothaudio",
}

local function read_command(command)
    local pipe = io.popen(command)
    if not pipe then
        return "Could not start command."
    end
    local output = pipe:read("*a") or ""
    local ok, reason, code = pipe:close()
    if not ok then
        output = output .. string.format(
            "\nCommand exit: %s %s", tostring(reason), tostring(code)
        )
    end
    if output == "" then
        output = "No response."
    end
    return output
end

local function run_supervisor(action)
    return read_command("sh " .. SUPERVISOR .. " " .. action .. " 2>&1")
end

local function run_api(path, timeout)
    return read_command("wget -qO- --timeout=" .. tostring(timeout or 15) ..
        " '" .. API .. path .. "' 2>&1")
end

local function valid_address(address)
    return address and address:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$")
end

function BluetoothAudio:init()
    self.ui.menu:registerToMainMenu(self)
end

function BluetoothAudio:_show(title, output)
    UIManager:show(InfoMessage:new{
        text = title .. "\n\n" .. output,
    })
end

function BluetoothAudio:_show_action(title, action)
    self:_show(title, run_supervisor(action))
end

function BluetoothAudio:_connect_dialog()
    local dialog
    dialog = InputDialog:new{
        title = _("Connect Bluetooth audio device"),
        input = "",
        input_hint = _("Device address, e.g. AA:BB:CC:DD:EE:FF"),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Connect"),
                    is_enter_default = true,
                    callback = function()
                        local address = dialog:getInputText()
                        if not valid_address(address) then
                            self:_show(_("Invalid Bluetooth address"),
                                _("Enter a six-byte Bluetooth address (XX:XX:XX:XX:XX:XX)."))
                            return
                        end
                        UIManager:close(dialog)
                        self:_show(_("Bluetooth connection"),
                            run_api("/connect?addr=" .. address, 90))
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function BluetoothAudio:addToMainMenu(menu_items)
    menu_items.bluetooth_audio_status = {
        text = _("Bluetooth Audio: Status"),
        sorting_hint = "tools",
        callback = function()
            local supervisor = run_supervisor("status")
            local engine = run_api("/status", 3)
            self:_show(_("Bluetooth Audio Status"),
                supervisor .. "\n\nEngine API:\n" .. engine)
        end,
    }
    menu_items.bluetooth_audio_enable = {
        text = _("Bluetooth Audio: Take Over"),
        sorting_hint = "tools",
        callback = function()
            self:_show_action(_("Bluetooth Takeover"), "start")
        end,
    }
    menu_items.bluetooth_audio_scan = {
        text = _("Bluetooth Audio: Scan Devices"),
        sorting_hint = "tools",
        callback = function()
            self:_show(_("Classic Bluetooth Devices"), run_api("/scan", 25))
        end,
    }
    menu_items.bluetooth_audio_connect = {
        text = _("Bluetooth Audio: Connect Device"),
        sorting_hint = "tools",
        callback = function()
            self:_connect_dialog()
        end,
    }
    menu_items.bluetooth_audio_disconnect = {
        text = _("Bluetooth Audio: Disconnect"),
        sorting_hint = "tools",
        callback = function()
            self:_show(_("Bluetooth Disconnect"), run_api("/disconnect", 10))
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
