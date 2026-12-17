--[[--
فیدیبو پلاس and the category tree — the two storefront screens.

Fidibo's storefront is not Taaghche's `/v2/everything` with filter objects.
It is a **page/component** model:

    flex/page/MENU_FIDIPLUS_NEW      the فیدیبو پلاس tab: curated book lists
    flex/lvl-zero                    the five doors (کتاب، صوتی، درسی، …)
    flex/lvl-zero/<slug>/categories  one door's category tree
    flex/<lvl>/<slug>                one category's record — the only place
                                     its numeric `categoryId` lives
    POST flex/list/book              the books: {categoryId, order, page}

The screen code does not care: `List.fromPage` turns components into the
section boxes the list screen draws, and a category resolves to a flat
`flex/list/book` page.

**Two requests per category, both cached.**  The tree rows carry a slug and a
title but not the id; the id comes from the category's own record
(`action.inputs.categoryId`), cached a day.  The list itself pages by `page`
(1-based, 30 a page) with the chosen order.

@module fidibo.part.browse
]]

local NetworkMgr = require("ui/network/manager")

local Config = require("fidibo.config")
local Api = require("fidibo.api")
local Store = require("fidibo.store")
local List = require("fidibo.list")
local Async = require("fidibo.async")
local UI = require("fidibo.ui")
local ListScreen = require("fidibo.part.listscreen")
local logger = require("fidibo.log")

local M = {}

local state = { active = nil }

local PAGE = 30   -- flex/list/book's own page size, whatever is asked

local function currentOrder()
    return Config.get("browse_order")
end

--------------------------------------------------------------- فیدیبو پلاس

