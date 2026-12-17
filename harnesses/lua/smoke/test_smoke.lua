--[[--
Smoke test for the Fidibo plugin, off the device.

Runs the real modules — `_core.api`, `_core.list`, `_core.store`,
`_core.download`, `_core.crypto.fidibo` — against the live API, with KOReader
stubbed by `stubs.lua` and `ffi/archiver` stubbed by a `unzip`/`zip` pair
below, so the whole download chain runs on a Mac exactly as the device runs
it.

    local   the crypto vectors (blob → serverPass → section, byte for byte),
            normalizePhone, tokenExpiry, the device uuid, the row normalizers
            against the recorded JSON, the offer list

    live    ensureAuth, search, the library, the فیدیبو پلاس page, the
            category tree, one category's book list, `/receive`, and the whole
            chain: receive → unwrap → download → decrypt every section →
            write — the first section compared byte for byte against the
            Python harness's decryption

    ./run.sh              local checks only, no network
    ./run.sh --network    everything (FIDJWT or FID_PHONE+FID_PASS required)

@module smoke.test
]]

package.path = "./?.lua;../../../koreader/fidibo.koplugin/?.lua;" .. package.path

local Stubs = require("stubs")
Stubs.install{ data_dir = "/tmp/fid_smoke_data" }

local JSON = require("json")
local lfs = require("libs/libkoreader-lfs")

local Log = require("fidibo.log")
local Config = require("fidibo.config")
local Store = require("fidibo.store")
local Api = require("fidibo.api")
local List = require("fidibo.list")
local UI = require("fidibo.ui")
local Offer = require("fidibo.offer")
local Download = require("fidibo.download")
local Backend = require("fidibo.crypto.backend")
local fd = require("fidibo.crypto.fidibo")
local Epub = require("fidibo.epub")

--------------------------------------------------------------- harness

local pass, fail, skipped = 0, 0, 0
local only_local = true

local args = { ... }
for i, a in ipairs(args) do
    if a == "--network" then only_local = false end
end

local function ok(name, cond, detail)
    if cond then
        pass = pass + 1
        print(string.format("  ok   %s", name))
    else
        fail = fail + 1
        print(string.format("  FAIL %s%s", name, detail and ("  — " .. tostring(detail)) or ""))
    end
end

local function skip(name, why)
    skipped = skipped + 1
    print(string.format("  --   %s  (%s)", name, why))
end

local function section(title) print("\n== " .. title) end

local function readfile(p, mode)
    local f = io.open(p, mode or "rb")
    if not f then return nil end
    local d = f:read("a")
    f:close()
    return d
end

local function trimnl(s) return (s:gsub("%s+$", "")) end

-- run.sh cds into this directory, so the vectors live right here.
local HERE = "."

--------------------------------------------------------------- ffi/archiver stub

-- The device gets KOReader's real one; here a `unzip`/`zip` pair plays the
-- same role, so `Epub.read`/`Epub.write` and the download chain run unchanged.
local function sh(cmd)
    local p = io.popen(cmd .. " 2>/dev/null")
    local out = p:read("a") or ""
    p:close()
    return out
end

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

