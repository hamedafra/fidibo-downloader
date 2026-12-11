<h1 align="center">
  پلاگین فیدیبو برای KOReader<br>
  Fidibo Plugin for KOReader
</h1>

<p align="center">
  <a href="https://github.com/hamedafra/fidibo-downloader/releases/latest"><img src="https://img.shields.io/github/v/release/hamedafra/fidibo-downloader?style=flat-square&label=version" alt="Latest release"></a>
  <a href="https://github.com/hamedafra/fidibo-downloader/releases"><img src="https://img.shields.io/github/downloads/hamedafra/fidibo-downloader/total?style=flat-square&label=downloads" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/KOReader-Plugin-2E7D32?style=flat-square" alt="KOReader Plugin">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/hamedafra/fidibo-downloader?style=flat-square&label=license" alt="MIT License"></a>
</p>

<p align="center">
  <a href="#فارسی">فارسی</a> · <a href="#english">English</a>
</p>

<p align="center">
  <img src="screenshots/05-menu.png" width="420" alt="گزینه‌ی فیدیبو در منوی KOReader">
</p>

---

<div dir="rtl">

## فارسی

**پلاگین فیدیبو برای KOReader** یک پلاگین غیررسمی برای جستجو، مرور و دانلود کتاب‌های [فیدیبو](https://fidibo.com) (با فرمت **EPUB**) مستقیم از داخل **KOReader** است.

این پلاگین روی همه‌ی دستگاه‌هایی که KOReader اجرا می‌کنند — از جمله **Kindle**، **Kobo**، **PocketBook**، **اندروید** و **لینوکس** — کار می‌کند. برای دانلود کتاب‌ها کافی است با **حساب فیدیبوی خودتان** وارد شوید.

### امکانات

- **جستجو با کیبورد فارسی:** جستجو بر اساس عنوان، نویسنده یا موضوع با بارگذاری خودکار صفحه‌های بعدی.
- **فیدیبو پلاس:** تب فیدیبو پلاسِ خود اپ — همان لیست‌های منتخب (تازه‌های متنی، رمان‌های برتر، شنیدنی‌ها و…) — به‌عنوان منوی بومی.
- **دسته‌بندی‌ها:** درِ پنج‌گانه‌ی فیدیبو (کتاب الکترونیکی، صوتی، درسی، مجله، پادکست) و منوی کامل **دسته‌بندی‌ها** همراه با زیردسته‌ها، دریافت‌شده به‌صورت زنده از فیدیبو، با امکان تغییر ترتیب (پرفروش‌ترین‌ها، جدیدترین‌ها، تازه‌ها و…).
- **کتاب‌های من:** دسترسی به کتابخانه‌ی شخصی شما در فیدیبو در پنج بخش **کتاب‌های الکترونیکی**، **نخوانده‌ها**، **خوانده‌شده‌ها**، **علاقه‌مندی‌ها** و **فیدیبو پلاس**.
- **صفحه‌ی مشخصات کتاب:** نمایش جلد، نویسنده، ناشر، قیمت و تخفیف، تاریخ نشر، تعداد صفحه و امتیاز. با لمس نام نویسنده آثار او جستجو می‌شود و با لمس جلد، تصویر آن تمام‌صفحه باز می‌شود.
- **دانلود با یک لمس:** دریافت کتاب از **فیدیبو پلاس** یا کتاب‌های خریداری‌شده — فایل zip رمزگشایی می‌شود (سکشن‌های متنِ AES با کلیدِ باز شده از `download_password`) و جلد، در صورت نداشتن، داخل فایل قرار می‌گیرد (قابل خاموش کردن در تنظیمات).
- **شناسه‌ی دستگاه:** هر نصب یک `Device-Uuid` یکتا برای خود می‌سازد — چون لاگین دوباره روی یک شناسه، نشست قبلی‌اش را باطل می‌کند — و توکن ۷ روزه با refresh-token خودکار تمدید می‌شود.
- **تنظیمات کاربردی:** انتخاب پوشه‌ی دانلود با مرورگر فایل داخلی KOReader، تعیین تعداد کتاب در هر صفحه، نمایش یا مخفی کردن جلد، پرسیدن قبل از باز کردن کتاب و پاک‌سازی حافظه‌ی نهان (Cache).
- **سازگار با همه‌ی دستگاه‌ها:** پشتیبانی از صفحات لمسی و دستگاه‌های دکمه‌دار (D-Pad) و بدون نیاز به ابزار یا کتابخانه‌ی جانبی (در صورت نبود `libcrypto` از پیاده‌سازی داخلی Lua استفاده می‌شود).

### نصب

1. آخرین نسخه (`fidibo.koplugin-*.zip`) را از صفحه‌ی **[Releases](https://github.com/hamedafra/fidibo-downloader/releases/latest)** دانلود کنید.
2. فایل فشرده را unzip کنید و پوشه‌ی `fidibo.koplugin` را در پوشه‌ی `koreader/plugins` دستگاه خود کپی کنید.

   | دستگاه | مسیر معمول پوشه‌ی پلاگین‌ها |
   |---|---|
   | **Kindle** | `/mnt/us/koreader/plugins/` |
   | **Kobo** | `.adds/koreader/plugins/` |
   | **Android** | `/sdcard/koreader/plugins/` |
   | **PocketBook** | `applications/koreader/plugins/` |
   | **Linux / macOS** | `~/.config/koreader/plugins/` |

3. **KOReader** را ریستارت کنید (ببندید و دوباره باز کنید).
4. در صفحه‌ی مرورگر فایل (File Browser)، از منوی بالا به بخش **جستجو (آیکون ذره‌بین)** بروید و گزینه‌ی **فیدیبو** را انتخاب کنید:

<p align="center">
  <img src="screenshots/05-menu.png" width="380" alt="گزینه‌ی فیدیبو در منوی جستجوی KOReader">
</p>

### ورود به حساب کاربری

برای جستجو و مرور دسته‌بندی‌ها نیازی به ورود نیست. برای دسترسی به **کتاب‌های من**، **فیدیبو پلاس** و **دانلود کتاب‌ها**، یک بار از مسیر **فیدیبو ← ورود به فیدیبو** با شماره موبایل و رمز عبور حساب فیدیبوی خودتان وارد شوید. قالب نام‌کاربری که API فیدیبو می‌خواهد (`98-` به‌همراه ده رقم) خود پلاگین از هر شکلی که شماره را تایپ کنید می‌سازد.

> اطلاعات ورود فقط به‌صورت محلی روی خود دستگاه شما (در پوشه‌ی تنظیمات KOReader) ذخیره می‌شود و به هیچ سرور دیگری ارسال نمی‌شود. هر نصب هم یک شناسه‌ی دستگاه (`Device-Uuid`) یکتا می‌سازد که فقط برای همین نصب است.

### پرسش‌های رایج

<details>
<summary><b>چرا گزینه‌ی «فیدیبو» در منوی KOReader دیده نمی‌شود؟</b></summary>

- منوی فیدیبو فقط در **مرورگر فایل (File Browser)** نمایش داده می‌شود و وقتی داخل یک کتاب هستید در منو نیست.
- مطمئن شوید پوشه‌ی پلاگین یک لایه اضافه نداشته باشد؛ فایل `main.lua` باید دقیقاً در مسیر `koreader/plugins/fidibo.koplugin/main.lua` باشد.
</details>

<details>
<summary><b>کتاب‌های دانلودشده کجا ذخیره می‌شوند؟</b></summary>

به‌طور پیش‌فرض در پوشه‌ی `downloads/fidibo` در حافظه‌ی دستگاه ذخیره می‌شوند. از مسیر **فیدیبو ← تنظیمات ← پوشه‌ی دانلودها** می‌توانید هر پوشه‌ی دیگری را انتخاب کنید.
</details>

<details>
<summary><b>آیا کتاب‌های پولی را رایگان دانلود می‌کند؟</b></summary>

خیر. این پلاگین به حساب شخصی خودتان در فیدیبو وصل می‌شود؛ بنابراین فقط کتاب‌هایی را دانلود می‌کند که **خریداری کرده‌اید** یا در **اشتراک فیدیبو پلاس** شما قرار دارند.
</details>

<details>
<summary><b>آیا کتاب‌های صوتی پشتیبانی می‌شوند؟</b></summary>

کتاب‌های صوتی در «کتاب‌های من» و دسته‌بندی‌ها نمایش داده می‌شوند، اما KOReader مخصوص مطالعه‌ی کتاب‌های متنی (EPUB) است.
</details>

<details>
<summary><b>چطور به نسخه‌ی جدید آپدیت کنم؟</b></summary>

نسخه‌ی جدید را دانلود و unzip کنید، پوشه‌ی `fidibo.koplugin` را جایگزین پوشه‌ی قبلی در `koreader/plugins` کنید و KOReader را ریستارت کنید. تنظیمات و اطلاعات ورود شما حفظ می‌شود.
</details>

</div>

---

## English

**Fidibo Plugin for KOReader** is an unofficial plugin that lets you search, browse, and download Persian e-books (**EPUB**) from [Fidibo](https://fidibo.com) directly inside **KOReader**.

It works on any device running KOReader — including **Kindle**, **Kobo**, **PocketBook**, **Android**, and **Linux** — using your own Fidibo account.

### Features

- **Search with Persian keyboard:** Search by title, author, or topic with automatic pagination.
- **Fidibo Plus:** the app's own Fidibo Plus tab — its curated lists (new releases, top novels, listens, …) — as a native menu.
- **Categories:** Fidibo's five doors (e-books, audiobooks, education, magazines, podcasts) and the full **Categories** tree with subcategories fetched live from Fidibo, with configurable sort order (bestsellers, newest, recent, …).
- **My Library:** your personal Fidibo library across five tabs: E-books, Unread, Read, Favorites, and Fidibo Plus.
- **Book details:** cover, author, publisher, price & discount, publish date, page count and rating. Tap the author to search their books, or tap the cover to view it full screen.
- **One-tap download:** books from **Fidibo Plus** or your purchases — the saved zip is decrypted (its text sections are AES-CBC encrypted, the key unwrapped from `download_password`) and the cover is embedded when the file has none (toggleable in settings).
- **Device identity:** every install generates its own `Device-Uuid` — because logging in again on a known uuid invalidates the session that had it — and the 7-day token renews itself via the refresh token.
- **Self-contained & device-agnostic:** supports touch and D-Pad devices, with a pure-Lua cryptographic fallback when `libcrypto` is unavailable.

### Installation

1. Download the latest `fidibo.koplugin-*.zip` from the **[Releases page](https://github.com/hamedafra/fidibo-downloader/releases/latest)**.
2. Unzip it and copy the `fidibo.koplugin` folder into your device's `koreader/plugins` directory:

   | Device | Typical `plugins` path |
   |---|---|
   | **Kindle** | `/mnt/us/koreader/plugins/` |
   | **Kobo** | `.adds/koreader/plugins/` |
   | **Android** | `/sdcard/koreader/plugins/` |
   | **PocketBook** | `applications/koreader/plugins/` |
   | **Linux / macOS** | `~/.config/koreader/plugins/` |

3. Restart **KOReader**.
4. From KOReader's **File Browser**, open the top menu → **Search (magnifying glass icon)** → **فیدیبو** (Fidibo).
5. To view your library or download books, sign in once via **فیدیبو → ورود به فیدیبو** with your Fidibo phone number and password (stored locally on your device only).

---

<sub>Licensed under the [MIT License](LICENSE). This is an unofficial personal project and is not affiliated with, endorsed by, or sponsored by Fidibo.</sub>