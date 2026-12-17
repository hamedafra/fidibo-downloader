--[[--
Signing in.

Two fields, one request — `identity/api/v1/auth/login/password` with
`{username, password}`, the password **as typed** (Fidibo hashes nothing on
the client; the Dart copies both strings straight into the body).  The username
is built by `Api.normalizePhone`: `98-` plus the ten national digits, whatever
shape it is typed in.

**No prepare.**  `identity/login/prepare` is the send-the-OTP-SMS step — the
app calls it because it offers OTP login; the password path skips it, and so
does this.  Calling it from here would just text the user a code nobody asked
for.

**The device uuid.**  The request carries `Device-Uuid`, and the server only
accepts one it has a device row for: `Api.login` registers this install's
random serial through `POST identity/device` first (idempotent — same serial,
same uuid) and retries once on «uuid دستگاه پیدا نشد».  A login on a known
uuid **invalidates the session that uuid had** — verified live.  That is fine
here: the device row is this install's own, and the token that comes back is
the one this plugin keeps.

The credentials stay in plaintext in `config.lua` on purpose: a 7-day token
expires, and re-typing the password every week is how a store plugin dies.

@module fidibo.part.login
]]

local MultiInputDialog = require("ui/widget/multiinputdialog")
local UIManager = require("ui/uimanager")

local Config = require("fidibo.config")
local Api = require("fidibo.api")
local Async = require("fidibo.async")
local UI = require("fidibo.ui")
local logger = require("fidibo.log")

local M = {}

--- The login dialog.  Called through `plugin:loginDialog(on_done)`.
--@param on_done function(phone, password) when the user submits
function M.dialog(plugin, on_done)
    local contact = Config.get("contact") or ""
    local dialog

    dialog = MultiInputDialog:new{
        title = "ورود به فیدیبو",
        fields = {
            {
                description = "شماره‌ی موبایل",
                text = contact,
                hint = "09123456789",
                allow_newline = false,
            },
            {
                description = "رمز عبور",
                text = "",
                hint = "••••••••",
                text_type = "password",
                allow_newline = false,
            },
        },
        buttons = {
            {
                {
                    text = "بی‌خیال",
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = "ورود",
                    is_enter_default = true,
                    callback = function()
                        local c, p = unpack(dialog:getFields())
                        c = (c or ""):gsub("^%s+", ""):gsub("%s+$", "")
                        p = p or ""
                        if c == "" or p == "" then
                            UI.info("هر دو خانه را پر کنید.")
                            return
                        end
                        UIManager:close(dialog)
                        on_done(c, p)
                    end,
                },
            },
        },
        input_face = require("ui/font"):getFace("smallinfofont"),
        width = math.floor(require("device").screen:getWidth() * 0.9),
        height = math.floor(require("device").screen:getHeight() * 0.35),
    }

    -- Both fields are deliberately left-to-right: a phone number and a run of
    -- dots read fine that way, and KOReader shapes the Persian *descriptions*
    -- above them on its own.  `allow_newline = false` is what makes Enter
    -- submit (multiinputdialog.lua:159 → inputdialog.lua:354).

    UIManager:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

--- Sign in, then hand the session back.
--@param on_success function(info)|nil
--@param on_fail function(err)|nil
function M.login(plugin, phone, password, on_success, on_fail)
    -- Before the network gate: the credentials are known-good the moment they
    -- are typed, so they are saved whether or not this attempt goes anywhere.
    Config.setCredentials(phone, password)

    plugin:whenOnline(function()
        M.attempt(plugin, phone, password, on_success, on_fail)
    end)
end

--- The request.  Never gates: `whenOnline` has already run.
function M.attempt(plugin, phone, password, on_success, on_fail)
    Async.cancellable(function()
        local info, err = Api.login(phone, password, 40)
        if not info then return { error = err } end
        return info
    end, function(info)
        Config.setSession(info.token, info.refresh_token, info.account_id)
        logger.dbg("login: ok, account", tostring(info.account_id))
        UI.info("وارد شدید.", 2)
        if on_success then on_success(info) end
    end, function(err)
        logger.err("login:", tostring(err))
        UI.err("ورود ناموفق: " .. tostring(err))
        if on_fail then on_fail(err) end
    end, nil, "در حال ورود…")
end

--- Sign out.  The phone stays prefilled for next login; both the session and
--- saved password are cleared so `onNeedLogin` does not silently sign back in.
--- The device uuid does **not** go — it is this install's identity.
function M.logout()
    Config.set("password", nil)
    Config.clearSession()
    UI.info("خارج شدید.", 2)
end

return M