--[[--
Settings, credentials, the session and **the device uuid** — one flat table,
one file.

Everything the user types lives here and nowhere else: the phone number and
password for signing in, the JWT that signing in produced (with its refresh
token), the download folder, and the list/view preferences.  Kept in a single
Lua file under `<data>/fidibo.koplugin/config.lua` rather than KOReader's
DataStorage, because the session has to survive a plugin reload without going
through a settings round-trip, and because the credentials are needed in
*plaintext* to re-login.

**The device uuid comes from the server, the serial from this install.**
Fidibo's identity endpoints read a `Device-Uuid` header, and login answers
«uuid دستگاه پیدا نشد» unless that uuid is a device the server has already
seen.  The device row is created by `POST identity/device` with a `serial` —
the app sends the Android id and the server *assigns* the uuid (a v1, not the
phone's own) — which is why a locally minted uuid logs in nowhere.  So this
install keeps a random `device_serial`, registered once through
`Api.registerDevice`, and the `device_uuid` that comes back is the identity
everything else rides on.  Logging in again on a known uuid **invalidates the
older session** — verified live: a re-login from the harness 401'd the token
the app itself had stored.

@module fidibo.config
]]

local DataStorage = require("datastorage")
local logger = require("fidibo.log")
local lfs = require("libs/libkoreader-lfs")

local M = {}

M.PLUGIN_NAME = "Fidibo"
M.DATA_DIR = DataStorage:getDataDir() .. "/fidibo.koplugin"
M.CONFIG_FILE = M.DATA_DIR .. "/config.lua"
M.COVER_DIR = M.DATA_DIR .. "/covers"
M.CACHE_DIR = M.DATA_DIR .. "/cache"
M.DEFAULT_DOWNLOAD_DIR = (require("device").home or "/mnt/us") .. "/downloads/fidibo"

local defaults = {
    contact = nil,
    password = nil,          -- plaintext; Fidibo hashes nothing client-side
    token = nil,             -- the access_token JWT (7 days)
    refresh_token = nil,
    account_id = nil,
    device_serial = nil,     -- random per install; registered via identity/device
    device_uuid = nil,       -- server-assigned on registration; sent as `Device-Uuid`
    download_dir = M.DEFAULT_DOWNLOAD_DIR,
    per_page = 20,
    show_cover = true,
    browse_order = nil,      -- nil = whatever the endpoint defaults to
    ask_before_open = true,
    verbose_log = false,
    -- Put the cover inside the epub when the book does not carry one.
    cover_in_epub = true,
}

local data = nil

--- 16 random hex characters.  Not cryptographic and does not need to be: it
--- only has to name this install on Fidibo's side, stably, until the user
--- removes the device from their account.
local function newSerial()
    math.randomseed(os.time() % 2147483647)
    local h = {}
    for i = 1, 16 do h[i] = string.format("%x", math.random(0, 15)) end
    return "koreader-" .. table.concat(h)
end

--- This install's serial, generated and saved on first use.
function M.deviceSerial()
    local d = M.load()
    if d.device_serial and d.device_serial ~= "" then return d.device_serial end
    local s = newSerial()
    M.set("device_serial", s)
    logger.dbg("config: new device serial", s)
    return s
end

--- The server-assigned device uuid, or nil before the first registration.
--- `Api.registerDevice` fills it in; every request sends it as `Device-Uuid`.
function M.deviceUUID()
    local u = (M.load()).device_uuid
    if u == "" then return nil end
    return u
end

function M.setDeviceUUID(uuid)
    M.set("device_uuid", uuid)
    logger.dbg("config: device uuid", tostring(uuid))
end

--- One setting as source.  `%q` on its own quotes **everything**, so a number
--- came back as the string "20" and — worse — a boolean came back as "true" or
--- "false", and `"false"` is truthy in Lua.
local function literal(v)
    local ty = type(v)
    if ty == "number" or ty == "boolean" then return tostring(v) end
    return string.format("%q", v)
end

local function serialize(t, indent)
    indent = indent or ""
    local out = {}
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local v = t[k]
        if v ~= nil then
            out[#out + 1] = string.format("%s  %s = %s,", indent, k, literal(v))
        end
    end
    return table.concat(out, "\n")
end

function M.load()
    if data then return data end
    data = {}
    for k, v in pairs(defaults) do data[k] = v end
    local f = io.open(M.CONFIG_FILE, "r")
    if f then
        local src = f:read("a")
        f:close()
        local chunk = load(src, "fidibo-config")
        if chunk then
            local ok, loaded = pcall(chunk)
            if ok and type(loaded) == "table" then
                for k, v in pairs(loaded) do data[k] = v end
            else
                logger.warn("config: could not parse", tostring(loaded))
            end
        end
    end
    logger.setVerbose(data.verbose_log)
    return data
end

--- Write the file.  Two things are defended against, both of which took KOReader
--- down with it on a real device:
---
---   * `os.mkdir` does not exist.  KOReader extends `os` with `rename` and
---     `remove` but *not* `mkdir`; the only mkdir is `lfs.mkdir`.
---   * a settings write is never worth a crash.  The whole body is a pcall and
---     reports false, because every caller here is a UI callback and the value is
---     already in memory — the worst case is that it does not survive a restart.
function M.save()
    M.load()
    if lfs.attributes(M.DATA_DIR, "mode") ~= "directory" then
        local ok, err = lfs.mkdir(M.DATA_DIR)
        if not ok then
            logger.warn("config: mkdir failed", M.DATA_DIR, tostring(err))
        end
    end

    local ok, err = pcall(function()
        local f = io.open(M.CONFIG_FILE, "w")
        if not f then error("cannot open " .. M.CONFIG_FILE) end
        f:write("-- Fidibo plugin settings.  Written by fidibo/config.lua.\n")
        f:write("return {\n", serialize(data), "\n}\n")
        f:close()
    end)
    if not ok then
        logger.err("config: save failed —", tostring(err))
        return false
    end
    return true
end

--- Read/write one key.
function M.get(key) return (M.load())[key] end
function M.set(key, value)
    M.load()
    data[key] = value
    M.save()
end

function M.defaults() return defaults end

--------------------------------------------------------------- credentials

function M.hasCredentials()
    local d = M.load()
    return d.contact ~= nil and d.contact ~= "" and d.password ~= nil and d.password ~= ""
end

function M.setCredentials(contact, password)
    M.set("contact", contact)
    M.set("password", password)
    M.set("token", nil)
    M.set("refresh_token", nil)
    M.set("account_id", nil)
end

function M.clearCredentials()
    M.set("contact", nil)
    M.set("password", nil)
    M.set("token", nil)
    M.set("refresh_token", nil)
    M.set("account_id", nil)
end

--------------------------------------------------------------- session

--- The access token, or nil.  A stale one is still returned — the server is the
--- authority on whether it is good, and the caller re-logins on the first 401.
function M.getToken() return (M.load()).token end
function M.getRefreshToken() return (M.load()).refresh_token end

--- Store what a login (or a refresh) answered.
function M.setSession(token, refresh_token, account_id)
    if token == nil then
        -- A nil here means the caller had nothing to store, not that the session
        -- was revoked.
        logger.warn("config: setSession(nil) — ignored")
        return false
    end
    M.set("token", token)
    if refresh_token ~= nil then M.set("refresh_token", refresh_token) end
    M.set("account_id", account_id)
    return true
end

function M.clearSession()
    M.set("token", nil)
    M.set("refresh_token", nil)
    M.set("account_id", nil)
end

--- Is the session known *without* asking the server?
function M.isSignedIn()
    local d = M.load()
    return d.contact ~= nil and d.token ~= nil
end

return M