--[[--
Every HTTP call the plugin makes, and every endpoint it knows.

Transport is LuaSocket, the same one zlibrary.koplugin and KOReader's own
update checker use.  One host, `api.fidibo.com`, carries everything — the app
API and the storefront alike — so there is one base and one header set.

**Every answer is an envelope.**

    { message, error, data = { result, total, per_page }, … }

`data.result` is the payload: a list, a single object, or — for the flex pages
— a list of *components* (`HL_BOOKS_FULL`, `CONTENT_LIST`, …).  `Api.rows`
peels the envelope and `Api.message` turns an error reply into the server's
own Persian sentence, which is worth more than any status code.

**The device uuid rides on every request** as `Device-Uuid` — but it is not
minted locally: `POST identity/device` with this install's random `serial`
creates the device row and the server *assigns* the uuid (a v1).  An unregistered
uuid gets «uuid دستگاه پیدا نشد» from every login; a registered one mints
single-session tokens — a second login on it 401s the first session.

**Login is plaintext.**  `identity/api/v1/auth/login/password` takes
`{username, password}` with the password as typed — no hashing anywhere in the
app (verified in the Dart: `loginWithPassword` copies both strings straight
into the body map).  The username is `<country>-<number>`: `98-9991337051`.
Anything else is rejected with «داده نامعتبر» (no dashes) or «کد کشور وارد
شده اشتباه است» (dashes in the wrong place); `Api.normalizePhone` builds the
one shape from whatever the user types.

`identity/login/prepare` is **not** called: it is the send-the-OTP-SMS step,
and the password path does not need it — calling it just texts the user.

@module fidibo.api
]]

local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local JSON = require("json")
local logger = require("fidibo.log")
local Config = require("fidibo.config")

local M = {}

--------------------------------------------------------------- constants

M.BASE = "https://api.fidibo.com"
M.WEB  = "https://fidibo.com"

M.APP_HEADERS = {
    ["User-Agent"] = "Dalvik/2.1.0 (Linux; U; Android 13; SM-G991B Build/TP1A.220624.014)",
    ["x-app-name"] = "fidibo",
    ["x-app-package-name"] = "com.fidibo.app",
    ["x-app-version"] = "2.4.6",
    ["x-app-build-number"] = "246",
    ["x-debug-mode"] = "false",
    ["x-device-name"] = "SM-G991B",
    ["x-device-brand-name"] = "samsung",
    ["x-device-brand-model"] = "SM-G991B",
    ["x-device-os"] = "android",
    ["x-device-os-version"] = "13",
    ["x-device-target-platform"] = "android",
}

--- The order values `flex/list/book` accepts, seen in the app's own list
--- actions.  `ORDER_LIST` gives a deterministic menu order.
M.ORDER_LIST = {
    { id = "BESTSELLER",      label = "پرفروش‌ترین‌ها" },
    { id = "WEEK_BESTSELLER", label = "پرفروش‌های هفته" },
    { id = "NEWEST",          label = "جدیدترین‌ها" },
    { id = "RECENT",          label = "تازه‌ها" },
    { id = "RECENT_PUBLISH",  label = "انتشار اخیر" },
    { id = "POPULAR",         label = "محبوب‌ترین‌ها" },
}

M.ORDER = {}
for _, o in ipairs(M.ORDER_LIST) do M.ORDER[o.id] = o.label end

--- «کتاب‌های من» tabs — `flex/user/library?filter=…`.
M.LIB_TABS = {
    { key = "",          title = "کتاب‌های الکترونیکی" },
    { key = "unread",    title = "نخوانده‌ها" },
    { key = "read",      title = "خوانده‌شده‌ها" },
    { key = "favorite",  title = "علاقه‌مندی‌ها" },
    { key = "fidiplus",  title = "فیدیبو پلاس" },
}

M.LIB_PAGE = 20

--------------------------------------------------------------- helpers

