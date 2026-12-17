--[[--
The tree under «فیدیبو» in KOReader's main menu.

Registered unconditionally but only *shown* from the file browser (`not
ui.view`), the same guard zlibrary uses: inside the reader the menu belongs to
the reader, and a browse list there would be a second window stack to tear down.

The shape follows Fidibo's own app, whose nav bar is four tabs — خانه،
فیدیبو پلاس، دسته‌بندی، کتابخانۀ من.  The home tab is a storefront the plugin
has no use for; the other three are the middle of the menu, plus the search
box and the settings.

@module fidibo.part.menu
]]

local Config = require("fidibo.config")
local Store = require("fidibo.store")
local Backend = require("fidibo.crypto.backend")
local Login = require("fidibo.part.login")
local Search = require("fidibo.part.search")
local Browse = require("fidibo.part.browse")
local Library = require("fidibo.part.library")
local UI = require("fidibo.ui")
local logger = require("fidibo.log")

local M = {}

--------------------------------------------------------------- settings

--- A folder, chosen in KOReader's own path browser — the same `ui/downloadmgr`
--- zlibrary uses.
--@param on_done function(path)  called later, when the dialog is confirmed
local function pickDir(title, current, on_done)
    local DownloadMgr = require("ui/downloadmgr")
    local lfs = require("libs/libkoreader-lfs")

    local start = current
    if start and lfs.attributes(start, "mode") ~= "directory" then
        start = start:match("^(.*)/[^/]+$")
    end
    if not (start and lfs.attributes(start, "mode") == "directory") then
        start = (require("device").home or "/mnt/us")
    end

    DownloadMgr:new{
        title = title,
        onConfirm = function(path)
            if path and path ~= "" then on_done(path) end
        end,
    }:chooseDir(start)
end

local function perPageMenu(plugin, touch_menu)
    local rows = {}
    for _, n in ipairs({ 10, 15, 20, 25, 30 }) do
        rows[#rows + 1] = {
            text = tostring(n),
            checked_func = function() return Config.get("per_page") == n end,
            callback = function()
                Config.set("per_page", n)
                if touch_menu then touch_menu:updateItems() end
            end,
        }
    end
    return rows
end

local function clearCacheMenu(plugin)
    return {
        {
            text = "جلدها",
            callback = function()
                local n, bytes = Store.clearAll("cover")
                UI.info(("%d جلد (%s کیلوبایت) پاک شد."):format(n, tostring(math.floor(bytes / 1024))), 3)
            end,
        },
        {
            text = "دسته‌بندی‌ها و مشخصات کتاب‌ها",
            callback = function()
                local n, bytes = Store.clearAll("cache")
                UI.info(("%d پرونده (%s کیلوبایت) پاک شد."):format(n, tostring(math.floor(bytes / 1024))), 3)
            end,
        },
        {
            text = "هر دو",
            callback = function()
                local n, bytes = Store.clearAll()
                UI.info(("%d پرونده (%s کیلوبایت) پاک شد."):format(n, tostring(math.floor(bytes / 1024))), 3)
            end,
        },
    }
end

