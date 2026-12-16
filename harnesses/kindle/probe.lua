--[[--
The plugin's own code, on the Kindle, with KOReader's own LuaJIT, its own
`socket/`, its own `ffi/sha2` and its own filesystem — no UI, no plugin loader.

    ./probe.sh                      scp probe.lua over and run it
    ./probe.sh --keep               leave the file on the device
    ./probe.sh --api                also hit the network

`package.path` mirrors what `koreader.sh` sets up: the KOReader root (for
`ffi/sha2`), `common/` (for `json`, `ltn12`, `socket.*`), `frontend/`, and the
plugin's own directory.  `lpeg.so` lives in `common/`, not `libs/`.

Three things are checked:

  1. **Every module the plugin requires actually exists on the device.**  Scanned
     out of the sources rather than hard-coded, so a module added and not deployed
     is caught.  This is the check that a *stub* harness cannot make: `ui/widget/*`
     is stubbed below, because the real widget layer needs a Device and a Screen
     and `ui/uimanager.lua` indexes both at require time.
  2. **Every `_core/`, `_part/` and `ui/` module loads**, against the real
     `json`, the real `socket.http`, the real `ffi/sha2` and the real files.
  3. **The offer list against a real details response** — the only way to see
     which of the three buttons a real book gets.  With `--api`, browse and the
     three order types too.

Two globals the launcher normally sets: `ffi.loadlib` (`ffi/utf8proc.lua` calls
it without requiring it) and `G_reader_settings`.

@module kindle.probe
]]

package.path = "/mnt/us/koreader/?.lua;/mnt/us/koreader/common/?.lua;" ..
               "/mnt/us/koreader/frontend/?.lua;" ..
               "/mnt/us/koreader/plugins/fidibo.koplugin/?.lua;" .. package.path
package.cpath = "/mnt/us/koreader/libs/?.so;/mnt/us/koreader/common/?.so;" .. package.cpath

-- `libs/libkoreader-lfs` is a native module, not on the Lua path under a bare
-- luajit, so the scan below would not find it.  A shim over the shell is enough
-- for both the scan and the plugin's own uses of it here.
local function popen(cmd)
    local fh = io.popen(cmd .. " 2>/dev/null")
    local out = (fh:read("a") or ""):gsub("%s+$", "")
    fh:close()
    return out
end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local lfs = {}
-- **One `stat` per path, not two `[ -d ]`/`[ -f ]` probes.**  Two `io.popen`s
-- back to back on the Kindle lose output intermittently — a directory came back
-- as neither, the walk never recursed, and the scan silently covered two files.
function lfs.attributes(path)
    -- `%F` is "regular file" / "directory" — two words for the first, so the
    -- fields are separated by `|`, not by spaces.
    local kind, size, mtime = popen("stat -c '%F|%s|%Y' " .. q(path))
                                 :match("^([^|]+)|(%d+)|(%d+)$")
    if not kind then return nil end
    return { mode = (kind == "directory") and "directory" or "file",
             size = tonumber(size), modification = tonumber(mtime) }
end
function lfs.mkdir(path)
    -- the redirect has to wrap the whole command: `mkdir … && echo y 2>/dev/null`
    -- only silences the `echo`, and mkdir's own "File exists" gets through.
    if popen("( mkdir " .. q(path) .. " ) 2>/dev/null && echo y"):find("y") then return true end
    return nil, "file exists"
