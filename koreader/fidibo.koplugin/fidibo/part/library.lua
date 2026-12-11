--[[--
«کتاب‌های من».

`GET flex/user/library` — and unlike Taaghche's ids-and-nothing, Fidibo answers
with **full rows**: title, authors, cover, badges, price.  No second call, no
details cache; one request is one page of finished list items.

    result[1] = { items = { …rows… }, more_action = { inputs = {page, limit} } }

The tabs are the `filter` values the app's library screen offers:

    (بدون فیلتر)   کتاب‌های الکترونیکی
    unread         نخوانده‌ها
    read           خوانده‌شده‌ها
    favorite       علاقه‌مندی‌ها
    fidiplus       فیدیبو پلاس — the books inside the active plan

Paging is `offset`/`limit` on the query; a full page is what says there is
more.

@module fidibo.part.library
]]

local Config = require("fidibo.config")
local Api = require("fidibo.api")
local List = require("fidibo.list")
local Async = require("fidibo.async")
local UI = require("fidibo.ui")
local ListScreen = require("fidibo.part.listscreen")
local logger = require("fidibo.log")

local M = {}

local PAGE = Api.LIB_PAGE

--- The tab the screen is on, remembered for the menu's help text.
local state = { tab = "" }

function M.tabs() return Api.LIB_TABS end

function M.tabByKey(key)
    for _, t in ipairs(Api.LIB_TABS) do
        if t.key == key then return t end
    end
    return nil
end

function M.current() return state.tab end

--- One page of one tab.
--@param tab table one of Api.LIB_TABS
--@param offset number the library offset
--@param on_page function(page)
--@param on_error function(err)|nil
function M.fetchPage(plugin, tab, offset, on_page, on_error, retried_auth)
    if not Config.getToken() then
        plugin:onNeedLogin(function() M.fetchPage(plugin, tab, offset, on_page, on_error, true) end)
        return
    end

    Async.cancellable(function()
        local token, aerr = Api.ensureAuth(40)
        if not token then return { error = tostring(aerr) } end
        local result, err, resp = Api.library(tab.key, offset, PAGE, 60)
        if not result and Api.isUnauthorized(resp) then
            return { error = err or "نشست منقضی شده", auth_expired = true }
        end
        if not result then return { error = err } end
        local page = List.fromLibrary(result)
        page.hasMore = #page.items >= PAGE
        page.nextOffset = page.hasMore and (offset + PAGE) or nil
        return page
    end, function(page)
        logger.dbg("library:", tab.key, #page.items, "books from", offset)
        on_page(page)
    end, function(err, res)
        if type(res) == "table" and res.auth_expired and not retried_auth and plugin and plugin.onNeedLogin then
            Config.clearSession()
            plugin:onNeedLogin(function()
                M.fetchPage(plugin, tab, offset, on_page, on_error, true)
            end)
            return
        end
        if on_error then on_error(err) else UI.err("کتابخانه ناموفق: " .. tostring(err)) end
    end, nil, "در حال دریافت کتابخانه…")
end

--- Load a tab and show it.
function M.run(plugin, key, offset)
    local tab = M.tabByKey(key) or Api.LIB_TABS[1]
    state.tab = tab.key
    offset = offset or 0

    plugin:whenOnline(function()
        M.fetchPage(plugin, tab, offset, function(page)
            ListScreen.show(page, {
                plugin = plugin,
                title = tab.title,
                fetch = function(next_offset, on_page, on_error)
                    M.fetchPage(plugin, tab, next_offset, on_page, on_error)
                end,
                empty_text = ("«%s» خالی است."):format(tab.title),
            })
        end)
    end)
end

--------------------------------------------------------------- the menu

--- The tabs, in order.  No `checked_func`: four rows with a tick column
--- between them are a checklist, not a menu — the current one is named in the
--- parent entry's `help_text` instead.
function M.tabMenu(plugin)
    local rows = {}
    for _, tab in ipairs(Api.LIB_TABS) do
        rows[#rows + 1] = {
            text = tab.title,
            keep_menu_open = false,
            callback = function() M.run(plugin, tab.key) end,
        }
    end
    return rows
end

return M