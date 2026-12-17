--[[--
Caches: covers, book records and the category trees.

All under `<data>/fidibo.koplugin/`.  Covers are files named by book id —
`covers/906.jpg` — because the menu can hand the path straight to an
ImageWidget with no parsing.

The rest are JSON files per key:

    cache/book_<id>.json       the flex/book/item answer (~3 KB)
    cache/lvlzero.json         the five level-zero doors
    cache/cats_<slug>.json     one level zero's category tree
    cache/cat_<slug>.json      a single category's own record (categoryId!)

Fidibo's records are small enough that the cache is a politeness, not a
necessity — but the category tree is asked for on every menu open and the
category id behind every leaf costs a request, so those earn their keep.

@module fidibo.store
]]

local JSON = require("json")
local Config = require("fidibo.config")
local Api = require("fidibo.api")
local logger = require("fidibo.log")
local lfs = require("libs/libkoreader-lfs")

local M = {}

M.COVER_DIR = Config.COVER_DIR
M.CACHE_DIR = Config.CACHE_DIR
M.ITEM_TTL = 7 * 24 * 3600
M.CATEGORIES_TTL = 24 * 3600

local function mkdir(path)
    if not path or path == "" then return false end
    if lfs.attributes(path, "mode") == "directory" then return true end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and lfs.attributes(parent, "mode") ~= "directory" then
        mkdir(parent)
    end
    local ok, err = lfs.mkdir(path)
    if not ok and lfs.attributes(path, "mode") ~= "directory" then
        logger.warn("store: mkdir", path, tostring(err))
        return false
    end
    return true
end

function M.ensureDirs()
    mkdir(M.DATA_DIR or Config.DATA_DIR)
    mkdir(M.COVER_DIR)
    mkdir(M.CACHE_DIR)
end

--------------------------------------------------------------- covers

--- **Pixel sanity.**  Thumbnails and book-details covers now decode directly at
--- their display size (`scale_factor = nil` via `Store.fitSize`), so normal
--- high-res covers (1339×1875, even 5143×7200) only put ~30–150 KB in KOReader's
--- 8 MiB ImageCache instead of the full decoded bitmap.  Keep a generous bomb
--- ceiling (40 Mpx) only against corrupted/malicious decompression bombs.
local MAX_COVER_PIXELS = 40000000

local dims_cache = {}

--- Width and height straight out of a JPEG, PNG or WebP header — markers only,
--- no decoding.  nil when the shape is unknown or truncated.
--@return number|nil w, number|nil h
function M.coverPixels(path)
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" then return nil end
    local seen = dims_cache[path]
    if seen and seen.mtime == attr.modification and seen.size == attr.size then
        return seen[1], seen[2]
    end
    local f = io.open(path, "rb")
    if not f then return nil end
    local head = f:read(131072) or ""
    f:close()
    local function be16(s, o) return s:byte(o) * 256 + s:byte(o + 1) end
    local function be32(s, o)
        return s:byte(o) * 16777216 + s:byte(o + 1) * 65536
             + s:byte(o + 2) * 256 + s:byte(o + 3)
    end
    local function le16(s, o) return s:byte(o) + s:byte(o + 1) * 256 end
    local function le24(s, o) return s:byte(o) + s:byte(o + 1) * 256 + s:byte(o + 2) * 65536 end
    local w, h
    -- PNG: \x89PNG\r\n\x1a\n (decimal 026, NOT octal 032!) + IHDR
    if #head >= 24 and head:sub(1, 8) == "\137PNG\r\n\026\n" and head:sub(13, 16) == "IHDR" then
        w, h = be32(head, 17), be32(head, 21)
    elseif #head >= 4 and head:sub(1, 2) == "\255\216" then
        -- JPEG: walk segments until any Start-Of-Frame marker (stop at EOI/SOS)
        local i, n = 3, #head
        while i + 1 <= n do
            while i <= n and head:byte(i) ~= 0xFF do i = i + 1 end
            while i <= n and head:byte(i) == 0xFF do i = i + 1 end
            if i > n then break end
            local m = head:byte(i)
            i = i + 1
            if m == 0xD9 or m == 0xDA then break end
            if m == 0x01 or (m >= 0xD0 and m <= 0xD8) then
                -- standalone marker, no payload
            else
                if i + 1 > n then break end
                local seg_len = be16(head, i)
                if seg_len < 2 then break end
                local is_sof = (m >= 0xC0 and m <= 0xCF)
                    and m ~= 0xC4 and m ~= 0xC8 and m ~= 0xCC
                if is_sof and seg_len >= 7 and i + 6 <= n then
                    h = be16(head, i + 3)
                    w = be16(head, i + 5)
                    break
                end
                if i + seg_len - 1 > n then break end
                i = i + seg_len
            end
        end
    elseif #head >= 30 and head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then
        local chunk = head:sub(13, 16)
        if chunk == "VP8X" and #head >= 30 then
            w = le24(head, 25) + 1
            h = le24(head, 28) + 1
        elseif chunk == "VP8 " and #head >= 30 and head:sub(24, 26) == "\157\001\042" then
            w = le16(head, 27) % 16384
            h = le16(head, 29) % 16384
        elseif chunk == "VP8L" and #head >= 25 and head:byte(21) == 0x2F then
            local b0, b1, b2, b3 = head:byte(22, 25)
            local bits = b0 + b1 * 256 + b2 * 65536 + b3 * 16777216
            w = (bits % 16384) + 1
            h = (math.floor(bits / 16384) % 16384) + 1
        end
    end
    if w and h and w > 0 and h > 0 then
        dims_cache[path] = { w, h, mtime = attr.modification, size = attr.size }
    end
    return w, h