--- The فیدیبو پلاس tab.  The page's components are the section boxes.
function M.runPlus(plugin, offset)
    state.active = { kind = "plus" }
    plugin:whenOnline(function()
        Async.cancellable(function()
            return Api.fidiplusPage(60)
        end, function(comps)
            local page = List.fromPage(comps)
            logger.dbg("plus:", #page.items, "items in", #page.boxes, "boxes")
            ListScreen.show(page, {
                plugin = plugin,
                title = "فیدیبو پلاس",
                -- the components are a fixed curated set; no next page
                empty_text = "فیدیبو پلاس خالی است.",
            })
        end, function(err)
            UI.err("دریافت فیدیبو پلاس ناموفق: " .. tostring(err))
        end, nil, "در حال دریافت…")
    end)
end

--------------------------------------------------------------- categories

--- Exact Persian alphabetical order (UTF-8 codepoints place پ چ ژ ک گ ی out
--- of order).
local FA_ORDER = {}
do
    local alphabet = {
        "آ", "ا", "أ", "إ", "ب", "پ", "ت", "ث", "ج", "چ", "ح", "خ",
        "د", "ذ", "ر", "ز", "ژ", "س", "ش", "ص", "ض", "ط", "ظ", "ع",
        "غ", "ف", "ق", "ک", "ك", "گ", "ل", "م", "ن", "و", "ؤ", "ه",
        "ة", "ی", "ي", "ئ",
    }
    for i, ch in ipairs(alphabet) do
        FA_ORDER[ch] = string.char(64 + i)
    end
    FA_ORDER["\u{200C}"] = " "   -- treat ZWNJ like space for sorting
end

local function faSortKey(s)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b >= 0xF0 then len = 4 elseif b >= 0xE0 then len = 3 elseif b >= 0xC0 then len = 2 end
        local ch = s:sub(i, i + len - 1)
        out[#out + 1] = FA_ORDER[ch] or ch
        i = i + len
    end
    return table.concat(out)
end

--- Sort a category list Persian-alphabetically, in place of the API's order.
local function sortCats(cats)
    local out = {}
    for _, c in ipairs(cats or {}) do
        if type(c) == "table" and c.title and c.title ~= "" and c.slug then
            out[#out + 1] = c
        end
    end
    table.sort(out, function(a, b)
        local ka, kb = faSortKey(a.title), faSortKey(b.title)
        if ka == kb then return tostring(a.slug) < tostring(b.slug) end
        return ka < kb
    end)
    return out
end

--- The books behind a category: resolve the slug to its categoryId (cached),
--- then page `flex/list/book`.
function M.fetchCategoryBooks(plugin, lvl, cat, page_no, on_page, on_error)
    Async.cancellable(function()
        -- **long_slug, not slug — and the root is its own endpoint.**  A
        -- level-2 node's bare slug is its last segment — «اساطیر ایران» is
        -- `iran`, and `flex/ebooks/categories/iran` 404s on it («categoryId
        -- پیدا نشد»); the resolvable path is the long one (`myth-iran` — it
        -- answers with `categoryId: 108`), which the node's own `action.url`
        -- already spells.  And the **root** («همۀ کتاب الکترونیکی», level 0)
        -- has no categories path at all — `flex/ebooks` itself answers with
        -- `categoryId: 1`.  Top-level categories have slug == long_slug, so
        -- the fallback changes nothing for them.
        local slug = cat.long_slug or cat.slug
        local key = (cat.level == 0 or slug == lvl) and (lvl .. ":") or (lvl .. ":" .. slug)
        local info = Store.categoryInfo(key)
        if not info then info = Store.categoryInfo(key, true) end
        local category_id
        local act = type(info) == "table" and info.action or nil
        for _, inp in ipairs((type(act) == "table" and act.inputs) or {}) do
            if inp.key == "categoryId" then
                category_id = inp.value
            end
        end
        if not category_id then
            return { error = ("categoryId برای «%s» پیدا نشد"):format(cat.title or cat.slug) }
        end
        local rows, err, total = Api.listBook({
            categoryId = tostring(category_id),
            order = currentOrder(),
            page = page_no,
        }, 60)
        if not rows then return { error = err } end
        local list = List.fromList(rows, total)
        list.hasMore = #list.items >= PAGE and ((page_no * PAGE) < (total or 0) or total == nil)
        list.nextOffset = list.hasMore and (page_no + 1) or nil
        return list
    end, on_page, on_error or function(err)
        UI.err("دریافت دسته ناموفق: " .. tostring(err))
    end, nil, "در حال دریافت…")
end

--------------------------------------------------------------- category menu

--- One row for a category node: leaves run the list, parents get «همه‌ی …»
--- over their children.
local function catRow(plugin, lvl, cat)
    local children = sortCats(cat.children)
    if #children == 0 then
        return {
            text = cat.title,
            keep_menu_open = false,
            callback = function()
                state.active = { kind = "category", lvl = lvl, cat = cat }
                M.fetchCategoryBooks(plugin, lvl, cat, 1, function(page)
                    ListScreen.show(page, {
                        plugin = plugin,
                        title = cat.title,
                        fetch = function(next_page, on_p, on_e)
                            M.fetchCategoryBooks(plugin, lvl, cat, next_page, on_p, on_e)
                        end,
                        empty_text = ("«%s» خالی است."):format(cat.title),
                    })
                end)
            end,
        }
    end

    local sub = {
        {
            text = "همه‌ی " .. cat.title,
            keep_menu_open = false,
            separator = true,
            callback = function()
                state.active = { kind = "category", lvl = lvl, cat = cat }
                M.fetchCategoryBooks(plugin, lvl, cat, 1, function(page)
                    ListScreen.show(page, {
                        plugin = plugin,
                        title = cat.title,
                        fetch = function(next_page, on_p, on_e)
                            M.fetchCategoryBooks(plugin, lvl, cat, next_page, on_p, on_e)
                        end,
                        empty_text = ("«%s» خالی است."):format(cat.title),
                    })
                end)
            end,
        },
    }
    for _, child in ipairs(children) do
        sub[#sub + 1] = catRow(plugin, lvl, child)
    end
    return {
        text = cat.title,
        keep_menu_open = false,
        sub_item_table = sub,
    }
end

--- The «دسته‌بندی‌ها» submenu: the five doors, each opening its tree.
---
--- Everything is fetched **in place**, the way Taaghche's does it: the doors
--- list is 2 KB, and each door's tree is 0.3-60 KB from a fast endpoint —
--- the whole menu is built with every tree already in hand, so a tap on
--- «کتاب الکترونیکی» **opens the tree**, not a «دریافت شد، دوباره منو را باز
--- کنید» apology.  (The lazy version made the reader reopen the menu after
--- every door; the trees are cached 24 h, so the blocking fetches only
--- happen once a day per door, and usually for none at all.)  The
--- «دریافت دسته‌بندی‌ها» row below is only the fallback for when the doors
--- fetch itself fails — offline, or a dead endpoint.
function M.categoryMenu(plugin, touch_menu)
    local doors = Store.getLvlZero(false)
    if not doors then
        if NetworkMgr:isConnected() then
            doors = Store.lvlZero(true)
        else
            doors = Store.getLvlZero(true)
        end
    end
    if not doors then
        return {
            {
                text = "دریافت دسته‌بندی‌ها",
                keep_menu_open = false,
                callback = function()
                    plugin:whenOnline(function()
                        Async.cancellable(function()
                            local o, err = Store.lvlZero(true)
                            if not o then return { error = err } end
                            return o
                        end, function()
                            -- in place: the doors are cached now, and the
                            -- menu rebuilds itself with them — no reopening
                            if touch_menu and touch_menu.updateItems then
                                touch_menu:updateItems()
                            end
                        end, function(err)
                            UI.err("دریافت دسته‌بندی‌ها ناموفق: " .. tostring(err))
                        end, nil, "در حال دریافت دسته‌بندی‌ها…")
                    end)
                end,
            },
        }
    end

    -- Trees whose cache is stale or missing are fetched **here**, in place:
    -- `Store.cats` saves what it gets and falls back to its own stale copy
    -- on a failure, so a dead endpoint degrades to the fetch-row below
    -- rather than an error.
    if NetworkMgr:isConnected() then
        for _, door in ipairs(doors) do
            if type(door.slug) == "string" and #sortCats(Store.getCats(door.slug, false)) == 0 then
                Store.cats(door.slug, true)
            end
        end
    end

    local rows = {}
    for _, door in ipairs(doors) do
        local slug = door.slug
        local title = door.title or slug
        local cached = Store.getCats(slug, false)
        local cats = sortCats(cached)
        if #cats > 0 then
            local sub = {}
            for _, cat in ipairs(cats) do
                sub[#sub + 1] = catRow(plugin, slug, cat)
            end
            sub[#sub].separator = true
            sub[#sub + 1] = {
                text = "بروزرسانی",
                keep_menu_open = false,
                callback = function()
                    plugin:whenOnline(function()
                        Async.cancellable(function()
                            local o, err = Store.cats(slug, true)
                            if not o then return { error = err } end
                            return o
                        end, function()
                            UI.info("بروزرسانی شد.", 2)
                            if touch_menu and touch_menu.updateItems then touch_menu:updateItems() end
                        end, function(err)
                            UI.err("بروزرسانی ناموفق: " .. tostring(err))
                        end, nil, "در حال بروزرسانی…")
                    end)
                end,
            }
            rows[#rows + 1] = {
                text = title,
                keep_menu_open = false,
                sub_item_table = sub,
            }
        else
            rows[#rows + 1] = {
                text = title,
                keep_menu_open = false,
                callback = function()
                    plugin:whenOnline(function()
                        Async.cancellable(function()
                            local o, err = Store.cats(slug, true)
                            if not o then return { error = err } end
                            return o
                        end, function()
                            UI.info("دسته‌بندی‌ها دریافت شد. دوباره منو را باز کنید.", 3)
                            if touch_menu and touch_menu.updateItems then touch_menu:updateItems() end
                        end, function(err)
                            UI.err("دریافت ناموفق: " .. tostring(err))
                        end, nil, "در حال دریافت…")
                    end)
                end,
            }
        end
    end
    return rows
end

--------------------------------------------------------------- order menu

--- Browse sorting, applied to whichever category list is active.
function M.orderMenu(plugin, touch_menu)
    local rows = {}
    rows[#rows + 1] = {
        text = "پیش‌فرض",
        checked_func = function() return currentOrder() == nil end,
        callback = function()
            Config.set("browse_order", nil)
            if touch_menu and touch_menu.updateItems then touch_menu:updateItems() end
            local a = state.active
            if a and a.kind == "category" then
                M.fetchCategoryBooks(plugin, a.lvl, a.cat, 1, function(page)
                    ListScreen.show(page, {
                        plugin = plugin,
                        title = a.cat.title,
                        fetch = function(next_page, on_p, on_e)
                            M.fetchCategoryBooks(plugin, a.lvl, a.cat, next_page, on_p, on_e)
                        end,
                    })
                end)
            end
        end,
    }
    for id, label in pairs(Api.ORDER) do
        rows[#rows + 1] = {
            text = label,
            checked_func = function() return currentOrder() == id end,
            callback = function()
                Config.set("browse_order", id)
                if touch_menu and touch_menu.updateItems then touch_menu:updateItems() end
                local a = state.active
                if a and a.kind == "category" then
                    M.fetchCategoryBooks(plugin, a.lvl, a.cat, 1, function(page)
                        ListScreen.show(page, {
                            plugin = plugin,
                            title = a.cat.title,
                            fetch = function(next_page, on_p, on_e)
                                M.fetchCategoryBooks(plugin, a.lvl, a.cat, next_page, on_p, on_e)
                            end,
                        })
                    end)
                end
            end,
        }
    end
    return rows
end

return M