package.loaded["ffi/archiver"] = nil
do
    local Reader = {}
    Reader.__index = Reader
    function Reader:new()
        return setmetatable({ _entries = {}, _i = 0 }, Reader)
    end
    function Reader:open(path)
        local out = sh("unzip -Z1 " .. q(path))
        if out == "" then self.err = "not a zip: " .. tostring(path); return false end
        self._path = path
        self._entries = {}
        for line in out:gmatch("[^\n]+") do
            if not line:match("/$") then
                self._entries[#self._entries + 1] = { path = line, mode = "file" }
            end
        end
        return true
    end
    function Reader:iterate()
        local i = 0
        local entries = self._entries
        return function()
            i = i + 1
            return entries[i]
        end
    end
    function Reader:extractToMemory(path)
        return sh("unzip -p " .. q(self._path) .. " " .. q(path))
    end
    function Reader:close() end

    local Writer = {}
    Writer.__index = Writer
    function Writer:new()
        return setmetatable({ _files = {}, _order = {}, _mode = "deflate" }, Writer)
    end
    function Writer:open(path)
        self._out = path
        self._dir = path .. ".d"
        sh("rm -rf " .. q(self._dir) .. " && mkdir -p " .. q(self._dir))
        return true
    end
    function Writer:setZipCompression(mode)
        self._mode = mode
        return true
    end
    function Writer:addFileFromMemory(name, content)
        local dir = name:match("^(.*)/[^/]*$")
        if dir then sh("mkdir -p " .. q(self._dir .. "/" .. dir)) end
        local f = io.open(self._dir .. "/" .. name, "wb")
        if not f then self.err = "cannot write " .. name; return false end
        f:write(content)
        f:close()
        self._files[name] = self._mode
        self._order[#self._order + 1] = name
        return true
    end
    function Writer:close()
        -- mimetype first and stored, the rest deflated — the epub rule.
        local stored, rest = {}, {}
        for _, name in ipairs(self._order) do
            if self._files[name] == "store" then
                stored[#stored + 1] = name
            else
                rest[#rest + 1] = name
            end
        end
        local function arglist(list)
            local a = {}
            for _, n in ipairs(list) do a[#a + 1] = q(n) end
            return table.concat(a, " ")
        end
        local cmd = "cd " .. q(self._dir) .. " && "
        if #stored > 0 then
            cmd = cmd .. "zip -q -X -0 " .. q(self._out) .. " " .. arglist(stored) .. " && "
        end
        if #rest > 0 then
            cmd = cmd .. "zip -q -X -9 " .. q(self._out) .. " " .. arglist(rest)
        end
        sh(cmd)
        sh("rm -rf " .. q(self._dir))
    end

    package.loaded["ffi/archiver"] = { Reader = Reader, Writer = Writer }
end

--------------------------------------------------------------- local checks

section("crypto — the verified vectors")

do
    local blob = trimnl(readfile(HERE .. "/vectors/blob.txt"))
    local expect_sp = trimnl(readfile(HERE .. "/vectors/serverpass.txt"))
    local sp, err = fd.unwrap(blob)
    ok("unwrap(blob) == serverPass", sp == expect_sp,
       ("%q vs %q (%s)"):format(tostring(sp), expect_sp, tostring(err)))

    local key = fd.sectionKey(expect_sp)
    ok("sectionKey is 16 bytes", #key == 16, #key)

    local ct = readfile(HERE .. "/vectors/section.enc")
    local expect = readfile(HERE .. "/vectors/section.expected")
    local plain, derr = fd.decryptSection(ct, key)
    ok("decryptSection byte-identical", plain == expect,
       plain and derr and ("%d vs %d bytes (%s)"):format(#plain, #expect, derr) or derr)
    ok("decrypted section is XHTML",
       plain and plain:sub(1, 2) == "<?" or (plain or ""):find("<%?xml") == 1)
end

do
    local yes = { "OEBPS/Text/Section.xhtml", "EPUB/Text/a.xml", "OEBPS/Text/b.html" }
    local no  = { "mimetype", "META-INF/container.xml", "OEBPS/Text/image.png",
                  "OEBPS/style.css", "OEBPS/toc.ncx" }
    local all_ok = true
    for _, n in ipairs(yes) do
        if not fd.isEncodedPath(n) then all_ok = false print("    miss:", n) end
    end
    for _, n in ipairs(no) do
        if fd.isEncodedPath(n) then all_ok = false print("    extra:", n) end
    end
    ok("isEncodedPath", all_ok)
end

section("api — normalizePhone / tokenExpiry")

do
    local cases = {
        { "09991337051",      "98-9991337051" },
        { "0999-133-7051",    "98-9991337051" },
        { "+989991337051",    "98-9991337051" },
        { "989991337051",     "98-9991337051" },
        { "98-999-133-7051",  "98-9991337051" },
        { " 0999 133 7051 ",  "98-9991337051" },
        { "۰۹۹۹۱۳۳۷۰۵۱",     "98-9991337051" },
        { "٠٩٩٩١٣٣٧٠٥١",     "98-9991337051" },
        { "12345",            nil },
        { "",                 nil },
    }
    for _, c in ipairs(cases) do
        local got = Api.normalizePhone(c[1])
        ok(("normalizePhone(%s)"):format(c[1]:gsub("%s", "·")), got == c[2], got)
    end
end

do
    -- a JWT whose payload decodes to exp = 1797586283
    local payload = '{"aud":"1","exp":1797586283,"sub":"1"}'
    local b64 = require("fidibo.crypto.base64")
    local raw = payload:gsub("+", "-"):gsub("/", "_")
    -- re-encode properly
    local enc = b64.encode(payload):gsub("+", "-"):gsub("/", "_"):gsub("=$", "")
    local jwt = "eyJ0eXAiOiJKV1QiLCJhbGciOiJSUzI1NiJ9." .. enc .. ".sig"
    ok("tokenExpiry reads exp", Api.tokenExpiry(jwt) == 1797586283, Api.tokenExpiry(jwt))
    ok("tokenExpiry(nil)", Api.tokenExpiry(nil) == nil)
end

section("config — the device serial and uuid")

do
    -- the serial is generated here; the uuid is what identity/device answers
    -- (seeded with the live one so a --network run has a registered Device-Uuid)
    local s = Config.deviceSerial()
    ok("serial shape", type(s) == "string" and s:match("^[%w%-]+$") ~= nil and #s >= 8, s)
    ok("serial is stable", Config.deviceSerial() == s)
    Config.setDeviceUUID("169f6a10-f54f-11f1-8a15-6f9df4a8e79a")
    ok("uuid stored + stable", Config.deviceUUID() == "169f6a10-f54f-11f1-8a15-6f9df4a8e79a",
       Config.deviceUUID())
end

section("list — the recorded fixtures")

local function fixture(name)
    local txt = readfile(HERE .. "/vectors/" .. name)
    if not txt then return nil end
    local o = JSON.decode(txt)
    return o
end

do
    local o = fixture("book906.json")
    local rec = o and o.data and o.data.result and o.data.result[1]
    local item = rec and List.normalize(rec, "library")
    ok("normalize book906", item ~= nil)
    if item then
        ok("title", item.title == "عزاداران بَیَل", item.title)
        ok("uuid", item.uuid == "1721ff2d-b4a8-43ca-82f2-397ad110c82e", item.uuid)
        ok("author", item.author == "غلامحسین ساعدی", item.author)
        ok("publisher", item.publisher == "انتشارات نگاه", item.publisher)
        ok("price", item.price == 185000, item.price)
        ok("cover", item.cover and item.cover:find("^https://cdn%.fidibo%.com/"), item.cover)
        ok("pages", item.pages == 208, item.pages)
    end

    local offers = item and Offer.offers(item)
    ok("offer is پلاس", offers and offers[1] and offers[1].kind == "receive"
        and offers[1].label:find("پلاس") ~= nil, offers and offers[1] and offers[1].label)

    -- the book screen hands Offer.offers the *raw* record, badges nested
    local raw_offers = rec and Offer.offers(rec)
    ok("offer is پلاس from the raw record", raw_offers and raw_offers[1]
        and raw_offers[1].label:find("پلاس") ~= nil,
        raw_offers and raw_offers[1] and raw_offers[1].label)

    -- مرشد و مارگاریتا (2026-12-16): subscription 1, user_subscription 0 —
    -- and receive still hands it over, so the label must not be «خرید»
    local only_sub = { subscription = true }
    local raw_only_sub = { badges = { subscription = 1 } }
    local o1, o2 = Offer.offers(only_sub), Offer.offers(raw_only_sub)
    ok("subscription-only earns پلاس", o1[1] and o1[1].label:find("پلاس") ~= nil,
        o1[1] and o1[1].label)
    ok("raw subscription-only earns پلاس", o2[1] and o2[1].label:find("پلاس") ~= nil,
        o2[1] and o2[1].label)
end

do
    local o = fixture("library.json")
    local page = List.fromLibrary(o.data.result)
    ok("fromLibrary: 1 item", #page.items == 1, #page.items)
    ok("fromLibrary: title", page.items[1] and page.items[1].title == "عزاداران بَیَل")
    ok("fromLibrary: more_action", page.more_action ~= nil)
end

do
    local o = fixture("fidiplus_page.json")
    local page = List.fromPage(o.data.result)
    ok("fromPage: boxes", #page.boxes >= 5, #page.boxes)
    ok("fromPage: first box title",
       page.boxes[1] and page.boxes[1].title == "منتخبی از بهترین‌ رمان‌های فیدی‌پلاس",
       page.boxes[1] and page.boxes[1].title)
    ok("fromPage: flat items", #page.items > 40, #page.items)
end

do
    local o = fixture("search.json")
    local page = List.fromSearch(o.data.result)
    ok("fromSearch: items", #page.items >= 2, #page.items)
    local titles = {}
    for _, it in ipairs(page.items) do titles[#titles + 1] = it.title end
    local joined = table.concat(titles, "|")
    ok("fromSearch: <b> stripped", joined:find("<") == nil, joined)
    ok("fromSearch: author from subtitle",
       page.items[1] and page.items[1].author == "غلامحسین ساعدی",
       page.items[1] and page.items[1].author)
end

section("store — cache round trip")

do
    local o = fixture("book906.json")
    local rec = o.data.result[1]
    Store.ensureDirs()
    Store.saveItem(906, rec)
    local got = Store.getItem(906)
    ok("item cache round trip", got and got.uuid == rec.uuid)
end

section("store — the pixel sanity guard & fitSize")

do
    -- ImageWidget is now given Store.fitSize() + scale_factor = nil so KOReader
    -- scales directly to thumbnail size in TurboJPEG/RenderImage instead of
    -- caching full-resolution bitmaps in its 8 MiB ImageCache.
    -- coverTooBig now only blocks decompression bombs (> 40 Mpx).
    local function be32(n)
        return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
                           math.floor(n / 256) % 256, n % 256)
    end
    local function sof_jpeg(w, h)
        return "\255\216\255\224\0\16JFIF\0\1\1\0\0\1\0\1\0\0"
            .. "\255\192\0\17\8"
            .. string.char(math.floor(h / 256), h % 256, math.floor(w / 256), w % 256)
            .. "\3\0\1\0\1\0\1\0"
    end
    local function png(w, h)
        return "\137PNG\r\n\026\n" .. "\0\0\0\13IHDR" .. be32(w) .. be32(h) .. "\8\2\0\0\0"
    end
    local function webp_vp8x(w, h)
        local function le24(n)
            return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256)
        end
        return "RIFF\030\000\000\000WEBPVP8X\010\000\000\000\000\000\000\000"
            .. le24(w - 1) .. le24(h - 1)
    end
    local function wf(p, s)
        local f = io.open(p, "wb"); f:write(s); f:close()
    end
    local dir = Store.CACHE_DIR
    local bomb, hires, normal, pngf, webpf =
        dir .. "/dims_bomb.jpg", dir .. "/dims_hires.jpg", dir .. "/dims_normal.jpg",
        dir .. "/dims_png.png", dir .. "/dims_webp.webp"
    wf(bomb, sof_jpeg(8000, 6000))      -- 48 Mpx -> bomb
    wf(hires, sof_jpeg(5143, 7200))     -- 37 Mpx -> allowed (scaled down by fitSize)
    wf(normal, sof_jpeg(1339, 1875))    -- 2.5 Mpx -> real Fidibo cover (book 200804)
    wf(pngf, png(2000, 1000))
    wf(webpf, webp_vp8x(2000, 1000))

    local bw, bh = Store.coverPixels(bomb)
    ok("coverPixels bomb jpeg", bw == 8000 and bh == 6000, tostring(bw) .. "x" .. tostring(bh))
    ok("coverTooBig bomb jpeg", Store.coverTooBig(bomb) == true)

    local hw, hh = Store.coverPixels(hires)
    ok("coverPixels hi-res jpeg", hw == 5143 and hh == 7200, tostring(hw) .. "x" .. tostring(hh))
    ok("coverTooBig allows 5143x7200", Store.coverTooBig(hires) == false)

    local nw, nh = Store.coverPixels(normal)
    ok("coverPixels 1339x1875 jpeg", nw == 1339 and nh == 1875, tostring(nw) .. "x" .. tostring(nh))
    ok("coverTooBig allows 1339x1875", Store.coverTooBig(normal) == false)

    local pw, ph = Store.coverPixels(pngf)
    ok("coverPixels real png", pw == 2000 and ph == 1000, tostring(pw) .. "x" .. tostring(ph))
    ok("coverTooBig allows 2000x1000 png", Store.coverTooBig(pngf) == false)

    local ww, wh = Store.coverPixels(webpf)
    ok("coverPixels webp VP8X", ww == 2000 and wh == 1000, tostring(ww) .. "x" .. tostring(wh))
    ok("coverTooBig allows 2000x1000 webp", Store.coverTooBig(webpf) == false)

    local wmime, wext = Epub.imageType(webp_vp8x(600, 900))
    ok("Epub.imageType detects real webp", wmime == "image/webp" and wext == "webp", tostring(wmime))
    local ew, eh = Epub.imageSize(webp_vp8x(600, 900))
    ok("Epub.imageSize reads webp VP8X", ew == 600 and eh == 900, tostring(ew) .. "x" .. tostring(eh))

    -- fitSize preserves aspect ratio inside thumbnail bounds
    local fw1, fh1 = Store.fitSize(normal, 120, 180)
    ok("fitSize portrait", fw1 == 120 and fh1 == 168, tostring(fw1) .. "x" .. tostring(fh1))
    local fw2, fh2 = Store.fitSize(pngf, 120, 180)
    ok("fitSize landscape", fw2 == 120 and fh2 == 60, tostring(fw2) .. "x" .. tostring(fh2))
    local fw3, fh3 = Store.fitSize(dir .. "/nonexistent.jpg", 120, 180)
    ok("fitSize missing fallback", fw3 == 120 and fh3 == 180, tostring(fw3) .. "x" .. tostring(fh3))

    -- downloadCover entry point exists
    ok("Api.downloadCover defined", type(Api.downloadCover) == "function")

    -- and the guard where it matters: the cached-cover read
    local cbomb, cnorm = Store.coverPath(999001), Store.coverPath(999002)
    wf(cbomb, sof_jpeg(8000, 6000)); wf(cnorm, sof_jpeg(1339, 1875))
    ok("getCachedCover rejects decompression bomb", Store.getCachedCover(999001) == nil,
       tostring(Store.getCachedCover(999001)))
    ok("getCachedCover keeps 1339x1875 cover", Store.getCachedCover(999002) == cnorm)
    for _, p in ipairs({ bomb, hires, normal, pngf, webpf, cbomb, cnorm }) do os.remove(p) end
end

section("regressions — crypto, jwt, search, config")

do
    -- malformed JWT must not crash tokenExpiry
    ok("tokenExpiry(malformed) returns nil", Api.tokenExpiry("aaa.bm90LWpzb24.sig") == nil)

    -- crypto edge cases return nil, err instead of raising
    local p1, e1 = fd.decryptSection("short", "1234567890123456")
    ok("decryptSection rejects <16 bytes", p1 == nil and e1 ~= nil)
    local p2, e2 = fd.decryptSection(string.rep("A", 16), "shortkey")
    ok("decryptSection rejects bad key length", p2 == nil and e2 ~= nil)

    -- decryptArchive preserves already-plaintext XHTML sections untouched
    local plain_html = "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body>سلام</body></html>"
    local arch = {
        order = { "OEBPS/Text/cover.xhtml" },
        files = { ["OEBPS/Text/cover.xhtml"] = plain_html },
    }
    local cnt, aerr = fd.decryptArchive(arch, "12345678")
    ok("decryptArchive preserves plaintext XHTML", cnt == 1 and aerr == nil and arch.files["OEBPS/Text/cover.xhtml"] == plain_html)

    -- List.fromSearch skips PERSONS/PUBLISHERS and strips <b> from subtitle/footerText
    local mixed = {
        { component = "PERSONS", items = { { id = 999, name = "نویسنده" } } },
        { component = "CONTENT_LIST", items = {
            { id = 1, title = "<b>تست</b>", subtitle = "<b>نویسنده</b>", footerText = "<b>ناشر</b>", content_type = "ebook" },
        } },
    }
    local sp = List.fromSearch(mixed)
    ok("fromSearch skips non-book components", #sp.items == 1 and sp.items[1].id == 1, #sp.items)
    ok("fromSearch strips <b> from author/publisher",
       sp.items[1] and sp.items[1].author == "نویسنده" and sp.items[1].publisher == "ناشر")

    -- ORDER_LIST is deterministic and covers Api.ORDER
    ok("Api.ORDER_LIST deterministic", type(Api.ORDER_LIST) == "table" and #Api.ORDER_LIST == 6)

    -- Config.load reloads when config.lua changes on disk (child -> parent sync)
    Config.set("token", "parent-token")
    local raw = readfile(Config.CONFIG_FILE, "r")
    local updated = raw:gsub("parent%-token", "child-refreshed-token")
    local f = io.open(Config.CONFIG_FILE, "w"); f:write(updated); f:close()
    ok("Config.load syncs child token update", Config.getToken() == "child-refreshed-token", Config.getToken())
    Config.clearSession()
end

--------------------------------------------------------------- live checks

if only_local then
    skip("live checks", "run.sh --network")
else
    section("live — auth")

    local token = os.getenv("FIDJWT")
    if token then
        -- either the token itself or a file holding it
        if token:find("/") then token = trimnl(readfile(token) or "") end
        Config.setSession(token, nil, nil)
        print("  (token from FIDJWT)")
    elseif Config.hasCredentials() then
        print("  (credentials on file)")
    elseif os.getenv("FID_PHONE") and os.getenv("FID_PASS") then
        Config.setCredentials(os.getenv("FID_PHONE"), os.getenv("FID_PASS"))
    else
        print("  (no FIDJWT, no FID_PHONE/FID_PASS, nothing on file)")
    end

    if not Config.getToken() and not Config.hasCredentials() then
        skip("live checks", "no token and no credentials")
    else
        local tok, aerr = Api.ensureAuth(40)
        ok("ensureAuth", tok ~= nil, aerr)

        if tok then
            section("live — storefront")

            local sres, serr = Api.search("هارث", nil, 40)
            local spage = sres and List.fromSearch(sres)
            ok("search", spage and #spage.items > 0,
               (sres and #spage.items or serr))

            local lib, lerr = Api.library(nil, 0, 20, 40)
            local lpage = lib and List.fromLibrary(lib)
            ok("library", lpage and #lpage.items >= 1, (lib and #lpage.items or lerr))

            local fp, ferr = Api.fidiplusPage(60)
            local fpage = fp and List.fromPage(fp)
            ok("fidiplus page", fpage and #fpage.boxes >= 5, (fpage and #fpage.boxes or ferr))

            local doors = Api.lvlZero()
            ok("lvl-zero: 5 doors", type(doors) == "table" and #doors == 5,
               doors and #doors)

            local cats = Api.categories("ebooks")
            ok("ebooks categories", type(cats) == "table" and #cats >= 20,
               cats and #cats)

            -- the story category: resolve its id, list its books
            local info = Api.categoryInfo("ebooks", "story")
            local cat_id
            for _, inp in ipairs(((info or {}).action or {}).inputs or {}) do
                if inp.key == "categoryId" then cat_id = inp.value end
            end
            ok("categoryInfo: categoryId", cat_id ~= nil, cat_id)

            -- a level-2 node resolves through its long_slug (the bare
            -- segment 404s), and a door's root through flex/<lvl> itself
            local function catIdOf(slug)
                local rec = Api.categoryInfo("ebooks", slug)
                for _, i in ipairs(((type(rec) == "table" and rec.action) or {}).inputs or {}) do
                    if i.key == "categoryId" then return i.value end
                end
            end
            local child_cid, root_cid = catIdOf("myth-iran"), catIdOf(nil)
            ok("categoryInfo: long_slug child", tostring(child_cid) == "108", tostring(child_cid))
            ok("categoryInfo: root", tostring(root_cid) == "1", tostring(root_cid))

            if cat_id then
                local rows, berr, total = Api.listBook({
                    categoryId = tostring(cat_id), order = "BESTSELLER", page = 1,
                }, 60)
                local list = rows and List.fromList(rows, total)
                ok("listBook page 1", list and #list.items == 30, (list and #list.items or berr))
                ok("listBook total", total ~= nil and total >= 30, total)
            end

            section("live — the whole chain")

            -- the early receive: a one-byte probe of the chain, hop2 without
            -- Authorization.  The probe may answer 400 — a cold signature is
            -- the expected first answer; what matters is that it ran.
            local wok, wnote = Api.warmup("1721ff2d-b4a8-43ca-82f2-397ad110c82e", 20)
            ok("warmup ran", wok == true, tostring(wnote))

            local recv, rerr = Api.receive("1721ff2d-b4a8-43ca-82f2-397ad110c82e", nil, 120)
            local r0 = recv and recv[1]
            ok("receive", r0 and r0.download_password ~= nil,
               (r0 and r0.state or rerr))

            if r0 and r0.download_password then
                os.execute("mkdir -p /tmp/fid_smoke_out")
                -- the link preparation: hop1 → Location, then the one-byte
                -- probe — warm answers 200/206, cold answers 400
                local loc, lerr = Api.cdnLocation(r0.download_link, 60)
                ok("cdnLocation", loc ~= nil, tostring(lerr))
                if loc then
                    local st, perr = Api.probeCDN(loc, 30)
                    ok("probeCDN answered", st ~= nil, tostring(st or perr))
                end

                -- a direct url (a cover) has no 302: the body answers on
                -- hop1 and must land in the file
                local ctarget = "/tmp/fid_smoke_out/cover_direct.jpg"
                os.remove(ctarget)
                local cover_url = "https://cdn.fidibo.com/phoenixpub/content/"
                    .. "1721ff2d-b4a8-43ca-82f2-397ad110c82e/"
                    .. "add5b345-b228-48cf-872f-d8f37de377bd.jpg"
                local cres = Api.downloadTo(cover_url, ctarget, 60)
                ok("downloadTo direct url", (cres.bytes or 0) > 1000, tostring(cres.error or cres.bytes))
                if cres.bytes and cres.bytes > 0 then
                    local cf = io.open(ctarget, "rb")
                    local head = cf and cf:read(3) or ""
                    if cf then cf:close() end
                    ok("direct url is a jpeg", head:byte(1) == 255, head:byte(1))
                end

                local target = "/tmp/fid_smoke_out/azadaran.epub"
                os.remove(target)
                local item = {
                    id = 906,
                    uuid = "1721ff2d-b4a8-43ca-82f2-397ad110c82e",
                    title = "عزاداران بَیَل",
                    author = "غلامحسین ساعدی",
                    cover = "https://cdn.fidibo.com/phoenixpub/content/"
                         .. "1721ff2d-b4a8-43ca-82f2-397ad110c82e/"
                         .. "add5b345-b228-48cf-872f-d8f37de377bd.jpg",
                }
                -- no_warmup: the readiness loop is tested by cdnLocation /
                -- probeCDN above; here the suite must not sit through a cold
                -- window if this book's signature happens to be one
                local res = Download._fetchAndDecrypt(item, target, { no_warmup = true })
                ok("fetchAndDecrypt", res and res.path ~= nil,
                   res and (res.error or tostring(res.sections)))
                if res and res.path then
                    ok("sections decrypted", res.sections == 27, res.sections)
                    local first = sh("unzip -p " .. q(target) .. " 'OEBPS/Text/Section.xhtml'")
                    local expect = readfile(HERE .. "/vectors/section.expected")
                    ok("first section == python's decryption", first == expect,
                       ("%d vs %d bytes"):format(#first, expect and #expect or -1))
                end
            end
        end
    end
end

--------------------------------------------------------------- summary

print(string.format("\n%d ok, %d fail, %d skipped", pass, fail, skipped))
os.exit(fail == 0 and 0 or 1)