end

--- Over the bomb ceiling?  Unknown shapes pass.
function M.coverTooBig(path)
    local w, h = M.coverPixels(path)
    if not (w and h) then return false end
    return w * h > MAX_COVER_PIXELS
end

--- Aspect-ratio-preserving target dimensions inside (max_w, max_h).
--- Passing these to ImageWidget with `scale_factor = nil` makes KOReader decode
--- and cache the cover directly at thumbnail size instead of full resolution.
function M.fitSize(path, max_w, max_h)
    local w, h = M.coverPixels(path)
    if not (w and h and w > 0 and h > 0) then
        return max_w, max_h
    end
    local scale = math.min(max_w / w, max_h / h)
    return math.max(1, math.floor(w * scale + 0.5)),
           math.max(1, math.floor(h * scale + 0.5))
end

function M.coverPath(id)
    return ("%s/%s.jpg"):format(M.COVER_DIR, tostring(id))
end

--- The cached cover, or nil.  A zero-byte file is treated as a miss, and so
--- is one too big to survive ImageWidget's cache (the row paints its letter).
function M.getCachedCover(id)
    local path = M.coverPath(id)
    local attr = lfs.attributes(path)
    if attr and attr.mode == "file" and attr.size and attr.size > 0
            and not M.coverTooBig(path) then
        return path
    end
    return nil
end

--- Blocking fetch.  Returns the path, or nil.
function M.fetchCover(id, url)
    if not url then return nil end
    mkdir(M.COVER_DIR)
    local path = M.coverPath(id)
    -- A cover once measured over the limit never comes back: the row paints
    -- its letter, and without this marker every menu open would re-download
    -- the megabyte the guard then throws away.
    local skip = path .. ".skip"
    if lfs.attributes(skip, "mode") == "file" then return nil end
    local tmp = path .. ".part"
    local r = Api.downloadCover(url, tmp, 20)
    if r.error or not r.bytes or r.bytes == 0 then
        logger.warn("store: cover fetch failed", tostring(id), tostring(r.error))
        os.remove(tmp)
        return nil
    end
    local too_big = M.coverTooBig(tmp)
    dims_cache[tmp] = nil
    if too_big then
        logger.dbg("store: cover skipped — bigger than the image cache can hold")
        os.remove(tmp)
        local g = io.open(skip, "wb")
        if g then g:close() end
        return nil
    end
    os.rename(tmp, path)
    return path
end

--- Cache-then-network.  `url` is only used when the cache misses.
function M.cover(id, url)
    local cached = M.getCachedCover(id)
    if cached then return cached end
    return M.fetchCover(id, url)
end

--------------------------------------------------------------- generic json cache

local function readCache(path, ttl)
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" then return nil end
    if ttl and ttl > 0 and (os.time() - attr.modification) > ttl then
        return nil, "stale"
    end
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("a")
    f:close()
    local ok, decoded = pcall(JSON.decode, text)
    if ok and type(decoded) == "table" then return decoded end
    return nil, "corrupt"
end

local function writeCache(path, tbl)
    mkdir(M.CACHE_DIR)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(JSON.encode(tbl))
    f:close()
    return true
end

--------------------------------------------------------------- book items

local function itemPath(id)
    return ("%s/book_%s.json"):format(M.CACHE_DIR, tostring(id))
end

--- Cached book record, or nil when missing, stale or corrupt.
function M.getItem(id, force)
    if force then return nil end
    local o = readCache(itemPath(id), M.ITEM_TTL)
    if type(o) == "table" then return o end
    return nil
end

function M.saveItem(id, tbl)
    return writeCache(itemPath(id), tbl)
end

--- The book record with the network as fallback.  Fidibo's is small, so this
--- is cheap enough to re-fetch on demand.
function M.item(id, force)
    if not force then
        local cached = M.getItem(id)
        if cached then return cached end
    end
    local o, err = Api.bookItem(id)
    if not o then return nil, err end
    local rec = (type(o) == "table" and o[1]) or o
    if type(rec) == "table" then M.saveItem(id, rec) end
    return rec
end

--------------------------------------------------------------- details

