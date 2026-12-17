--[[--
The Fidibo section scheme, in Lua.

The direct port of `harnesses/android/fidDecrypt.py`, reversed from
`com.fidibo.app` 3.32.8 (Flutter AOT) with dae and confirmed live with frida —
every constant below was seen in the binary and verified end-to-end against a
real book.  Everything is AES-128, PKCS#7 and base64: no native code.

Unlike Taaghche — which AES-wraps the whole epub as one blob — Fidibo saves a
**plain OEBPS zip**.  `container.xml`, the OPF, the css and the images are
plaintext; only the text sections are encrypted, one by one:

    1. receive → download_password            base64, one AES block
    2. serverPass = AES-128-ECB-Dec(blob, MASTER) − PKCS#7      -- 8 chars
    3. sectionKey = PREFIX .. serverPass                         -- 16 bytes
    4. per OEBPS/Text/*.xhtml:
         AES-CBC-Dec(sectionKey, IV) → strip zero pad → utf8
         → strip bidi/zero-width chars → trim → HEX-DECODE → XHTML

The master key, the prefix and the IV are **app-wide build constants** (the
master key is a bare literal at `libapp.so` file offset 0xc5fe2); `serverPass`
is the only per-book input, and it rides on the `/receive` answer.

@module fidibo.crypto.fidibo
]]

local backend = require("fidibo.crypto.backend")
local aes = backend.aes
local b64 = backend.b64

local M = {}

M.backend = backend

--------------------------------------------------------------- build constants

--- The key that unwraps `download_password` (decryptPassword in the app).
M.MASTER_KEY = "m4n0Ma!iDoF@r5Ha"
--- Glued in front of the serverPass to make the section key (decryptSection).
M.SECTION_PREFIX = "t@l&6S3!"
--- The fixed CBC IV (_decryptWithFlutterCrypto).
M.IV = "fedcba9876543210"

--- The bidi and zero-width characters Fidibo scrubs out of a section's hex
--- string before saving it.
M.SCRUB = {
    "\u{200F}", "\u{200E}", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}",
    "\u{2014}", "\u{2015}", "\u{2016}", "\u{2017}", "\u{200C}", "\u{200D}",
    "\u{2028}", "\u{2029}", "\u{202C}", "\u{202D}", "\u{202E}",
    "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
}

local function scrubUtf8(s)
    -- Strip each 3-byte UTF-8 sequence literally; Lua's `[...]` class is
    -- byte-level and would strip individual UTF-8 lead/continuation bytes.
    for _, ch in ipairs(M.SCRUB) do
        s = s:gsub(ch, "")
    end
    return s
end

function M.hex(s)
    return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

--- Hex string → bytes.
local function unhex(h)
    return (h:gsub("%x%x", function(p) return string.char(tonumber(p, 16)) end))
end
M.unhex = unhex

--------------------------------------------------------------- the chain

--- `download_password` (base64) → serverPass, via the master key.  One block,
--- PKCS#7 — the app's `decryptPassword`.
--@return string|nil serverPass, string|nil error
function M.unwrap(blob_b64)
    if type(blob_b64) ~= "string" then return nil, "blob must be a string" end
    local raw = b64.decode(blob_b64:gsub("%s", ""))
    if #raw == 0 or #raw % 16 ~= 0 then
        return nil, ("blob decodes to %d bytes (not a multiple of 16)"):format(#raw)
    end
    local ok, dec, err = pcall(aes.ecb_decrypt, M.MASTER_KEY, raw)
    if not ok then return nil, tostring(dec) end
    if not dec then return nil, err or "ECB decrypt failed" end
    local unpadded = aes.pkcs7_unpad(dec)
    -- A zero-padded variant has been seen in the wild; same fallback as the
    -- Python harness.
    if not unpadded then unpadded = (dec:gsub("%z+$", "")) end
    return unpadded
end

--- The 16-byte AES key a book's sections are encrypted with.
function M.sectionKey(serverPass)
    return M.SECTION_PREFIX .. serverPass
end

--- One encrypted section → its XHTML.  The decrypted plaintext is a HEX
--- STRING — the double decode (utf8, then hex) is the whole trick.
--@return string|nil xhtml, string|nil error
function M.decryptSection(ciphertext, key)
    if type(ciphertext) ~= "string" or #ciphertext == 0 then
        return nil, "empty section"
    end
    if type(key) ~= "string" or #key ~= 16 then
        return nil, ("section key must be 16 bytes, got %s"):format(
            tostring(type(key) == "string" and #key or type(key)))
    end
    -- The app truncates to whole blocks before decrypting.
    local n = #ciphertext - (#ciphertext % 16)
    if n == 0 then
        return nil, "section shorter than 16 bytes"
    end
    local cok, pt, err = pcall(aes.cbc_decrypt, key, M.IV, ciphertext:sub(1, n))
    if not cok then return nil, tostring(pt) end
    if not pt then return nil, err or "CBC decrypt failed" end
    pt = pt:gsub("%z+$", "")
    local text = scrubUtf8(pt)
    text = (text:gsub("^%s+", "")):gsub("%s+$", "")
    if #text == 0 or #text % 2 ~= 0 or text:find("[^%x]") then
        return nil, "decrypted text is not valid hex"
    end
    local ok, out = pcall(unhex, text)
    if not ok or not out or #out == 0 then return nil, "hex decode failed" end
    return out
end

--- True when a section is already plaintext XML/HTML and needs no decryption.
local function isPlaintextSection(s)
    if type(s) ~= "string" or #s == 0 then return false end
    -- Strip optional UTF-8 BOM before sniffing
    if s:sub(1, 3) == "\xEF\xBB\xBF" then s = s:sub(4) end
    return s:match("^%s*<%?xml") ~= nil
        or s:match("^%s*<![Dd][Oo][Cc][Tt][Yy][Pp][Ee]") ~= nil
        or s:match("^%s*<[Hh][Tt][Mm][Ll]") ~= nil
end

--- Decrypt every encrypted text section of an archive table
--- (`{ files = {name=content}, order = {…} }`, the shape `fidibo/epub` reads
--- and writes).  Returns the count decrypted and the first error, if any.
--@param archive table
--@param serverPass string
--@return number decrypted, string|nil first_error
function M.decryptArchive(archive, serverPass)
    if type(serverPass) ~= "string" then
        return 0, "serverPass must be a string"
    end
    local key = M.sectionKey(serverPass)
    if #key ~= 16 then
        return 0, ("section key must be 16 bytes, got %d"):format(#key)
    end
    local done, plain_count, first_err = 0, 0, nil
    for _, name in ipairs(archive.order) do
        if M.isEncodedPath(name) then
            local content = archive.files[name]
            if isPlaintextSection(content) then
                plain_count = plain_count + 1
            else
                local plain, err = M.decryptSection(content, key)
                if plain then
                    archive.files[name] = plain
                    done = done + 1
                elseif not first_err then
                    first_err = ("%s: %s"):format(name, tostring(err))
                end
            end
        end
    end
    if done == 0 and plain_count > 0 then
        return plain_count, nil
    end
    return done, first_err
end

--- The section matcher on its own (a path in, bool out), for the test harness.
--- `OEBPS/Text/…` or `EPUB/Text/…` ending in .xhtml / .xml / .html.
function M.isEncodedPath(name)
    if type(name) ~= "string" then return false end
    -- No `(A|B)` here: Lua patterns have no alternation — `|` is a literal.
    local in_text = name:match("^OEBPS/Text/") ~= nil or name:match("^EPUB/Text/") ~= nil
    return in_text and (name:match("%.x?html$") ~= nil or name:match("%.xml$") ~= nil)
end

return M