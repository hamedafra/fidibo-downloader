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
    if lfs.attributes(path, "mode") == "directory" then return true end
    local ok, err = lfs.mkdir(path)
    if not ok and err ~= "File exists" then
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

function M.coverPath(id)
    return ("%s/%s.jpg"):format(M.COVER_DIR, tostring(id))
end

--- The cached cover, or nil.  A zero-byte file is treated as a miss.
function M.getCachedCover(id)
    local path = M.coverPath(id)
    local attr = lfs.attributes(path)
    if attr and attr.mode == "file" and attr.size and attr.size > 0 then
        return path
    end
    return nil
end

--- Blocking fetch.  Returns the path, or nil.
function M.fetchCover(id, url)
    if not url then return nil end
    mkdir(M.COVER_DIR)
    local path = M.coverPath(id)
    local tmp = path .. ".part"
    local r = Api.downloadTo(url, tmp, 30)
    if r.error or not r.bytes or r.bytes == 0 then
        logger.warn("store: cover fetch failed", tostring(id), tostring(r.error))
        os.remove(tmp)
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
    if rec.description == nil or rec.description == "" then
        local desc = overviewDescription(Api.bookOverview(id))
        if desc then
            rec.description = desc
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
    local lvl, leaf = slug:match("^([^:]+):(.+)$")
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
    if not what or what == "cover" then dirs[#dirs + 1] = M.COVER_DIR end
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