--- The description out of a BOOK_OVERVIEW answer: the components carry it in
--- `items[].introduction.description`, HTML with RTL paragraphs.
local function overviewDescription(o)
    if type(o) ~= "table" then return nil end
    for _, comp in ipairs(o) do
        local items = (type(comp) == "table") and comp.items
        if type(items) == "table" then
            for _, it in ipairs(items) do
                local intro = (type(it) == "table") and it.introduction
                if type(intro) == "table" and type(intro.description) == "string"
                        and intro.description ~= "" then
                    return intro.description
                end
            end
        end
    end
    return nil
end

--- The book record **with its description**.  `flex/book/item` has none —
--- the overview page keeps it — so `Store.details` asks for both and merges
--- the HTML into the cached record: the next open costs one call, not two.
--@return table|nil record, string|nil error
function M.details(id, force)
    local rec, err = M.item(id, force)
    if type(rec) ~= "table" then return rec, err end
    if (rec.description == nil or rec.description == "") and (force or not rec._overview_fetched) then
        local overview = Api.bookOverview(id)
        if overview then
            local desc = overviewDescription(overview)
            if desc then rec.description = desc end
            rec._overview_fetched = true
            M.saveItem(id, rec)
        end
    end
    return rec
end

--------------------------------------------------------------- categories

local function lvlZeroPath() return M.CACHE_DIR .. "/lvlzero.json" end
local function catsPath(slug) return ("%s/cats_%s.json"):format(M.CACHE_DIR, slug) end
-- `lvl:slug` keys become file names; FAT32 (/mnt/us) has no colons.
local function catPath(slug)
    return ("%s/cat_%s.json"):format(M.CACHE_DIR, (slug:gsub("[:/]", "_")))
end

--- The five level-zero doors, cached a day.
function M.getLvlZero(allow_stale)
    return readCache(lvlZeroPath(), allow_stale and nil or M.CATEGORIES_TTL)
end

function M.saveLvlZero(tbl) return writeCache(lvlZeroPath(), tbl) end

function M.lvlZero(force)
    if not force then
        local cached = M.getLvlZero(false)
        if cached then return cached end
    end
    local o, err = Api.lvlZero()
    if o then
        M.saveLvlZero(o)
        return o
    end
    local stale = M.getLvlZero(true)
    if stale then
        logger.warn("store: using stale lvl-zero cache —", tostring(err))
        return stale
    end
    return nil, err or "دریافت دسته‌بندی‌ها ناموفق بود"
end

--- One level zero's tree, cached a day.
function M.getCats(slug, allow_stale)
    return readCache(catsPath(slug), allow_stale and nil or M.CATEGORIES_TTL)
end

function M.saveCats(slug, tbl) return writeCache(catsPath(slug), tbl) end

function M.cats(slug, force)
    if not force then
        local cached = M.getCats(slug, false)
        if cached then return cached end
    end
    local o, err = Api.categories(slug)
    if o then
        M.saveCats(slug, o)
        return o
    end
    local stale = M.getCats(slug, true)
    if stale then
        logger.warn("store: using stale category cache —", tostring(err))
        return stale
    end
    return nil, err or "دریافت دسته‌بندی‌ها ناموفق بود"
end

--- A single category's record — the one that carries its `categoryId`.
function M.getCategoryInfo(slug)
    return readCache(catPath(slug), nil)
end

function M.categoryInfo(slug, force)
    if not force then
        local cached = M.getCategoryInfo(slug)
        if cached then return cached end
    end
    -- the slug carries its level zero: "ebooks:story" style keys keep the
    -- pair together in one cache file.
    local lvl, leaf = slug:match("^([^:]+):(.*)$")
    if not (lvl and leaf) then return nil, "slug needs a lvl:leaf form" end
    local o, err = Api.categoryInfo(lvl, leaf)
    if not o then return nil, err end
    local rec = (type(o) == "table" and o[1]) or o
    if type(rec) == "table" then M.saveCategoryInfo(slug, rec) end
    return rec
end

function M.saveCategoryInfo(slug, tbl) return writeCache(catPath(slug), tbl) end

--------------------------------------------------------------- clearing

function M.clearAll(what)
    local removed, bytes = 0, 0
    local dirs = {}
    if not what or what == "cover" then
        dirs[#dirs + 1] = M.COVER_DIR
        dims_cache = {}
    end
    if not what or what == "cache" then dirs[#dirs + 1] = M.CACHE_DIR end
    for _, dir in ipairs(dirs) do
        if lfs.attributes(dir, "mode") == "directory" then
            for entry in lfs.dir(dir) do
                if entry ~= "." and entry ~= ".." then
                    local p = dir .. "/" .. entry
                    local attr = lfs.attributes(p)
                    if attr and attr.mode == "file" then
                        bytes = bytes + (attr.size or 0)
                        os.remove(p)
                        removed = removed + 1
                    end
                end
            end
        end
    end
    return removed, bytes
end

return M