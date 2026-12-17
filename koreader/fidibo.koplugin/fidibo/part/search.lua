--[[--
Searching.

`GET flex/search/list/content?order=RELEVANT&query=…` — one request per page,
and the rows are complete (title, author, cover, badges, price), so a page of
results costs one call, not one per book.  The books live in the `CONTENT_LIST`
components; other components (persons, publishers) are skipped.

`List.normalize` strips the `<b>` tags the search wraps around the matched
word.

@module fidibo.part.search
]]

local MultiInputDialog = require("ui/widget/multiinputdialog")
local UIManager = require("ui/uimanager")

local Config = require("fidibo.config")
local Api = require("fidibo.api")
local List = require("fidibo.list")
local Async = require("fidibo.async")
local UI = require("fidibo.ui")
local ListScreen = require("fidibo.part.listscreen")
local logger = require("fidibo.log")

local M = {}

--- Remembered so a re-run keeps the term.
local state = { term = nil }

function M.term() return state.term end

--------------------------------------------------------------- the dialog

function M.dialog(plugin)
    local dialog
    dialog = MultiInputDialog:new{
        title = "جستجو در فیدیبو",
        fields = {
            {
                text = state.term or "",
                hint = "عنوان، نویسنده یا موضوع",
                lang = "fa",
                para_direction_rtl = true,
                alignment = "right",
                enter_callback = function()
                    local t = (dialog:getFields()[1] or ""):gsub("^%s+", ""):gsub("%s+$", "")
                    if t == "" then return end
                    state.term = t
                    UIManager:close(dialog)
                    M.run(plugin, t)
                end,
            },
        },
        buttons = {
            {
                { text = "بی‌خیال", id = "close",
                  callback = function() UIManager:close(dialog) end },
                { text = "جستجو", is_enter_default = true,
                  callback = function()
                      local t = (dialog:getFields()[1] or ""):gsub("^%s+", ""):gsub("%s+$", "")
                      if t == "" then UI.info("چیزی بنویسید.") return end
                      state.term = t
                      UIManager:close(dialog)
                      M.run(plugin, t)
                  end },
            },
        },
        input_face = require("ui/font"):getFace("smallinfofont"),
        width = math.floor(require("device").screen:getWidth() * 0.9),
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

--------------------------------------------------------------- fetching

--- Fetch one page and show it.
function M.run(plugin, term, page_no)
    term = term or state.term
    if not term then return M.dialog(plugin) end
    state.term = term
    page_no = tonumber(page_no) or 1

    plugin:whenOnline(function()
        M.fetchPage(plugin, term, page_no, function(page)
            ListScreen.show(page, {
                plugin = plugin,
                title = ("«%s»"):format(term),
                fetch = function(next_page, on_page, on_error)
                    M.fetchPage(plugin, term, next_page, on_page, on_error)
                end,
                empty_text = ("چیزی برای «%s» پیدا نشد."):format(term),
            })
        end)
    end)
end

--- One request, one page (1-based).  Search is public — no login required.
function M.fetchPage(plugin, term, page_no, on_page, on_error)
    page_no = tonumber(page_no) or 1
    Async.cancellable(function()
        local res, err, total = Api.search(term, page_no, 40)
        if not res then return { error = err or "خطا در جستجو" } end
        return { res = res, total = total }
    end, function(envelope)
        local page = List.fromSearch(envelope and envelope.res)
        local total = envelope and envelope.total
        -- Fidibo's search returns 10 items per page and paginates with `page=2, 3…`.
        local count = #page.items
        page.hasMore = count >= 10 and (total == nil or (page_no * count) < total)
        page.nextOffset = page.hasMore and (page_no + 1) or nil
        logger.dbg("search:", count, "items for", term, "page", page_no)
        on_page(page)
    end, on_error or function(err)
        UI.err("جستجو ناموفق: " .. tostring(err))
    end, nil, "در حال جستجو…")
end

return M