--- Percent-encode, keeping the unreserved set.
function M.urlencode(s)
    local out = {}
    for i = 1, #s do
        local c = s:sub(i, i)
        local b = c:byte()
        if (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57)
                or b == 45 or b == 46 or b == 95 or b == 126 then
            out[#out + 1] = c
        else
            out[#out + 1] = string.format("%%%02X", b)
        end
    end
    return table.concat(out)
end

local function headers_for(token, extra)
    local h = {}
    for k, v in pairs(M.APP_HEADERS) do h[k] = v end
    local uuid = Config.deviceUUID()
    if uuid then h["Device-Uuid"] = uuid end
    h["Accept"] = "application/json"
    if token then h["Authorization"] = "Bearer " .. token end
    if extra then for k, v in pairs(extra) do h[k] = v end end
    return h
end

--- Case-insensitive presence check; LuaSocket lowercases header names before
--- it looks.
local function has_header(h, name)
    for k in pairs(h) do
        if k:lower() == name then return true end
    end
    return false
end

--------------------------------------------------------------- transport

--- One request.  Returns `{ status, body, headers, error }`; `error` is set when
--- the transfer failed, `status` when the server answered.
--@param options table url, method, body (string), query, token, headers, timeout, sink, redirect
function M.request(options)
    local url = options.url
    if options.query then
        local parts = {}
        for _, kv in ipairs(options.query) do parts[#parts + 1] = kv[1] .. "=" .. kv[2] end
        if #parts > 0 then url = url .. "?" .. table.concat(parts, "&") end
    end

    local body_table = {}
    local sink = options.sink or ltn12.sink.table(body_table)

    local timeout = options.timeout or 30
    socketutil:set_timeout(timeout, timeout * 4)

    local source
    if options.body then source = ltn12.source.string(options.body) end

    -- **Content-Length is not optional.**  Without it LuaSocket switches the
    -- request to chunked transfer-encoding and Fidibo's gateway waits for a
    -- terminator that never comes (the same trap Taaghche's gateway had).
    if options.body and not has_header(options.headers or {}, "content-length") then
        options.headers = options.headers or headers_for(options.token)
        options.headers["Content-Length"] = tostring(#options.body)
    end

    logger.dbg("api:", options.method or "GET", url)
    local start = socket.gettime()

    local ok, body, code, hdrs, status_line = pcall(http.request, {
        url = url,
        method = options.method or "GET",
        headers = options.headers or headers_for(options.token),
        source = source,
        sink = sink,
        redirect = options.redirect or false,
    })

    socketutil:reset_timeout()
    local elapsed = socket.gettime() - start

    if not ok then
        local msg = tostring(body)
        logger.err("api: request failed after", elapsed, "s —", msg)
        return { error = msg, elapsed = elapsed, url = url }
    end
    if not body or (type(code) == "number" and code == 0) then
        local msg = (not body and tostring(code or "network error")) or "connection failed"
        logger.err("api: request failed after", elapsed, "s —", msg)
        return { error = msg, elapsed = elapsed, url = url }
    end

    local text
    if not options.sink then
        text = table.concat(body_table)
    end
    local result = {
        status = code,
        body = text,
        headers = hdrs,
        status_line = status_line,
        elapsed = elapsed,
        url = url,
    }
    logger.dbg("api:", code, text and #text or "?", "bytes in", string.format("%.2f", elapsed), "s")
    if code ~= 200 then
        logger.warn("api:", code, url, text and text:sub(1, 300))
    end
    return result
end

--- Peel the envelope: `data.result`, or nil + the server's own message.
local function unwrap(o, path)
    if type(o) ~= "table" then return nil, "bad JSON from " .. tostring(path) end
    if type(o.data) == "table" and o.data.result ~= nil then
        return o.data.result, nil, o
    end
    return nil, M.message(o), o
end

--- The error sentence an envelope carries.  Validation failures list fields:
--- `{message, data.result[1] = {field, error}}`.
function M.message(o)
    if type(o) ~= "table" then return "پاسخ نامعتبر" end
    local fields = type(o.data) == "table" and o.data.result
    if type(fields) == "table" and fields[1] and fields[1].field then
        local parts = {}
        for _, f in ipairs(fields) do
            parts[#parts + 1] = ("%s: %s"):format(tostring(f.field), tostring(f.error))
        end
        return table.concat(parts, " — ")
    end
    return o.message or o.error or o.errorMessage or "خطای ناشناخته"
end

--- POST a JSON body; returns `data.result` (or the decoded table when there is
--- no envelope), plus the raw reply for status checks.
function M.postJSON(base, path, body, token, timeout)
    local text = JSON.encode(body)
    local h = headers_for(token)
    h["Content-Type"] = "application/json; charset=UTF-8"
    local r = M.request({
        url = base .. path,
        method = "POST",
        headers = h,
        body = text,
        timeout = timeout,
    })
    if r.error then return nil, r.error, r end
    local ok, decoded = pcall(JSON.decode, r.body or "")
    if not ok or type(decoded) ~= "table" then
        if type(r.status) == "number" and (r.status < 200 or r.status >= 300) then
            return nil, ("HTTP %d from %s"):format(r.status, path), r
        end
        return nil, "bad JSON from " .. path, r
    end
    if r.status == 401 then return nil, M.message(decoded), r end
    if type(r.status) == "number" and r.status >= 400 then
        return nil, M.message(decoded), r
    end
    local res, uerr = unwrap(decoded, path)
    if res == nil then return nil, uerr, r end
    return res, nil, r
end

--- GET, same envelope rules.
function M.getJSON(base, path, query, token, timeout)
    local r = M.request({
        url = base .. path,
        query = query,
        headers = headers_for(token),
        timeout = timeout,
    })
    if r.error then return nil, r.error, r end
    local ok, decoded = pcall(JSON.decode, r.body or "null")
    if not ok or decoded == nil then
        if type(r.status) == "number" and (r.status < 200 or r.status >= 300) then
            return nil, ("HTTP %d from %s"):format(r.status, path), r
        end
        return nil, "bad JSON from " .. path, r
    end
    if r.status == 401 then return nil, M.message(decoded), r end
    if type(r.status) == "number" and r.status >= 400 then
        return nil, M.message(decoded), r
    end
    local res, uerr = unwrap(decoded, path)
    if res == nil then return nil, uerr, r end
    return res, nil, r
end

--- True when the server rejected the token (HTTP 401).
function M.isUnauthorized(r)
    return type(r) == "table" and r.status == 401
end

--------------------------------------------------------------- auth

local b64 = require("fidibo.crypto.base64")

--- The JWT's `exp`, or nil.  Enough structure to answer "is it expired?"
--- without verifying anything — the server is the authority.
function M.tokenExpiry(token)
    if type(token) ~= "string" then return nil end
    local _, payload = token:match("^([^%.]+)%.([^%.]+)%.")
    if not payload then return nil end
    -- base64url, padding optional
    local pad = #payload % 4
    if pad == 2 then payload = payload .. "==" elseif pad == 3 then payload = payload .. "=" end
    local ok, json_text = pcall(b64.decode, payload:gsub("-", "+"):gsub("_", "/"))
    if not ok or type(json_text) ~= "string" then return nil end
    local jok, claims = pcall(JSON.decode, json_text)
    if jok and type(claims) == "table" then return tonumber(claims.exp) end
    return nil
end

--- Is there a token that is *probably* still good?  A day of margin, so a
--- download that takes hours does not die on the last minute.
function M.tokenFresh()
    local token = Config.getToken()
    if not token then return false end
    local exp = M.tokenExpiry(token)
    if not exp then return true end
    return (os.time() + 86400) < exp
end

--- `09991337051`, `0999-133-7051`, `+989991337051`, `98-999-133-7051`, even
--- Persian digits — all become `98-9991337051`, the one shape the API accepts.
function M.normalizePhone(input)
    local s = tostring(input or "")
    -- Persian and Arabic-Indic digits to ASCII
    local fa = { "۰","۱","۲","۳","۴","۵","۶","۷","۸","۹" }
    local ar = { "٠","١","٢","٣","٤","٥","٦","٧","٨","٩" }
    for i, ch in ipairs(fa) do s = s:gsub(ch, tostring(i - 1)) end
    for i, ch in ipairs(ar) do s = s:gsub(ch, tostring(i - 1)) end

    local digits = s:gsub("%D", "")
    if #digits == 11 and digits:sub(1, 1) == "0" then
        digits = digits:sub(2)
    elseif #digits == 12 and digits:sub(1, 2) == "98" then
        digits = digits:sub(3)
    end
    if #digits ~= 10 then return nil end
    return "98-" .. digits
end

--- Register this install's serial and take the uuid the server hands back.
--- `POST identity/device` with `{serial}` is what makes the uuid known to the
--- identity service — without the row, login and `/receive` answer «uuid
--- دستگاه پیدا نشد».  Same serial, same uuid, so this is idempotent: the app
--- does the equivalent with the Android id.
--@return string|nil device_uuid, string|nil error
function M.registerDevice(timeout)
    local body = { serial = Config.deviceSerial() }
    local o, err = M.postJSON(M.BASE, "/identity/device", body, nil, timeout or 30)
    if not o then return nil, err end
    local info = (type(o) == "table" and o[1]) or o
    if type(info) ~= "table" or not info.device_uuid then
        return nil, "ثبت دستگاه، uuid برنگرداند"
    end
    if info.device_uuid ~= Config.get("device_uuid") then
        Config.setDeviceUUID(info.device_uuid)
    end
    logger.dbg("api: device registered as", info.device_uuid)
    return info.device_uuid, nil
end

--- The device uuid, registering this install's serial when there is none yet.
--@return string|nil device_uuid, string|nil error
function M.ensureDevice(timeout)
    local uuid = Config.deviceUUID()
    if uuid then return uuid end
    return M.registerDevice(timeout)
end

--- Sign in.  No `prepare` first — that is the OTP-SMS step and the password
--- path skips it.  The `Device-Uuid` header rides on every request via
--- `headers_for`; an unregistered uuid makes the server answer 404 «uuid
--- دستگاه پیدا نشد», which re-registers the serial and retries once.
--@return table|nil { token, refresh_token, account_id, user_uuid }, string|nil error
function M.login(phone, password, timeout)
    local username = M.normalizePhone(phone)
    if not username then
        return nil, "شماره‌ی موبایل معتبر نیست: " .. tostring(phone)
    end
    local duuid, derr = M.ensureDevice(timeout)
    if not duuid then return nil, derr end
    local body = { username = username, password = password }
    local o, err, r = M.postJSON(M.BASE, "/identity/api/v1/auth/login/password", body, nil, timeout or 30)
    if not o and type(r) == "table" and r.status == 404 then
        -- the stored uuid is not a device the server knows (a fresh install's
        -- serial was never registered, or the device was removed upstream)
        logger.dbg("api: login 404 — re-registering the device")
        local uuid2, rerr = M.registerDevice(timeout)
        if uuid2 then
            o, err, r = M.postJSON(M.BASE, "/identity/api/v1/auth/login/password", body, nil, timeout or 30)
        elseif err then
            err = err .. " (" .. tostring(rerr) .. ")"
        end
    end
    if not o then return nil, err end
    local info = (type(o) == "table" and o[1]) or o
    if type(info) ~= "table" or not info.access_token then
        return nil, "پاسخ لاگین توکن نداشت"
    end
    return {
        token = info.access_token,
        refresh_token = info.refresh_token,
        account_id = info.id,
        user_uuid = info.uuid,
    }, nil
end

--- Exchange the refresh token for a new pair.  The body is just the refresh
--- token, but the **current access token must ride in `Authorization`** —
--- without it the server answers 422 «فیلد توکن الزامی است».
function M.refresh(timeout)
    local refresh = Config.getRefreshToken()
    if not refresh then return nil, "no refresh token" end
    local o, err = M.postJSON(M.BASE, "/identity/auth/refresh-token",
                              { refresh_token = refresh }, Config.getToken(), timeout or 30)
    if not o then return nil, err end
    local info = (type(o) == "table" and o[1]) or o
    if type(info) ~= "table" or not info.access_token then
        return nil, "refresh refused"
    end
    return {
        token = info.access_token,
        refresh_token = info.refresh_token or refresh,
    }, nil
end

--- «حساب کاربری» — also the cheapest way to find out whether a stored session
--- is still good, and where the فیدیبو پلاس state lives.
function M.profile(timeout)
    return M.getJSON(M.BASE, "/flex/user/profile", nil, Config.getToken(), timeout or 30)
end

--- A token that is good **right now**: the stored one when it is not near its
--- expiry, else a refresh, else a full re-login on the stored credentials.
--- Call it in the parent — the screens do, before forking — because a refresh
--- inside a child would only update the config file, not the parent's memory.
---
--- `force` is for the caller that just ate a **401**: the expiry claim means
--- nothing then, and a token that is dead-but-unexpired (another login on the
--- same device uuid invalidates it well before its `exp`) would otherwise be
--- returned as-is, forever.
--@return string|nil token, string|nil error
function M.ensureAuth(timeout, force)
    if not force and M.tokenFresh() then return Config.getToken() end
    logger.dbg("api: token stale — refreshing")
    local info = M.refresh(timeout)
    if info then
        Config.setSession(info.token, info.refresh_token, Config.get("account_id"))
        return info.token
    end
    if Config.hasCredentials() then
        logger.dbg("api: refresh failed — re-logging in")
        info = M.login(Config.get("contact"), Config.get("password"), timeout)
        if info then
            Config.setSession(info.token, info.refresh_token, info.account_id)
            return info.token
        end
    end
    return nil, "نشست منقضی شده"
end

--------------------------------------------------------------- search

--- `GET flex/search/list/content?order=RELEVANT&query=…&page=…`.  Public endpoint
--- (no auth required); returns 10 items per page.  The third return is the
--- envelope's `total`, so pagination knows when there are more pages.
function M.search(term, page, timeout)
    local query = {
        { "order", "RELEVANT" },
        { "query", M.urlencode(term) },
    }
    local p = tonumber(page)
    if p and p > 1 then query[#query + 1] = { "page", tostring(p) } end
    local res, err, r = M.getJSON(M.BASE, "/flex/search/list/content", query, Config.getToken(), timeout or 30)
    if not res then return nil, err, nil end
    local total
    if r and r.body then
        local ok, dec = pcall(JSON.decode, r.body)
        if ok and type(dec) == "table" and type(dec.data) == "table" then
            total = tonumber(dec.data.total)
        end
    end
    return res, nil, total
end

--------------------------------------------------------------- categories

--- The five level-zero doors (کتاب الکترونیکی، کتاب صوتی، …).
function M.lvlZero(timeout)
    return M.getJSON(M.BASE, "/flex/lvl-zero", nil, Config.getToken(), timeout or 30)
end

--- One level zero's category tree — `result[]`, each with its `children[]`.
function M.categories(lvl_slug, timeout)
    return M.getJSON(M.BASE, "/flex/lvl-zero/" .. lvl_slug .. "/categories",
                     nil, Config.getToken(), timeout or 30)
end

--- A single category by slug under a level zero — carries the `categoryId`
--- that `flex/list/book` wants, and its own children.
--- A category's own record — its `action.inputs` carry the `categoryId`
--- `listBook` wants.  Two shapes: a door's **root** answers on
--- `flex/<lvl>` itself (`categoryId: 1`), and everything below answers on
--- `flex/<lvl>/categories/<long_slug>` — the long one, because a level-2
--- node's bare slug is only its last segment (`iran` 404s, `myth-iran`
--- answers with `categoryId: 108`).  `slug` nil/empty is the root, which
--- answers on `flex/lvl-zero/<lvl>` itself — the node's own `action.url`
--- says so: `/lvl-zero/ebooks`, `categoryId: 1`.
function M.categoryInfo(lvl_slug, slug, timeout)
    local path = (slug and slug ~= "")
        and ("/flex/" .. lvl_slug .. "/categories/" .. slug)
        or ("/flex/lvl-zero/" .. lvl_slug)
    return M.getJSON(M.BASE, path, nil, Config.getToken(), timeout or 30)
end

--- `POST flex/list/book` — the flat book list behind every category, order and
--- proposed list.  `page` is 1-based; 30 books per page whatever is asked.
--- The third return is the envelope's `total`, which the caller needs to know
--- whether there is a next page.
--@param inputs table categoryId / order / page / proposedListId
function M.listBook(inputs, timeout)
    local body = {}
    for k, v in pairs(inputs) do body[k] = v end
    local rows, err, r = M.postJSON(M.BASE, "/flex/list/book", body,
                                    Config.getToken(), timeout or 40)
    if not rows then return nil, err end
    local total
    if r and r.body then
        local ok, dec = pcall(JSON.decode, r.body)
        if ok and type(dec) == "table" and type(dec.data) == "table" then
            total = tonumber(dec.data.total)
        end
    end
    return rows, nil, total
end

--------------------------------------------------------------- فیدیبو پلاس

--- The فیدیبو پلاس tab's own page: components with curated book lists.
function M.fidiplusPage(timeout)
    return M.getJSON(M.BASE, "/flex/page/MENU_FIDIPLUS_NEW", nil, Config.getToken(), timeout or 40)
end

--------------------------------------------------------------- book details

--- `GET flex/book/item/<id>` — the whole book record in ~3 KB: title, authors,
--- badges, rate, cover, price.  No description (Fidibo keeps that on the
--- web page), so the cache is a nicety rather than a necessity.
function M.bookItem(id, timeout)
    return M.getJSON(M.BASE, "/flex/book/item/" .. tostring(id), nil, Config.getToken(), timeout or 30)
end

--- `GET flex/page?pageName=BOOK_OVERVIEW&bookId=<id>` — the app's own book
--- page.  The item record above carries no description; the overview's
--- components do, as HTML in `items[].introduction.description`.
function M.bookOverview(id, timeout)
    return M.getJSON(M.BASE, "/flex/page",
        { { "pageName", "BOOK_OVERVIEW" }, { "bookId", tostring(id) } },
        Config.getToken(), timeout or 30)
end

--------------------------------------------------------------- library

--- `GET flex/user/library?offset=&limit=&sort=` (+ `filter=`).  Full rows —
--- title, authors, cover, badges — no second call needed.
function M.library(filter, offset, limit, timeout)
    local query = {
        { "offset", tostring(offset or 0) },
        { "limit", tostring(limit or M.LIB_PAGE) },
        { "sort", "newest" },
    }
    if filter and filter ~= "" then
        query[#query + 1] = { "filter", filter }
    end
    return M.getJSON(M.BASE, "/flex/user/library", query, Config.getToken(), timeout or 40)
end

--------------------------------------------------------------- receive

--- `GET userprofile/…/contents/<uuid>/receive` — the download.  Answers
--- `{ state, content_type, download_password, download_link, … }`; the link
--- 302s to the encrypted epub.  `Device-Uuid` is mandatory here too.
--@param sample boolean is_sample=1
function M.receive(uuid, sample, timeout)
    local query = nil
    if sample then query = { { "is_sample", "1" } } end
    return M.getJSON(M.BASE,
        "/userprofile/api/client/v1/users/contents/" .. uuid .. "/receive",
        query, Config.getToken(), timeout or 60)
end

--- **The early receive — app parity.**  The api caches the signed url per
--- content for an hour, and a freshly minted one is **cold**: every client
--- answers `400 InvalidArgument` from the CDN until it warms (~15-45 min —
--- see the watch in downloadTo).  The Fidibo app receives the link when the
--- book page opens, so the tap on download usually finds a warm url; the
--- plugin used to receive it at the tap itself and eat the cold window.
--- `warmup` does what the app's early receive does, plus a one-byte probe of
--- hop2 (Range 0-0, no Authorization — the same shape the download uses).
--- It never fails the caller: a cold 400 from the probe **is** the expected
--- first answer; the point is that the clock started.  `receive` is
--- idempotent («محتوا با موفقیت به کتابخانه کاربر اضافه شد»), so calling it
--- for any opened book is harmless.
--@return boolean ok, string note (for the log)
function M.warmup(contentUUID, timeout)
    timeout = timeout or 8
    local recv, rerr = M.receive(contentUUID, nil, timeout)
    if not recv then
        return false, ("receive: %s"):format(tostring(rerr))
    end
    local r0 = (type(recv) == "table" and recv[1]) or recv
    local link = r0 and r0.download_link
    if not link then
        return false, "receive: no download_link"
    end
    local loc, lerr = M.cdnLocation(link, timeout)
    if not loc then return false, tostring(lerr) end
    local st, perr = M.probeCDN(loc, timeout)
    if perr then return true, ("probe: %s"):format(tostring(perr)) end
    return true, ("probe hop2: %s"):format(tostring(st))
end

--------------------------------------------------------------- download

--- **hop1**: the receive link 302s to the signed CDN url — the Location is
--- the url both the warm-up probe and the download itself use.
--@return string|nil loc, string|nil err
function M.cdnLocation(link, timeout)
    local r = M.request({
        url = link, method = "GET",
        headers = headers_for(Config.getToken()),
        redirect = false, timeout = timeout or 60,
    })
    if r.error then return nil, r.error end
    if type(r.status) == "number" and r.status >= 300 and r.status < 400 then
        for k, v in pairs(r.headers or {}) do
            if type(k) == "string" and k:lower() == "location" then return v end
        end
        return nil, ("hop1: HTTP %s without Location"):format(tostring(r.status))
    end
    return nil, ("hop1: HTTP %s"):format(tostring(r.status))
end

--- **hop2 probe**: one byte of the CDN url — `Range: bytes=0-0`, no
--- Authorization, the same shape the download hop takes.  `200`/`206` =
--- the signature is warm; `400` = cold, and it warms on its own clock.
--@return number|nil status, string|nil err
function M.probeCDN(loc, timeout)
    local got = 0
    local r = M.request({
        url = loc, method = "GET",
        headers = headers_for(nil, { ["Range"] = "bytes=0-0" }),
        sink = function(chunk)
            if chunk and chunk ~= "" then got = got + #chunk end
            return (got < 65536) and 1 or 0
        end,
        redirect = false, timeout = timeout or 30,
    })
    return r.status, r.error
end

--- The server's own sentence out of an error envelope, when there is one.
local function envelope_message(body)
    if not body or body == "" then return nil end
    local ok, o = pcall(JSON.decode, body)
    if ok and type(o) == "table" then
        local msg = M.message(o)
        if msg and msg ~= "خطای ناشناخته" then return msg end
    end
    return nil
end

--- Stream a URL into `path`.  The download_link 302s to a signed CDN url, and
--- the redirect is followed **by hand**: LuaSocket's own `redirect = true`
--- re-issues it in a way the CDN gateway answers with a bare `HTTP 400` —
--- found on the device, where the same request done hop by hop, with the same
--- headers, downloads fine (1.5 MB, byte-identical).  Hop one takes the
--- headers and the `Location`; hop two streams the file.
---
--- **The 400 window.**  A freshly issued download signature answers
--- `HTTP 400 InvalidArgument` from the CDN for a while, and the same url
--- answers 200 once it warms: خاطرات یک آدم‌کش took 26 minutes on 2026-12-16,
--- خانه ای که در آن مرده بودم 45.  The watch of that night (20:53→21:18,
--- one cell every 75 s) also caught the shape of the warm-up: the url with
--- **no Authorization header** flipped to 200 at 21:08 — while the same url
--- **with** the api's Bearer token stayed 400 until 21:18:52.  So hop2 sends
--- no Authorization (the signed url is the credential), and hop1 keeps it.
--- Four tries over ~30 s are a safety net for the roulette inside the
--- window, not the fix for it.  The api hop can be flaky the same way right
--- after a login (a 404 «محتوا برای کاربر یافت نشد» that answers 302 on the
--- next try), so both hops are inside the loop, and a non-3xx api answer
--- keeps **its own Persian sentence** instead of a bare status.
--@param warmed_loc string|nil pre-resolved CDN Location from warmup (used on attempt 1)
--@return table { bytes, error }
function M.downloadTo(url, path, timeout, warmed_loc)
    timeout = timeout or 300
    local waits = { 3, 8, 15 }
    local last = "no attempt"
    for attempt = 1, 4 do
        local loc, r1
        if attempt == 1 and warmed_loc and warmed_loc ~= "" then
            loc = warmed_loc
        else
            r1 = M.request({
                url = url,
                method = "GET",
                headers = headers_for(Config.getToken()),
                redirect = false,
                timeout = timeout,
            })
        end
        if r1 and r1.error then
            last = r1.error
        else
            local status = r1 and r1.status
            if not loc and type(status) == "number" and status >= 300 and status < 400 then
                for k, v in pairs(r1.headers or {}) do
                    if type(k) == "string" and k:lower() == "location" then loc = v end
                end
            end
            if loc then
                local f, ferr = io.open(path, "wb")
                if not f then
                    last = "cannot open " .. path .. ": " .. tostring(ferr)
                else
                    local bytes = 0
                    local sink = function(chunk)
                        if chunk and chunk ~= "" then
                            bytes = bytes + #chunk
                            f:write(chunk)
                        end
                        return 1
                    end
                    -- **No Authorization on hop2.**  The signed url *is* the
                    -- credential; sending the api's Bearer token to the CDN
                    -- sends it down the gateway's authenticated path, and the
                    -- watch of 2026-12-16 20:53→21:18 caught the difference:
                    -- the same fresh url answered `ua-only 200` from 21:08
                    -- while `with Authorization` stayed 400 until 21:18 — the
                    -- unauthenticated path is ~10-15 min quicker to warm.
                    local r = M.request({
                        url = loc,
                        method = "GET",
                        headers = headers_for(nil),
                        sink = sink,
                        redirect = false,
                        timeout = timeout,
                    })
                    f:close()
                    if r.error then
                        last = r.error
                        os.remove(path)
                    elseif type(r.status) == "number" and r.status >= 200 and r.status < 300 then
                        return { bytes = bytes, status = r.status }
                    else
                        -- the failure body is small; its first bytes carry the
                        -- reason ("Code":"InvalidArgument" or the Persian message)
                        local head = ""
                        local g = io.open(path, "rb")
                        if g then head = g:read(200) or ""; g:close() end
                        os.remove(path)
                        last = ("HTTP %s"):format(tostring(r.status))
                        local code = head:match('"Code":"([^"]+)"')
                            or head:match('"error":"([^"]+)"')
                            or head:match('"message":"([^"]+)"')
                        if code then last = last .. " — " .. code end
                    end
                end
            elseif type(status) == "number" and status >= 200 and status < 300 then
                -- **A direct url answers here.**  Covers are plain cdn urls —
                -- no dm link, no 302 — and hop1 already buffered the body.
                -- (It used to work by accident: the old fallthrough re-issued
                -- the request with redirects on.  Breaking it silently cost a
                -- night of «چرا عکس کتاب‌ها رو نمیاره».)
                local f, ferr = io.open(path, "wb")
                if not f then
                    last = "cannot open " .. path .. ": " .. tostring(ferr)
                else
                    local body = r1.body or ""
                    f:write(body)
                    f:close()
                    if #body == 0 then
                        os.remove(path)
                        last = "HTTP 200 with an empty body"
                    else
                        return { bytes = #body, status = status }
                    end
                end
            elseif type(status) == "number" and status >= 400 then
                last = ("HTTP %s"):format(tostring(status))
                local msg = envelope_message(r1.body)
                if msg then last = last .. " — " .. msg end
            else
                last = "HTTP " .. tostring(status) .. " without Location"
            end
        end
        logger.warn("api: download attempt", attempt, "failed —", tostring(last))
        if attempt < 4 then
            -- the sync window is measured in minutes: waits that grow to it
            socket.sleep(waits[attempt] or 15)
        end
    end
    if last:find("InvalidArgument") then
        last = last .. " — CDN هنوز فایل را آماده نکرده؛ چند دقیقه بعد دوباره بزنید"
    end
    return { error = last, bytes = 0 }
end

--- Stream a public CDN cover image straight into `path` with only a bare
--- `User-Agent`.  `cdn.fidibo.com` fronts Ceph RGW (S3), which answers
--- `HTTP 400 InvalidArgument` on cold cache misses if `Authorization: Bearer`
--- is sent; skipping auth/app headers fixes cold covers and avoids the 26 s
--- retry stall inside `downloadTo` that starved the rest of the page batch.
--@return table { bytes, status, error }
function M.downloadCover(url, path, timeout)
    timeout = timeout or 20
    local last = "no attempt"
    for attempt = 1, 2 do
        local f, ferr = io.open(path, "wb")
        if not f then
            return { error = "cannot open " .. path .. ": " .. tostring(ferr), bytes = 0 }
        end
        local bytes = 0
        local sink = function(chunk)
            if chunk and chunk ~= "" then
                bytes = bytes + #chunk
                f:write(chunk)
            end
            return 1
        end
        local r = M.request({
            url = url,
            method = "GET",
            headers = { ["User-Agent"] = M.APP_HEADERS["User-Agent"] },
            sink = sink,
            redirect = true,
            timeout = timeout,
        })
        f:close()
        if r.error then
            last = tostring(r.error)
            os.remove(path)
        elseif type(r.status) == "number" and r.status >= 200 and r.status < 300 then
            if bytes > 0 then
                return { bytes = bytes, status = r.status }
            end
            os.remove(path)
            last = "HTTP " .. tostring(r.status) .. " empty body"
        else
            os.remove(path)
            last = "HTTP " .. tostring(r.status)
            -- 4xx on a cover URL is terminal; don't stall the rest of the batch
            if type(r.status) == "number" and r.status >= 400 and r.status < 500 then
                break
            end
        end
        if attempt < 2 then
            socket.sleep(1)
        end
    end
    return { error = last, bytes = 0 }
end

return M