--[[--
فیدیبو on KOReader.

Search, browse and download from fidibo.com from inside the reader's menu.
Each user brings their own account; nothing is baked in.

    _meta.lua        what the plugin loader shows
    main.lua         this — the plugin object and the glue
    fidibo/           api, session/config, caches, lists, the download chain
    fidibo/crypto/    AES in pure Lua, with a libcrypto fast path
    fidibo/part/      the screens: menu, login, search, browse, library, book
    ui/              FidiboMenu, a Menu with a cover column

**The device uuid.**  Fidibo's identity and userprofile endpoints demand a
`Device-Uuid` header, and a second login on the same uuid **invalidates the
first session** — so the uuid identifies this install, not the person.  One is
generated on first run (a random v4, kept in `config.lua`) and sent on every
request.  A fresh install gets a fresh uuid; revoking it from the app's device
list or logging in again there simply forces this plugin to re-login.

**How a download reaches the disk.**  `contents/<uuid>/receive` answers with a
`download_password` blob and a `download_link`; the blob unwraps, through the
app-wide master key, into the per-book `serverPass`, and every
`OEBPS/Text/*.xhtml` in the (otherwise plain) epub is AES-CBC encrypted with
`"t@l&6S3!" .. serverPass`.  `fidibo.crypto.fidibo` does the crypto; the zip is
read and rewritten with `ffi/archiver`, the same seam the cover step uses.

**Requires.**  Every module here is required as `fidibo.x` or `fidibo.part.x`
(or `ui/fidibomenu`) — namespaced on purpose.  KOReader puts *every* plugin
directory on one global `package.path` (`pluginloader.lua:285`) and shares one
`package.loaded`: Taaghche's plugin next door owns `_core.x` and `_part.x`, so
whoever loads first wins those names for both — and the second one silently
runs the first one's code.  That is how a Fidibo install swallowed Taaghche's
menu entry.

@module fidibo
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")

local Config = require("fidibo.config")
local Store = require("fidibo.store")
local Backend = require("fidibo.crypto.backend")
local logger = require("fidibo.log")

local MenuPart = require("fidibo.part.menu")
local LoginPart = require("fidibo.part.login")
local SearchPart = require("fidibo.part.search")
local BrowsePart = require("fidibo.part.browse")
local LibraryPart = require("fidibo.part.library")
local BookPart = require("fidibo.part.bookdetails")

local Fidibo = WidgetContainer:extend{
    name = "Fidibo",
    is_doc_only = false,
}

function Fidibo:init()
    Config.load()
    logger.setPath(Config.DATA_DIR .. "/fidibo.log")
    logger.reset()
    Store.ensureDirs()

    logger.dbg("==== fidibo: init")
    logger.dbg("data:", Config.DATA_DIR)
    logger.dbg("device uuid:", Config.deviceUUID())
    logger.dbg("crypto backend:", Backend.name)
    logger.dbg("signed in:", tostring(Config.isSignedIn()))

    -- Registering is the plugin's own job.  `FileManagerMenu` only walks
    -- `self.registered_widgets` (filemanagermenu.lua:870) and nothing puts a
    -- plugin in that list — `opds`, `kosync` and `wallabag` each call this from
    -- their init.  Defining `addToMainMenu` on the class is not enough; without
    -- this line the plugin loads cleanly, works everywhere, and has no entry.
    --
    -- `ui.menu` is absent when the plugin is instantiated outside the file
    -- manager, so this stays conditional rather than assumed.
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
        logger.dbg("registered into the main menu")
    else
        logger.warn("no ui.menu — the menu entry will be missing")
    end
end

--------------------------------------------------------------- glue

function Fidibo:addToMainMenu(menu_items)
    return MenuPart.addToMainMenu(self, menu_items)
end

--- Run `fn` once the network is up.  Returns true when it was deferred.
--
-- Every screen used to call `NetworkMgr:willRerunWhenOnline` itself, and that has
-- a hole in it, documented in manager.lua:
--
--     NOTE: If you're currently connected but without Internet access
--     (i.e., isConnected and not isOnline), it will just attempt to re-connect,
--     *without* running the callback.
--
-- Wi-Fi off with a lease still on the interface is exactly that state, so the
-- callback is dropped, `beforeWifiAction()` reconnects, and nothing ever calls
-- us back.  So the retry is kept here, and `onNetworkConnected` — which
-- KOReader does deliver to a registered plugin, the way calibre/kosync/autosuspend
-- use it — picks it up.  A `done` flag makes the two paths mutually exclusive.
function Fidibo:whenOnline(fn)
    local done = false
    local function run()
        if done then return end
        done = true
        self._pending_network = nil
        fn()
    end
    if NetworkMgr:willRerunWhenOnline(run) then
        self._pending_network = run
    else
        run()
    end
end

--- KOReader broadcasts this when the link comes back up, including from a
--- `beforeWifiAction` it ran on our behalf.
function Fidibo:onNetworkConnected()
    local retry = self._pending_network
    if not retry then return end
    logger.dbg("network: back — running the deferred action")
    UIManager:nextTick(retry)
end

--------------------------------------------------------------- glue

--- `ctx` travels with it so the downloader knows which screen to come back to.
--- `force` skips the details cache, which is what «بروزرسانی» on the book screen
--- is for.
function Fidibo:onOpenBook(item, ctx, force)
    BookPart.open(self, item, ctx or {}, force)
end

--- Anything that needs a session checks here first.  With credentials on file it
--- re-logins silently and falls back to the login dialog if that fails (e.g.
--- password changed on fidibo.com); without credentials, it asks right away.
function Fidibo:onNeedLogin(resume)
    if Config.hasCredentials() then
        LoginPart.login(self, Config.get("contact"), Config.get("password"), resume, function()
            Config.set("password", nil)
            self:loginDialog(resume)
        end)
    else
        self:loginDialog(resume)
    end
end

function Fidibo:loginDialog(on_done)
    return LoginPart.dialog(self, function(contact, password)
        LoginPart.login(self, contact, password, on_done)
    end)
end

--------------------------------------------------------------- teardown

function Fidibo:_teardown(hook)
    self._closed = true
    logger.dbg("==== fidibo:", hook or "close")
end

function Fidibo:onExit()
    return self:_teardown("exit")
end

function Fidibo:onCloseWidget()
    return self:_teardown("close")
end

return Fidibo