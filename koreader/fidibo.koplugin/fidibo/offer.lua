--[[--
What Fidibo offers for **this** book.

Fidibo has no `order/book` with three types — the whole download is one call,
`contents/<uuid>/receive`, and whether it answers depends on what the account
holds.  The book row's `badges` say which:

    in_user_plan == 1        the book is inside the active فیدیبو پلاس plan
    user_subscription == 1   the account's plan covers this book
    subscription == 1        it is a plan book — the three badges do not
                             always agree (مرشد و مارگاریتا: subscription 1,
                             user_subscription 0, and receive still works),
                             so any of them earns the پلاس button
    purchased == 1           the account bought it

So the offer list is short:

    دریافت از فیدیبو پلاس    in_user_plan  → receive
    دریافت کتاب              purchased     → receive
    خرید از فیدیبو           otherwise     → the web page, link copied

…and a book with no offer at all still tries `receive`, because the server's
own error («محتوا در کتابخانه…») is better wording than any guess here.

@module fidibo.offer
]]

local UI = require("fidibo.ui")

local M = {}

function M.isAudio(book)
    if type(book) ~= "table" then return false end
    local ct = type(book.content_type) == "string" and book.content_type:lower() or ""
    local fm = type(book.format) == "string" and book.format:lower() or ""
    return ct == "audiobook" or ct == "podcast" or fm == "mp3"
end

function M.format(book)
    if M.isAudio(book) then return "صوتی" end
    return "کتاب"
end

--- «EPUB» / «MP3» from the row's own `format` field.
function M.rendition(book)
    return (book and book.format) or "epub"
end

--- The purchase line: the campaign's struck-through price and discount, then
--- what it costs.  nil when there is no price.
function M.priceLine(book)
    local raw = (book and book.raw) or book or {}
    local price = tonumber(raw.price)
    local camp = type(raw.campaign) == "table" and raw.campaign or nil
    if not price then return nil end
    if price <= 0 then
        return { price = 0, free = true }
    end
    if camp then
        local discounted = tonumber(camp.discounted_price)
        local off = tonumber(camp.discount_amount)
        if discounted and discounted < price then
            return { price = discounted, before = price,
                     off = off and ("٪" .. UI.faDigits(off) .. " تخفیف") or nil }
        end
    end
    return { price = price }
end

--- The buttons, in the order they are shown.  The first is the primary one.
--@return table of { kind, label, icon }
function M.offers(book)
    book = book or {}
    local offers = {}
    local audio = M.isAudio(book)
    local price = tonumber((book.raw or book).price) or 0

    -- Both vocabularies: a list row arrives flat (`List.normalize` mapped the
    -- badges to top-level booleans), the book screen hands over the raw
    -- `flex/book/item` record where they still live under `badges`.  And the
    -- badges do not agree with each other: `user_subscription` ("your plan
    -- covers this") is 1 for most plan books — but مرشد و مارگاریتا carried
    -- `subscription: 1` and no `user_subscription`, and `receive` handed it
    -- over just the same («محتوا با موفقیت به کتابخانه کاربر اضافه شد»).
    -- Any plan badge earns the پلاس label; a non-plan account that taps it
    -- gets the server's own error sentence, which beats any guess here.
    local badges = (type(book.badges) == "table") and book.badges or {}
    local in_plan = book.in_plan or book.user_subscription or book.subscription
                    or badges.in_user_plan == 1 or badges.user_subscription == 1
                    or badges.subscription == 1
    local purchased = book.purchased or badges.purchased == 1

    if in_plan then
        offers[#offers + 1] = {
            kind = "receive",
            label = audio and "شنیدن از فیدیبو پلاس" or "دریافت از فیدیبو پلاس",
            icon = "\u{F019}",
        }
    elseif purchased then
        offers[#offers + 1] = {
            kind = "receive",
            label = audio and "دریافت صوتی" or "دریافت کتاب",
            icon = "\u{F019}",
        }
    else
        offers[#offers + 1] = {
            kind = "receive",
            label = (price > 0)
                and (audio and "خرید و شنیدن از فیدیبو" or "خرید و دریافت از فیدیبو")
                or  (audio and "شنیدن از فیدیبو" or "دریافت از فیدیبو"),
            icon = "\u{F019}",
        }
    end

    return offers
end

--- «۱۸۵٬۰۰۰ تومان» — `UI.price` already groups, converts the digits and says
--- «تومان», or «رایگان» for a book with no price.
function M.toman(n)
    return UI.price(n) or ""
end

return M