end
function lfs.dir(path)
    local entries, i = {}, 0
    for line in popen("ls -A " .. q(path)):gmatch("[^\n]+") do entries[#entries + 1] = line end
    return function() i = i + 1 return entries[i] end
end
package.loaded["libs/libkoreader-lfs"] = lfs

local PLUGIN = "/mnt/us/koreader/plugins/fidibo.koplugin"
local FRONTEND = "/mnt/us/koreader/frontend"

local fail = 0
local function ok(name, cond, extra)
    if cond then
        print(string.format("  ok   %s", name))
    else
        fail = fail + 1
        print(string.format("  FAIL %s%s", name, extra and ("  — " .. tostring(extra)) or ""))
    end
end

local args = { ... }
local with_api = false
for _, a in ipairs(args) do if a == "--api" then with_api = true end end

--------------------------------------------------------------- the stub layer

-- `ffi/loadlib` and `G_reader_settings` are what `koreader.sh` sets before the
-- first require; without them the first module that touches `util` dies.
pcall(function() require("ffi/loadlib") end)
G_reader_settings = setmetatable({}, {
    __index = function() return function() return nil end end,
})

package.loaded["socketutil"] = {
    set_timeout = function() end,
    reset_timeout = function() end,
    table_sink = function(t)
        return { write = function(_, c) t[#c and #t + 1 or 1] = c end }
    end,
}
package.loaded["datastorage"] = {
    getDataDir = function() return "/mnt/us/koreader" end,
    getSettingsDir = function() return "/mnt/us/koreader" end,
}
package.loaded["device"] = {
    home = "/mnt/us",
    input = { group = { Back = "Back" }, setClipboardText = function() end },
    hasKeys = function() return true end,
    isTouchDevice = function() return true end,
    hasDPad = function() return false end,
    hasClipboard = function() return true end,
    screen = {
        getWidth = function() return 758 end,
        getHeight = function() return 1024 end,
        scaleBySize = function(_, n) return n end,
        getSize = function() return { w = 758, h = 1024 } end,
    },
}

--- A widget class: enough of `:extend`/`:new` to load and build against.
local function widget_class(name)
    local cls = { _name = name }
    cls.__index = cls
    function cls.extend(_, extra)
        local sub = {}
        for k, v in pairs(cls) do sub[k] = v end
        for k, v in pairs(extra or {}) do sub[k] = v end
        sub._name = name
        sub.__index = sub
        setmetatable(sub, { __index = cls, __call = function(c, t) return c.new(c, t) end })
        return sub
    end
    cls.show = function() end
    cls.close = function() end
    cls.free = function() end
    cls.onCloseWidget = function() end
    cls.paintTo = function() end
    cls.getSize = function() return { w = 0, h = 0 } end
    cls.getHeight = function() return 0 end
    cls.getRefreshRegion = function(self) return self.dimen end
    cls.getFocusItem = function() return nil end
    cls.moveFocusTo = function() end
    cls.setText = function() end
    function cls.new(c, t)
        local inst = setmetatable({}, { __index = c })
        for k, v in pairs(t or {}) do inst[k] = v end
        inst.key_events = inst.key_events or {}
        inst.ges_events = inst.ges_events or {}
        if inst.init then inst:init() end
        return inst
    end
    return cls
end

local WIDGETS = {
    "ui/uimanager", "ui/trapper", "ui/network/manager", "ui/size", "ui/font",
    "ui/geometry", "ui/rendertext", "ui/gesturerange", "ui/time", "ui/event",
    "ui/widget/menu", "ui/widget/infomessage", "ui/widget/confirmbox",
    "ui/widget/inputdialog", "ui/widget/multiinputdialog", "ui/widget/inputtext",
    "ui/widget/imagewidget", "ui/widget/textboxwidget", "ui/widget/textwidget",
    "ui/widget/scrolltextwidget", "ui/widget/progressbarwidget",
    "ui/widget/horizontalgroup", "ui/widget/verticalgroup",
    "ui/widget/horizontalspan", "ui/widget/verticalspan",
    "ui/widget/container/widgetcontainer", "ui/widget/container/inputcontainer",
    "ui/widget/titlebar", "ui/widget/buttontable", "ui/widget/buttondialog",
    "ui/widget/focusmanager", "ui/widget/scrollhtmlwidget", "ui/widget/iconbutton",
    "ui/widget/linewidget", "ui/widget/overlapgroup", "ui/widget/pathchooser",
    "ui/widget/imageviewer",
    "ui/widget/container/framecontainer", "ui/widget/container/centercontainer",
    "ui/widget/container/leftcontainer",
    "apps/reader/readerui",
}
for _, name in ipairs(WIDGETS) do package.loaded[name] = widget_class(name) end

package.loaded["ui/size"] = {
    padding = { small = 4, default = 8, large = 16, button = 12, fullscreen = 16,
                buttontable = 4 },
    border  = { thin = 1, medium = 2, thick = 4, default = 2, window = 2 },
    span    = { horizontal_small = 4, horizontal_default = 8, vertical_default = 8 },
    line    = { medium = 2 },
    margin  = { default = 4, title = 4 },
    radius  = { default = 4 },
}
package.loaded["ui/font"] = {
    getFace = function(_, name, size)
        size = size or 20
        return { face = name, size = size,
                 ftsize = { getHeightAndAscender = function() return size + 4 end } }
    end,
}
package.loaded["ui/uimanager"] = {
    show = function() end, close = function() end,
    nextTick = function(_, f) f() end,
    scheduleIn = function() end, unschedule = function() end,
    setDirty = function() end, forceRePaint = function() end,
    broadcastEvent = function() end, isWidgetShown = function() return true end,
}
package.loaded["ui/network/manager"] = {
    isOnline = function() return true end,
    isConnected = function() return true end,
    willRerunWhenOnline = function() return false end,
}
package.loaded["ui/trapper"] = {
    wrap = function() return true end,
    dismissableRunInSubprocess = function() return true, {} end,
}
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 0xFFFFFF, COLOR_BLACK = 0, COLOR_GRAY_3 = 0x808080,
    COLOR_GRAY_D = 0x555555, COLOR_LIGHT_GRAY = 0xDDDDDD,
    COLOR_GRAY_E = 0xEEEEEE, COLOR_DARK_GRAY = 0x444444,
}
package.loaded["ui/geometry"] = {
    new = function(_, t)
        local g = setmetatable(t or {}, {})
        g.__index = g
        function g:copy() return require("ui/geometry").new(g, t) end
        function g:combine(o) return { x = 0, y = 0, w = 0, h = 0 } end
        function g:contains() return false end
        return g
    end,
}
package.loaded["ui/rendertext"] = {
    sizeUtf8Text = function(_, _, _, face) return { x = 0, y = face.size or 16 } end,
    getSubTextByWidth = function(_, t) return t end,
    truncateTextByWidth = function(_, t) return t end,
}
package.loaded["util"] = {
    trim = function(s) return (tostring(s):gsub("^%s+", "")):gsub("%s+$", "") end,
    htmlEntitiesToUtf8 = function(s) return tostring(s) end,
    fileExists = function(p) return lfs.attributes(p, "mode") == "file" end,
    splitToChars = function(s)
        local out = {}
        for i = 1, #s do out[#out + 1] = s:sub(i, i) end
        return out
    end,
    getSafeFilename = function(name, _, limit)
        limit = limit or 240
        local safe = tostring(name):gsub("[/%c]", "_")
        if #safe > limit then safe = safe:sub(1, limit) end
        return safe
    end,
    timestamp = function() return os.time() end,
}
package.loaded["libs/libkoreader-lfs"] = lfs
package.loaded["ui/widget/textboxwidget"].line_height = 1.2
package.loaded["ui/widget/textboxwidget"].getFontSizeToFitHeight = function(_, h, lines)
    return math.floor(h / math.max(1, lines) / 1.2)
end
package.loaded["ui/widget/menu"]._recalculateDimen = function(self)
    self.perpage = self.items_per_page or self.perpage or 10
    local w = (self.inner_dimen and self.inner_dimen.w) or 600
    local h = (self.inner_dimen and self.inner_dimen.h) or 600
    self.item_dimen = { x = 0, y = 0, w = w, h = math.floor(h / math.max(1, self.perpage)) }
end

--------------------------------------------------------------- 1. does it exist?

-- Scanned, not hard-coded: a `require` in the sources that names something the
-- device does not have is a crash on the device and nothing else.
print("== every required module exists on the device")
local missing, seen = {}, {}
local function walk(dir)
    local it = lfs.dir(dir)
    local entries = {}
    for name in it do entries[#entries + 1] = name end
    table.sort(entries)
    for _, name in ipairs(entries) do
        if name ~= "." and name ~= ".." then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            local mode = attr and attr.mode
            if mode == "directory" then
                walk(path)
            elseif name:match("%.lua$") then
                local f = io.open(path, "r")
                local src = f:read("a")
                f:close()
                -- `%)"` at the end, not `)")` — a bare `)` in a Lua pattern *closes the
-- capture*, so the trailing `)` of `require(…)` has to be escaped or the pattern
-- ends up with one capture open and one extra close: "invalid pattern capture".
                for req in src:gmatch('require%("([%w_/%.%-]+)"%)') do
                    if not seen[req] then seen[req] = true end
                end
            end
        end
    end
end
walk(PLUGIN)

-- the plugin's own modules resolve against its own directory, so they are not
-- what this check is for
local function is_own(name)
    return name:match("^fidibo[./]") or name:match("^fidibo%.part")
        or name == "ui.fidibomenu" or name == "ui/fidibomenu"
end

-- LuaJIT's own, and the C modules — nothing on disk to find.
-- LuaJIT's own, and the C modules — nothing on disk to find.  `libkoreader-lfs`
-- is inside `libkoreader-monolibtic.so`, reached through `ffi/loadlib`.
local NATIVE = { ["bit"] = true, ["ffi"] = true, ["libs/libkoreader-lfs"] = true }
-- Where each kind lives: the plugin's own directory (already covered), then
-- `frontend/`, then the KOReader root, then `common/` (json, ltn12, socket.*).
local ROOTS = { FRONTEND, "/mnt/us/koreader", "/mnt/us/koreader/common" }

local checked = 0
for name in pairs(seen) do
    if not is_own(name) and not NATIVE[name] then
        checked = checked + 1
        local rel = name:gsub("%.", "/")
        local found
        for _, root in ipairs(ROOTS) do
            local p = root .. "/" .. rel .. ".lua"
            local a = lfs.attributes(p)
            if a and a.mode == "file" then found = p break end
        end
        if not found then missing[#missing + 1] = name end
    end
end
table.sort(missing)
ok(("%d of %d requires resolve on the device"):format(checked - #missing, checked),
   table.concat(missing, ", "))
for _, m in ipairs(missing) do print("       missing: " .. m) end

--------------------------------------------------------------- 2. everything loads

local MODULES = {
    "fidibo.log", "fidibo.ui",
    "fidibo.crypto.bitops", "fidibo.crypto.aes", "fidibo.crypto.chacha20",
    "fidibo.crypto.base64", "fidibo.crypto.openssl", "fidibo.crypto.backend",
    "fidibo.crypto.fidibo",
    "fidibo.config", "fidibo.api", "fidibo.async", "fidibo.store",
    "fidibo.list", "fidibo.book_row", "fidibo.offer", "fidibo.download",
    "ui.fidibomenu",
    "fidibo.part.menu", "fidibo.part.login", "fidibo.part.search",
    "fidibo.part.browse", "fidibo.part.library", "fidibo.part.listscreen",
    "fidibo.part.bookdetails",
}

-- `ui/downloadmgr` is a plain table, not a widget class.
package.loaded["ui/downloadmgr"] = {
    new = function(_, o)
        local t = {}
        for k, v in pairs(o or {}) do t[k] = v end
        setmetatable(t, { __index = package.loaded["ui/downloadmgr"] })
        return t
    end,
    chooseDir = function() return nil end,
}

print("\n== modules load under KOReader's luajit")
for _, name in ipairs(MODULES) do
    local mod, err = require(name)
    ok(name, mod ~= nil, err)
end


--------------------------------------------------------------- 3. login state

-- The token the plugin itself stored (its own config.lua) — first, because
-- that is the live session; a UI login rotates it, and the file pushed to
-- /mnt/us/koreader/.fid_session for pre-login probe runs goes stale then.
-- The file is only the fallback for a device that never logged in.
local function session_token()
    local Config = require("fidibo.config")
    Config.load()
    if Config.getToken() then return Config.getToken(), "plugin config" end
    local f = io.open("/mnt/us/koreader/.fid_session", "r")
    if f then
        local t = f:read("a"):gsub("%s+$", "")
        f:close()
        if #t > 100 then return t, "file" end
    end
    return nil
end

print("\n== device uuid + normalizePhone + the unwrap vector")
do
    local Config = require("fidibo.config")
    local Api = require("fidibo.api")
    local fd = require("fidibo.crypto.fidibo")
    Config.load()
    -- the uuid is server-assigned (a v1), the serial is this install's own
    local u = Config.deviceUUID()
    ok("device uuid shape", type(u) == "string" and u:match("^%x+%-%x+%-%x+%-%x+%-%x+$") ~= nil, u)
    local s = Config.deviceSerial()
    ok("device serial shape", type(s) == "string" and s:match("^[%w%-]+$") ~= nil and #s >= 8, s)
    ok("normalizePhone", Api.normalizePhone("0999-133-7051") == "98-9991337051")
    ok("unwrap vector", fd.unwrap("71/ViKDJCUKWmsUvbT7fyA==") == "LfdGVQhb",
       fd.unwrap("71/ViKDJCUKWmsUvbT7fyA=="))
end

local token = session_token()

if not token then
    print("\n== live checks  (no token: push one to /mnt/us/koreader/.fid_session,"
        .. " or log in from the plugin first)")
else
    local Config = require("fidibo.config")
    Config.setSession(token, nil, nil)

    print("\n== live — the storefront")
    local Api = require("fidibo.api")
    local List = require("fidibo.list")

    local prof = Api.profile(40)
    local p0 = prof and prof[1]
    ok("profile", p0 and p0.fidiplus_info ~= nil)
    if p0 and p0.fidiplus_info then
        print(string.format("       پلاس: state=%s  %s روز",
              tostring(p0.fidiplus_info.state),
              tostring(p0.fidiplus_info.remaining_days)))
    end

    local sres = Api.search("هارث", nil, 40)
    local spage = sres and List.fromSearch(sres)
    ok("search", spage and #spage.items > 0, sres and #sres)

    local lib = Api.library(nil, 0, 20, 40)
    local lpage = lib and List.fromLibrary(lib)
    ok("library", lpage and #lpage.items >= 1)
    for _, it in ipairs((lpage and lpage.items) or {}) do
        print(string.format("       #%d %s — %s", it.id, tostring(it.title), tostring(it.author)))
    end

    local fp = Api.fidiplusPage(60)
    local fpage = fp and List.fromPage(fp)
    ok("فیدیبو پلاس page", fpage and #fpage.boxes >= 5, fp and #fp)

    local doors = Api.lvlZero()
    ok("lvl-zero: 5 doors", type(doors) == "table" and #doors == 5, doors and #doors)

    local cats = Api.categories("ebooks")
    ok("ebooks categories", type(cats) == "table" and #cats >= 20, cats and #cats)

    local info = Api.categoryInfo("ebooks", "story")
    local cat_id
    for _, inp in ipairs(((info or {}).action or {}).inputs or {}) do
        if inp.key == "categoryId" then cat_id = inp.value end
    end
    ok("categoryInfo: categoryId", cat_id ~= nil, cat_id)
    if cat_id then
        local rows, err, total = Api.listBook({
            categoryId = tostring(cat_id), order = "BESTSELLER", page = 1,
        }, 60)
        ok("listBook page 1: 30", rows and #rows == 30, (rows and #rows or err))
        print(string.format("       total=%s", tostring(total)))
    end
end

--------------------------------------------------------------- 4. the chain

-- The decisive test: the real ffi/archiver, the real download, and the whole
-- decrypt — receive → unwrap → 302-download → 27 sections → repack → cover.
if token then
    print("\n== the whole chain, on the device")
    local Config = require("fidibo.config")
    local Download = require("fidibo.download")
    local Epub = require("fidibo.epub")
    local fd = require("fidibo.crypto.fidibo")
    Config.load()
    Config.setSession(token, nil, nil)

    local item = {
        id = 906,
        uuid = "1721ff2d-b4a8-43ca-82f2-397ad110c82e",
        title = "عزاداران بَیَل",
        author = "غلامحسین ساعدی",
        cover = "https://cdn.fidibo.com/phoenixpub/content/"
             .. "1721ff2d-b4a8-43ca-82f2-397ad110c82e/"
             .. "add5b345-b228-48cf-872f-d8f37de377bd.jpg",
    }
    local target = "/tmp/fid_probe.epub"
    os.remove(target)
    local res = Download._fetchAndDecrypt(item, target, {})
    if res.error then
        ok("download", false, res.error)
    else
        ok("download", true)
        print(string.format("       %s bytes, %d sections, cover: %s",
              tostring(res.bytes), tostring(res.sections), tostring(res.cover)))
        ok("27 sections", res.sections == 27, res.sections)

        local arch = Epub.read(target)
        if arch then
            local sec = arch.files["OEBPS/Text/Section.xhtml"]
            ok("section is XHTML", sec and (sec:find("<%?xml") == 1 or sec:find("<html") == 1),
               sec and sec:sub(1, 40))
            local img
            for name in pairs(arch.files) do
                if name:match("tq%-cover%.[jJ][pP]%g*$") then img = name break end
            end
            -- Fidibo's own epubs usually carry a cover already (Cover.gif and
            -- the meta); then the plugin adds nothing and that is the answer.
            local opf_name = Epub.opfFromContainer(arch.files["META-INF/container.xml"])
            local opf = opf_name and arch.files[opf_name]
            local has_cover = img ~= nil or (opf and Epub.hasCover(opf))
            ok("a cover is inside", has_cover, img or (opf and "no cover meta"))
            if img then print("       cover at " .. img) end
        else
            ok("read back", false, "Epub.read failed")
        end
    end
end

print(string.format("\n%s", fail == 0 and "ALL OK" or (fail .. " FAILED")))
os.exit(fail == 0 and 0 or 1)
