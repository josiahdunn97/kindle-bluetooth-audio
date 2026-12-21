-- Bluetooth Audio manager UI.
-- Native Bluetooth, SBC, and AVDTP code runs in a separate ARM process.

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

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
    return read_command("wget -qO- -T " .. tostring(timeout or 15) ..
        " '" .. API .. path .. "' 2>&1")
end

local function valid_address(address)
    return address and address:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$")
end

local api_request_id = 0

local function run_async(command, timeout, callback)
    api_request_id = api_request_id + 1
    local prefix = "/mnt/us/btaudio/run/koplugin-api-" .. tostring(api_request_id)
    local output_path = prefix .. ".out"
    local done_path = prefix .. ".done"
    local launch = "mkdir -p /mnt/us/btaudio/run && rm -f '" .. output_path ..
        "' '" .. done_path .. "' && (" .. command .. " > '" .. output_path ..
        "' 2>&1; rc=$?; echo $rc > '" .. done_path .. "') >/dev/null 2>&1 &"
    local launched = os.execute(launch)
    if not launched or (type(launched) == "number" and launched ~= 0) then
        callback("Could not launch Bluetooth control command.")
        return
    end

    local attempts = 0
    local finished = false
    local function poll()
        if finished then return end
        local done = io.open(done_path, "r")
        if done then
            local exit_status = tonumber(done:read("*a") or "")
            done:close()
            local output_file = io.open(output_path, "r")
            local output = output_file and output_file:read("*a") or "No response."
            if output_file then output_file:close() end
            os.remove(output_path)
            os.remove(done_path)
            finished = true
            if exit_status ~= 0 then
                output = output .. "\\nCommand failed (exit " ..
                    tostring(exit_status or "unknown") .. ")."
            end
            callback(output)
            return
        end
        attempts = attempts + 1
        if attempts > timeout + 15 then
            finished = true
            callback("Bluetooth control request timed out. The operation may " ..
                "still be running; check Bluetooth Audio: Status before retrying.")
            return
        end
        UIManager:scheduleIn(1, poll)
    end
    UIManager:scheduleIn(0.5, poll)
end

local function run_api_async(path, timeout, callback)
    run_async("wget -qO- -T " .. tostring(timeout) ..
        " '" .. API .. path .. "'", timeout, callback)
end

local function run_supervisor_async(action, timeout, callback)
    run_async("sh " .. SUPERVISOR .. " " .. action, timeout, callback)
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
                        self:_show(_("Bluetooth connection"), _("Connecting and negotiating A2DP…"))
                        run_api_async("/connect?addr=" .. address, 180, function(output)
                            self:_show(_("Bluetooth connection"), output)
                        end)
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
            self:_show(_("Bluetooth Takeover"), _("Starting the standalone Bluetooth engine…"))
            run_supervisor_async("start", 60, function(output)
                self:_show(_("Bluetooth Takeover"), output)
            end)
        end,
    }
    menu_items.bluetooth_audio_scan = {
        text = _("Bluetooth Audio: Scan Devices"),
        sorting_hint = "tools",
        callback = function()
            self:_show(_("Bluetooth Scan"), _("Scanning for nearby Classic Bluetooth devices…"))
            run_api_async("/scan", 25, function(output)
                self:_show(_("Classic Bluetooth Devices"), output)
            end)
        end,
    }
    menu_items.bluetooth_audio_connect = {
        text = _("Bluetooth Audio: Connect Device"),
        sorting_hint = "tools",
        callback = function()
            self:_connect_dialog()
        end,
    }
    menu_items.bluetooth_audio_reconnect = {
        text = _("Bluetooth Audio: Reconnect Last"),
        sorting_hint = "tools",
        callback = function()
            self:_show(_("Bluetooth Reconnect"), _("Reconnecting to the last paired device…"))
            run_api_async("/reconnect", 180, function(output)
                self:_show(_("Bluetooth Reconnect"), output)
            end)
        end,
    }
    menu_items.bluetooth_audio_disconnect = {
        text = _("Bluetooth Audio: Disconnect"),
        sorting_hint = "tools",
        callback = function()
            self:_show(_("Bluetooth Disconnect"), _("Disconnecting…"))
            run_api_async("/disconnect", 10, function(output)
                self:_show(_("Bluetooth Disconnect"), output)
            end)
        end,
    }
    menu_items.bluetooth_audio_restore = {
        text = _("Bluetooth Audio: Restore Kindle"),
        sorting_hint = "tools",
        callback = function()
            self:_show(_("Restore Kindle Bluetooth"), _("Stopping the engine and restoring Kindle services…"))
            run_supervisor_async("restore", 45, function(output)
                self:_show(_("Restore Kindle Bluetooth"), output)
            end)
        end,
    }
    menu_items.bluetooth_audio_recover = {
        text = _("Bluetooth Audio: Emergency Recovery"),
        sorting_hint = "tools",
        callback = function()
            self:_show(_("Bluetooth Emergency Recovery"), _("Restoring the original Bluetooth and audio routes…"))
            run_supervisor_async("recover", 30, function(output)
                self:_show(_("Bluetooth Emergency Recovery"), output)
            end)
        end,
    }
end

return BluetoothAudio
