--[[--
Getting a book onto the device.

The whole chain, in the order it happens:

    1. GET  contents/<uuid>/receive          (Bearer + Device-Uuid)
         → download_password (the blob), download_link, state
    2. blob → serverPass                     AES-128-ECB, master key (crypto/fidibo)
    3. GET  download_link → <target>.tmp     302s to the CDN; the file is a
                                             plain epub zip whose Text sections
                                             are AES-CBC encrypted
    4. read the zip, decrypt every OEBPS/Text/*.xhtml in place,
       write it back                         (ffi/archiver, the same seam the
                                             cover step uses)
    5. cover, if the book has none — write <target>, drop the temp

Steps 1–4 run in a **forked child** so the UI keeps painting and a tap can
cancel.

**What Fidibo does differently from Taaghche.**  No order, no indexData, no
container key: the file itself is the container (a real zip), and only its
text sections are encrypted — one key per book, glued from a fixed prefix and
the unwrapped `serverPass`.  The whole crypto is in `fidibo/crypto/fidibo.lua`
and the whole zip dance in `fidibo/epub.lua`; this file is the queue between
them.

**The uuid, not the id.**  `/receive` is keyed by the content uuid, which every
list row already carries — `item.uuid`.  A row without one (an old cache entry)
re-fetches the book record to find it.

@module fidibo.download
]]

local Api = require("fidibo.api")
local Config = require("fidibo.config")
local Store = require("fidibo.store")
local Epub = require("fidibo.epub")
local Async = require("fidibo.async")
local fd = require("fidibo.crypto.fidibo")
local backend = require("fidibo.crypto.backend")
local logger = require("fidibo.log")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")

local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local ReaderUI = require("apps/reader/readerui")
local Device = require("device")

local M = {}

M.TEMP_SUFFIX = ".downloading"

local function mkdir(path)
    if not path or path == "" then return false, "empty path" end
    if lfs.attributes(path, "mode") == "directory" then return true end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and lfs.attributes(parent, "mode") ~= "directory" then
        local pok, perr = mkdir(parent)
        if not pok then return false, perr end
    end
    local ok, err = lfs.mkdir(path)
    if not ok and lfs.attributes(path, "mode") ~= "directory" then
        return false, err
    end
    return true
end

--- "Title - Author.epub", made to survive a FAT32 partition.
function M.filename(item, ext)
    local proposed = ("%s - %s.%s"):format(
        util.trim(item.title or "Unknown Title"),
        util.trim(item.author or ""),
        ext)
    return util.getSafeFilename(proposed:gsub("%s*%- %s*$", ""), nil, 240 - #M.TEMP_SUFFIX)
end

--- The cover for an epub, from the cache or from the network.  Uses `Store.cover`
--- so the pixel-sanity guard and `.skip` marker apply identically here.
local function fetchCoverImage(item)
    local id = item.id
    if not id then return nil end
    local path = Store.cover(id, item.cover)
    if not path then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("a")
    f:close()
    return data
end

--- Add it, and say what happened.  Never an error: the download has already
--- written a good file.
local function addCover(target, item, opts)
    local image = fetchCoverImage(item)
    if not image then return "no cover to add" end
    local ok, err = Epub.addCover(target, image, item.title)
    if ok then return "added" end
    logger.warn("download: cover not added —", tostring(err))
    return "failed: " .. tostring(err)
end

--- The content uuid for an item — the row's own, or a re-fetched record.
local function contentUUID(item)
    if item.uuid then return item.uuid end
    local rec = Store.item(item.id, true)
    if rec and rec.uuid then return rec.uuid end
    return nil
end

--- The part that blocks: receive, unwrap, download, decrypt, write.  Child.
local function fetchAndDecrypt(item, target, opts)
    opts = opts or {}

    local uuid = contentUUID(item)
    if not uuid then
        return { error = "uuid کتاب پیدا نشد — یک بار «بروزرسانی» بزنید" }
    end

    -- 1. receive.  A 401 here means the token aged out (or another login on
    -- the same device uuid killed it — single-session semantics); ensureAuth
    -- in the parent normally catches it first, but a slow download can
    -- outlive it.  `force`: the server just rejected this very token, so its
    -- expiry claim is worthless.
    local recv, err, resp = Api.receive(uuid, opts.sample, 120)
    if not recv and Api.isUnauthorized(resp) then
        local token, aerr = Api.ensureAuth(60, true)
        if not token then return { error = tostring(aerr), auth_expired = true } end
        recv, err, resp = Api.receive(uuid, opts.sample, 120)
    end
    if not recv then
        if Api.isUnauthorized(resp) then
            return { error = err or "نشست منقضی شده", auth_expired = true }
        end
        return { error = "receive: " .. tostring(err) }
    end
    local r0 = (type(recv) == "table" and recv[1]) or recv
    if type(r0) ~= "table" or not r0.download_password then
        return { error = "receive پاسخ نداشت: " .. tostring(r0 and r0.state) }
    end
    if tonumber(r0.state) ~= 1 and r0.state ~= nil then
        logger.dbg("download: receive state", tostring(r0.state))
    end

    -- 2. blob → serverPass → section key
    local serverPass, uerr = fd.unwrap(r0.download_password)
    if not serverPass then
        return { error = "باز کردن download_password: " .. tostring(uerr) }
    end
    logger.dbg("download: serverPass", serverPass)

    -- 3. the encrypted container
    if r0.content_type == "audiobook" or r0.content_type == "podcast" then
        return { error = "کتاب‌های صوتی و پادکست در KOReader پشتیبانی نمی‌شوند." }
    end
    local link = r0.download_link
    if not link or link == "" then
        return { error = "receive دانلودی نداشت" }
    end
    local ext = "epub"
    local tmp = target .. M.TEMP_SUFFIX

    -- 2.5. **Prepare the link before fetching it.**  The api caches the
    -- signed url for an hour and a freshly minted one is **cold**: every
    -- client answers `400 InvalidArgument` from the CDN until it warms —
    -- 15-45 minutes, watched live on 2026-12-16.  The app hides this
    -- because its book page receives the link minutes before the download
    -- tap; the plugin receives at the tap itself.  So: probe hop2 (one
    -- byte, the download's own shape) until the CDN accepts it.  A warm
    -- signature passes in one probe; a cold one keeps this child alive —
    -- cancellable — with the log honest about the wait.  45 minutes is
    -- the observed worst; past that the message tells the truth.
    local warmed_loc
    if not opts.no_warmup then
        local t0 = os.time()
        local loc, lerr = Api.cdnLocation(link, 60)
        if not loc then
            logger.warn("download: hop1 before the fetch —", tostring(lerr))
        else
            while true do
                local st, perr = Api.probeCDN(loc, 30)
                if st == 200 or st == 206 then
                    warmed_loc = loc
                    logger.dbg("download: link ready after", os.time() - t0, "s")
                    break
                end
                local spent = os.time() - t0
                if spent > 2700 then
                    return { error = "CDN بعد از ۴۵ دقیقه لینک را آماده نکرد — دوباره بزنید" }
                end
                logger.dbg("download: warming —", tostring(st or perr), spent, "s")
                os.execute("sleep 20")
            end
        end
    end

    logger.dbg("download: fetching", link:sub(1, 90))
    local r = Api.downloadTo(link, tmp, 600, warmed_loc)
    if r.error then
        return { error = "دانلود: " .. tostring(r.error) }
    end
    logger.dbg("download: container", r.bytes, "bytes")

    -- Detect plaintext PDF before assuming EPUB zip
    local head_f = io.open(tmp, "rb")
    local magic = head_f and (head_f:read(5) or "") or ""
    if head_f then head_f:close() end
    if magic == "%PDF-" then
        ext = "pdf"
        if target:match("%.[^/%.]+$") ~= ".pdf" then
            target = target:gsub("%.[^/%.]+$", ".pdf")
        end
        local moved, merr = os.rename(tmp, target)
        if not moved then
            os.remove(tmp)
            return { error = "خطا در ذخیره‌ی فایل: " .. tostring(merr) }
        end
        return { path = target, bytes = r.bytes, ext = ext, sections = 0,
                 cover = "pdf", capacity = r0.remaining_capacity }
    end

    -- 4. the zip: decrypt every Text section in place.  An error page with a
    -- 200 fails right here: Epub.read finds no files in it.
    local archive, rerr = Epub.read(tmp)
    if not archive then
        os.remove(tmp)
        return { error = "زیپ: " .. tostring(rerr) }
    end

    local done, derr = fd.decryptArchive(archive, serverPass)
    logger.dbg("download: decrypted", done, "sections")
    if done == 0 then
        os.remove(tmp)
        return { error = "هیچ سکشنی رمزگشایی نشد: " .. tostring(derr) }
    end

    -- 5. write to a staging file, cover, then publish
    local staged = target .. ".staged"
    local wok, werr = Epub.write(staged, archive)
    if not wok then
        os.remove(tmp)
        os.remove(staged)
        return { error = "نوشتن فایل: " .. tostring(werr) }
    end
    os.remove(tmp)

    local cover_note
    if not opts.no_cover and Config.get("cover_in_epub") ~= false then
        cover_note = addCover(staged, item, opts)
    end

    local moved, merr = os.rename(staged, target)
    if not moved then
        os.remove(staged)
        return { error = "خطا در ذخیره‌ی فایل: " .. tostring(merr) }
    end

    return { path = target, bytes = r.bytes, ext = ext, sections = done,
             cover = cover_note, capacity = r0.remaining_capacity }
end

--------------------------------------------------------------- the UI half

--- Download one book, then optionally open it.
--@param item table a List item
--@param opts table { on_done, sample, no_cover, ask_before_open }
function M.run(plugin, item, opts)
    opts = opts or {}

    if item and item.audio then
        M.errorMessage("کتاب‌های صوتی و پادکست در KOReader پشتیبانی نمی‌شوند.")
        return
    end

    local dir = Config.get("download_dir") or Config.DEFAULT_DOWNLOAD_DIR
    if lfs.attributes(dir, "mode") ~= "directory" then
        local ok, err = mkdir(dir)
        if not ok then
            M.errorMessage("ساخته‌نشدن پوشه‌ی دانلودها: " .. tostring(err))
            return
        end
    end

    local fmt = type(item.format) == "string" and item.format:lower() or ""
    local ext = (fmt == "pdf") and "pdf" or "epub"
    local filename = M.filename(item, ext)
    if opts.sample then
        filename = filename:gsub("%." .. ext .. "$", "") .. " (نمونه)." .. ext
    end
    local target = dir .. "/" .. filename
    local tmp = target .. M.TEMP_SUFFIX

    logger.dbg("download:", item.id, item.uuid, "->", target, "backend:", backend.name)

    Async.cancellable(
        function()
            return fetchAndDecrypt(item, target, opts)
        end,
        function(res)
            if res and res.error then
                logger.err("download:", res.error)
                M.errorMessage(res.error)
                return
            end
            logger.dbg("download: ok", res.bytes, "bytes ->", res.path,
                       res.sections, "sections, cover:", tostring(res.cover))
            if res.path then
                UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", res.path))
            end
            if opts.on_done then opts.on_done(res) return end
            M.afterDownload(plugin, item, res, opts)
        end,
        function(err, res)
            if type(res) == "table" and res.auth_expired and not opts._retried_auth
                    and plugin and plugin.onNeedLogin then
                Config.clearSession()
                local retry_opts = {}
                for k, v in pairs(opts) do retry_opts[k] = v end
                retry_opts._retried_auth = true
                plugin:onNeedLogin(function()
                    M.run(plugin, item, retry_opts)
                end)
                return
            end
            M.errorMessage("دانلود ناموفق: " .. tostring(err))
        end,
        function()
            os.remove(tmp)
            M.errorMessage("لغو شد.")
        end,
        -- honest during both phases: the link preparation can outlast the
        -- fetch itself (a cold signature warms in 15-45 min)
        "آماده‌سازی و دریافت کتاب…"
    )
end

--- The dialog after a successful download: open it, or leave it.
function M.afterDownload(plugin, item, res, opts)
    local ConfirmBox = require("ui/widget/confirmbox")
    local ask
    if opts and opts.ask_before_open ~= nil then
        ask = opts.ask_before_open
    else
        ask = Config.get("ask_before_open")
    end
    if not ask then
        if ReaderUI then ReaderUI:showReader(res.path) end
        return
    end
    UIManager:show(ConfirmBox:new{
        text = ("%s\n\n%s بایت — ذخیره شد در:\n%s"):format(
            item.title, tostring(res.bytes), res.path),
        ok_text = "باز کردن",
        cancel_text = "بستن",
        ok_callback = function()
            if ReaderUI then ReaderUI:showReader(res.path) end
        end,
    })
end

--- Test seam: the blocking half of a download, without the UI around it.
M._fetchAndDecrypt = fetchAndDecrypt

function M.errorMessage(text)
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{ text = text, timeout = 6 })
end

return M