local function settingsMenu(plugin, touch_menu)
    local rows = {}

    rows[#rows + 1] = {
        text = "پوشه‌ی دانلودها",
        help_text_func = function() return Config.get("download_dir") end,
        keep_menu_open = false,
        callback = function()
            pickDir("انتخاب پوشه‌ی دانلودها",
                    Config.get("download_dir") or Config.DEFAULT_DOWNLOAD_DIR,
                    function(path)
                        Config.set("download_dir", path)
                        if touch_menu and touch_menu.updateItems then touch_menu:updateItems() end
                        UI.info("پوشه‌ی دانلودها:\n" .. path, 6)
                    end)
        end,
    }

    rows[#rows + 1] = {
        text = "کتاب در هر صفحه",
        sub_item_table = perPageMenu(plugin, touch_menu),
    }

    rows[#rows + 1] = {
        text = "نمایش جلد",
        checked_func = function() return Config.get("show_cover") end,
        callback = function()
            Config.set("show_cover", not Config.get("show_cover"))
            if touch_menu then touch_menu:updateItems() end
        end,
    }

    rows[#rows + 1] = {
        text = "جلد را در فایل بگذارد",
        help_text = "فیدیبو بعضی وقت‌ها جلد را در فایل ندارد؛ از CDN گرفته"
                    .. " و به فایل اضافه می‌شود",
        checked_func = function() return Config.get("cover_in_epub") ~= false end,
        callback = function()
            local v = Config.get("cover_in_epub") == false
            Config.set("cover_in_epub", v)
            if touch_menu then touch_menu:updateItems() end
        end,
    }

    rows[#rows + 1] = {
        text = "پرسیدن قبل از باز کردن کتاب",
        checked_func = function() return Config.get("ask_before_open") end,
        callback = function()
            Config.set("ask_before_open", not Config.get("ask_before_open"))
            if touch_menu then touch_menu:updateItems() end
        end,
    }

    rows[#rows + 1] = {
        text = "ثبت لاگ",
        help_text_func = function()
            return Config.get("verbose_log") and "روشن — هر درخواست" or "فقط خطاها"
        end,
        checked_func = function() return Config.get("verbose_log") end,
        callback = function()
            local v = not Config.get("verbose_log")
            Config.set("verbose_log", v)
            logger.setVerbose(v)
            if touch_menu then touch_menu:updateItems() end
        end,
    }

    rows[#rows + 1] = {
        text = "پاک‌سازی حافظه‌ی نهان",
        sub_item_table = clearCacheMenu(plugin),
        separator = true,
    }

    rows[#rows + 1] = {
        text = "شناسه‌ی دستگاه",
        help_text_func = function() return Config.deviceUUID() or "(هنوز ثبت نشده)" end,
        callback = function()
            UI.info("شناسه‌ی دستگاه در فیدیبو:\n" .. (Config.deviceUUID() or "—")
                .. "\n\nشماره‌ی سری این نصب:\n" .. Config.deviceSerial()
                .. "\n\nبا هر ورود دوباره روی یک شناسه، نشست قبلی باطل می‌شود."
                .. " اگر فیدیبو این دستگاه را از لیست دستگاه‌هایتان پاک کرد،"
                .. " یک بار از منو خارج و دوباره وارد شوید؛ شناسه تازه می‌گیرد.", 10)
        end,
    }

    rows[#rows + 1] = {
        text = "کریپتوگرافی",
        help_text = "فعال: " .. tostring(Backend.name),
        callback = function()
            UI.info("در حال اجرا: " .. tostring(Backend.name) .. "\n"
                .. "سریع‌ترین مسیری که روی این دستگاه پیدا شده استفاده می‌شود؛"
                .. " اگر libcrypto نباشد، AES خالص‌نویس‌شده در Lua اجرا می‌شود.", 8)
        end,
    }

    return rows
end

--------------------------------------------------------------- the tree

function M.addToMainMenu(plugin, menu_items)
    -- Only from the file browser; inside the reader the menu is the reader's.
    if plugin.ui and plugin.ui.view then return end

    local sub = {}
    local function add(entry)
        if entry.keep_menu_open == nil then entry.keep_menu_open = true end
        sub[#sub + 1] = entry
        return entry
    end

    local function rule(entry)
        entry.separator = true
        return entry
    end

    ---------------------------------------------------------- ورود

    rule(add{
        text_func = function()
            if Config.isSignedIn() then return "خروج از فیدیبو" end
            return "ورود به فیدیبو"
        end,
        help_text_func = function()
            if Config.isSignedIn() then
                return Config.get("contact")
            end
            return "برای دانلود کتاب باید وارد شوید"
        end,
        callback = function()
            if Config.isSignedIn() then
                UI.confirm("خارج شوید؟", "خروج", "بی‌خیال", function() Login.logout() end)
            else
                plugin:loginDialog()
            end
        end,
    })

    ---------------------------------------------------------- جستجو

    add{
        text = "جستجو",
        callback = function() Search.dialog(plugin) end,
    }

    ---------------------------------------------------------- فیدیبو پلاس

    add{
        text = "فیدیبو پلاس",
        callback = function() Browse.runPlus(plugin) end,
    }

    ---------------------------------------------------------- کتاب‌های من

    rule(add{
        text = "کتاب‌های من",
        help_text_func = function()
            for _, tab in ipairs(Library.tabs()) do
                if tab.key == Library.current() then return tab.title end
            end
            return nil
        end,
        keep_menu_open = false,
        sub_item_table_func = function() return Library.tabMenu(plugin) end,
    })

    ---------------------------------------------------------- دسته‌بندی‌ها

    rule(add{
        text = "دسته‌بندی‌ها",
        keep_menu_open = false,
        sub_item_table_func = function(touch_menu) return Browse.categoryMenu(plugin, touch_menu) end,
    })

    add{
        text = "ترتیب دسته‌ها",
        keep_menu_open = false,
        sub_item_table_func = function(touch_menu) return Browse.orderMenu(plugin, touch_menu) end,
    }

    ---------------------------------------------------------- تنظیمات

    add{
        text = "تنظیمات",
        keep_menu_open = false,
        sub_item_table_func = function(touch_menu) return settingsMenu(plugin, touch_menu) end,
    }

    menu_items.fidibo = {
        text = "فیدیبو",
        sorting_hint = "search",
        keep_menu_open = true,
        callback = function() Search.dialog(plugin) end,
        sub_item_table = sub,
    }

    return menu_items
end

return M