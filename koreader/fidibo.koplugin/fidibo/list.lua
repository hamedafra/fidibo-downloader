--[[--
API rows → the one item shape the rest of the plugin uses.

Fidibo is kinder than Taaghche here: **every list already carries the full
row** — search, category lists, the فیدیبو پلاس page and the library all answer
with the same book shape:

    { id, uuid, title, subtitle (=author), footerText (=publisher),
      format, content_type, cover = { image }, rate = { score, responses },
      badges = { in_user_plan, purchased, subscription, read, favorite, … },
      price, authors[] }

so there is no second call to fill a row in, and one `normalize` covers all of
them.  The search rows wrap `<b>` tags around the matched word — stripped.

The **uuid** is the field that matters most: it is what `/receive` downloads
by, where Taaghche's plugin ordered by numeric id.

@module fidibo.list
]]

local UI = require("fidibo.ui")

local M = {}

local SEPARATOR = " · "
local BOLD_OPEN, BOLD_CLOSE = "\u{FFF1}\u{FFF2}", "\u{FFF3}"
local MAX_AUTHORS = 3

--- `<b>عزاداران</b> بَیَل` → `عزاداران بَیَل`.
function M.stripTags(s)
    if type(s) ~= "string" then return s end
    return (s:gsub("<[^>]+>", ""))
end

--- Author names from a row's `authors[]` (full_name), capped and tagged.
function M.authors(authors, limit)
    if type(authors) ~= "table" then return "" end
    limit = limit or MAX_AUTHORS
    local out = {}
    for i, a in ipairs(authors) do
        if i > limit then
            out[#out + 1] = string.format("+%d", #authors - limit)
            break
        end
        local name = a.full_name or a.name or ""
        name = name:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        if name ~= "" then out[#out + 1] = name end
    end
    return table.concat(out, SEPARATOR)
end

local function num_or_nil(v)
    if type(v) == "number" then return v end
    if type(v) == "string" and (v:match("^%-?%d+$") or v:match("^%-?%d+%.%d+$")) then
        return tonumber(v)
    end
    return nil
end

--- One Fidibo book row → an item.  `kind` is "search", "browse", "library" or
--- "plus".
function M.normalize(raw, kind)
    if type(raw) ~= "table" then return nil end
    local id = raw.id or raw.bookId
    if not id then return nil end

    local cover = type(raw.cover) == "table" and raw.cover.image or raw.coverUri
    local rate = type(raw.rate) == "table" and raw.rate or {}
    local badges = raw.badges or {}

    local author = M.authors(raw.authors)
    if author == "" and type(raw.subtitle) == "string" and raw.subtitle ~= "" then
        -- search rows put the author's name in `subtitle` (may contain <b> tags)
        author = M.stripTags(raw.subtitle)
    end

    local publisher = raw.footerText
        or (type(raw.publishers) == "table" and raw.publishers[1] and raw.publishers[1].name)
    if type(publisher) == "string" then
        publisher = M.stripTags(publisher)
    end

    local ctype = type(raw.content_type) == "string" and raw.content_type:lower() or ""
    local fmt = type(raw.format) == "string" and raw.format:lower() or ""

    local item = {
        id = id,
        uuid = raw.uuid or raw.content_type_uuid,
        kind = kind or "search",
        title = M.stripTags(raw.title) or ("کتاب " .. tostring(id)),
        subtitle = M.stripTags(raw.subtitle),
        author = author,
        authors = raw.authors,
        publisher = publisher,
        cover = cover,
        price = num_or_nil(raw.price),
        rating = num_or_nil(rate.score),
        rate_counts = num_or_nil(rate.responses),
        pages = num_or_nil(raw.pages_count),
        publish_date = raw.publish_date,
        format = raw.format,
        audio = (ctype == "audiobook") or (ctype == "podcast") or (fmt == "mp3"),
        -- badges: the whole book's offer state in one table
        in_plan = badges.in_user_plan == 1,
        purchased = badges.purchased == 1,
        subscription = badges.subscription == 1,
        user_subscription = badges.user_subscription == 1,
        favorite = badges.favorite == 1,
        read = badges.read == 1,
        status = raw.status,
        slug = raw.slug,
        raw = raw,
    }
    return item
end

--------------------------------------------------------------- text

--- Two lines: the title in bold, then the author.  Nothing else — the same call
--- Taaghche's plugin makes and zlibrary agrees with.
function M.rowText(item)
    local author = item.author
    if type(author) ~= "string" or author == "" then
        return BOLD_OPEN .. item.title .. BOLD_CLOSE
    end
    return BOLD_OPEN .. item.title .. BOLD_CLOSE .. "\n" .. author
end

--------------------------------------------------------------- envelopes

--- A search answer: components, keeping only content/book lists (skipping
--- PERSONS, PUBLISHERS, etc.).
function M.fromSearch(o)
    local comps = (type(o) == "table" and o) or {}
    local items = {}
    for _, comp in ipairs(comps) do
        local is_book_comp = type(comp) == "table" and type(comp.items) == "table"
            and (comp.component == nil or comp.component == "CONTENT_LIST"
                 or comp.component == "HL_BOOKS_FULL")
        if is_book_comp then
            for _, raw in ipairs(comp.items) do
                local it = M.normalize(raw, "search")
                if it then items[#items + 1] = it end
            end
        end
    end
    return { items = items }
end

--- A flex page (فیدیبو پلاس, a category page): the HL_BOOKS_FULL components
--- become the section boxes the list screen already knows how to draw.
function M.fromPage(o)
    local comps = (type(o) == "table" and o) or {}
    local boxes, flat = {}, {}
    for _, comp in ipairs(comps) do
        if type(comp) == "table" and comp.items and #comp.items > 0 then
            local list = {}
            for _, raw in ipairs(comp.items) do
                local it = M.normalize(raw, comp.component == "HL_BOOKS_FULL" and "plus" or "browse")
                if it then
                    list[#list + 1] = it
                    flat[#flat + 1] = it
                end
            end
            if #list > 0 then
                boxes[#boxes + 1] = { title = comp.title or "", items = list }
            end
        end
    end
    return { items = flat, boxes = boxes }
end

--- `flex/list/book` — a flat list of rows.
function M.fromList(rows, total)
    local items = {}
    for _, raw in ipairs(rows or {}) do
        local it = M.normalize(raw, "browse")
        if it then items[#items + 1] = it end
    end
    return { items = items, total = total }
end

--- `flex/user/library` — `result[0].items[]`, full rows.
function M.fromLibrary(result)
    local page = (type(result) == "table" and result[1]) or result
    local items = {}
    for _, raw in ipairs((type(page) == "table" and page.items) or {}) do
        local it = M.normalize(raw, "library")
        if it then items[#items + 1] = it end
    end
    return { items = items, more_action = type(page) == "table" and page.more_action or nil }
end

return M