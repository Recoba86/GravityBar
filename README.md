# GravityBar

Switch between Google Antigravity accounts and Codex CLI profiles from the macOS menu bar. Check remaining usage and reset times, or sync your selected Codex profile with T3 Code.

GravityBar stores saved Antigravity credentials in macOS Keychain. Codex CLI manages its own sign-in. The optional GravityBar CLI and IDE extension support Antigravity.

[Download for Mac](https://github.com/Recoba86/GravityBar/releases/latest) · [فارسی](#فارسی)

## Install on Mac

Requires **Apple Silicon** and **macOS 13 or later**.

1. Download `GravityBar-macOS-arm64.dmg` from [Releases](https://github.com/Recoba86/GravityBar/releases/latest).
2. Open the disk image and drag GravityBar into Applications. When upgrading, quit GravityBar first and choose **Replace** when prompted.
3. Open GravityBar, then click its menu bar icon or press `⌥⌘A`. Choose **Antigravity** or [**Codex**](#codex), then **Add Account**. If you already use Codex CLI, your current login appears in the Codex tab.

To verify the download, save both release files in the same folder and run `shasum -a 256 -c SHA256SUMS.txt` there.

The app is ad-hoc signed. macOS may require confirmation on first launch. [Apple’s instructions](https://support.apple.com/en-us/102445)

## Codex

Install the [official Codex CLI](https://developers.openai.com/codex/cli/) and select **Codex** in GravityBar. Each additional account gets its own Codex home. Signing in or cancelling leaves existing profiles intact. Tested with Codex CLI 0.180.0.

### Add an account

Choose **Add Account** if you already have a profile, then pick a sign-in method.

- **Sign In with Browser** generates a link. Choose **Open Browser** or **Copy Link** to sign in with your own account in another browser profile on this Mac. Leave GravityBar running. The CLI handles the local callback automatically.
- **Use Another Device** displays a verification address and a one-time code. Open the address on your own device and enter the code on OpenAI’s site. Device sign-in must be enabled for your account and workspace.

### Switch accounts and check usage

- Choose **Switch** on a saved account, then **Open Codex** to start it in Terminal. GravityBar remembers the selection after restart. Running CLI sessions and a plain `codex` command keep their own configuration.
- Choose **Refresh** to check plans, remaining usage and reset times for all accounts. GravityBar checks two profiles at a time, starting with the selected one. You can switch as soon as a profile is verified. Reopening the menu or tab rechecks successful results after five minutes and failed checks after 30 seconds.
- By default, the menu bar displays live weekly (`7d`) remaining percentages for both your active Antigravity account and your active Codex account (**Weekly %**). You can switch to **Dual Bars**, **Single %**, or **Icon Only** in **Settings**.
- **Settings → Auto-start 5h Codex timer** is off by default. When enabled, GravityBar sends a short ephemeral read-only prompt through the official `codex exec` CLI when a ChatGPT Codex account's 5-hour window is 100% idle (with weekly quota left), at most once every five hours per account, including across restarts.
- Enable **Sync with T3 Code** to apply the current selection and future switches to the local built-in Codex provider. GravityBar updates only its **Config folder** in `~/.t3/userdata/settings.json`. Leave **Account folder** blank so Codex uses the login and config from the same profile. Additional providers retain their own settings. T3 reloads the provider for new sessions. A running thread may keep its old account and history is separate between homes. Turning sync off restores the previous folder. If the provider changed elsewhere or became unavailable, GravityBar warns you. You can turn off sync locally and keep the external settings intact.

To run the selected account in your current directory, use the launcher below. It forwards extra CLI arguments.

```sh
/Applications/GravityBar.app/Contents/MacOS/GravityBar --codex
```

Additional profiles live in `~/Library/Application Support/GravityBar/CodexProfiles`. Codex manages authentication, history and settings separately in each home. GravityBar keeps the profile IDs, selection and original home path in its index. Treat the profile folders as private.

Keep sign-in links and codes private. GravityBar never asks you to paste a callback URL or token. **Cancel** ends a pending sign-in. [Codex authentication guide](https://developers.openai.com/codex/auth/)

## Checking Antigravity quotas

Install Google's [Antigravity CLI](https://antigravity.google/docs/cli/tutorial/) and run `agy --version` to verify it. Google's installer places it in `~/.local/bin/agy` by default. GravityBar also checks `~/.gemini/bin/agy` and other common install paths.

The macOS menu shows saved accounts in a two-column grid with each account's 5h and 7d Gemini quotas and the time left until each reset, and supports sorting by **Best**, **Weekly**, **Reset**, **Active**, or **A–Z** (with pinned accounts first). **Best** puts usable Pro and Ultra accounts first, then the soonest weekly reset; the **Best** button suggests an account by the same rule and shows why. The menu beside the sort options filters the grid to **Ultra**, **Pro**, or **Basic** accounts. Cards show the name you gave an account, or its email. Point at a time left to see the exact reset time. **Reset** puts the account whose weekly quota resets soonest first, so you can use it before it renews; used-up accounts go last. Each card shows a colored plan tag detected automatically from the official Antigravity CLI (`plan_tier` via `statusLine`, falling back to reported models): **Ultra** (including **Ultra 5x** and **Ultra 20x** when reported), **Pro**, **Pro Trial**, and **Basic**/**Free**. If the CLI reports only generic **Ultra**, you can choose **Ultra 5x** or **Ultra 20x** manually from the plan menu in the card details or in Manage Accounts. A plan you set replaces the detected tag. Select a card to view all model pools, exact remaining percentages, exact reset times, the last-checked time, and any account-specific error. GravityBar checks at startup and about every five minutes while running, updating each account as its result arrives. Select **Check** to start a check when one isn't already running. A failed check keeps the last successful result.

GravityBar runs the official Antigravity CLI (`agy -p /quota`) in a temporary profile for each saved account, with a six-second pause between accounts. Google documents `/quota` and permits running the unmodified CLI through supported interfaces. Google's documentation does not specifically address GravityBar's use of temporary profiles with saved credentials. [Antigravity quota documentation](https://antigravity.google/docs/cli/commands/usage/) · [Antigravity terms](https://antigravity.google/terms)

**Settings → Unused weekly quota alerts** notifies you once per weekly window when an account still has at least half its weekly Gemini quota and resets within 24 hours.

### Optional Gemini timer

**Settings → Auto-start weekly Gemini timer** is off by default. When enabled, automatic and manual checks can send a short prompt through the official CLI to each saved account only when the five-hour timer is idle and both the five-hour and weekly Gemini quotas are exactly 100% before rounding. The prompt uses Gemini 4 Hydrogen (Low) and consumes quota. GravityBar limits attempts to one per account every five hours, including across restarts, and checks the reported reset time again after a response. The latest attempt appears in Settings.

Google controls quota renewal. A prompt cannot replenish exhausted quota or override the weekly limit. Google documents [headless CLI use](https://antigravity.google/docs/cli/headless/) but does not explicitly approve automated timer prompts across accounts or guarantee that a prompt starts the timer.

### Build from source

Building the macOS app requires Xcode Command Line Tools.

```sh
git clone https://github.com/Recoba86/GravityBar.git
cd GravityBar
./build_app.sh
```

Run `./tests/test_codex.sh` to check the Codex integration with a local fixture. The tests use no live account.

Run `./install.sh` to build and install the app, set up the `gravitybar` CLI, and register the extension in existing Antigravity IDE profiles. The installer and optional GravityBar CLI require Python 3.

## فارسی

با گرویتی‌بار از نوار منوی مک بین حساب‌های آنتی‌گرویتی و Codex جابه‌جا شوید، سهمیه و زمان بازنشانی آن را ببینید و در صورت تمایل حساب انتخاب‌شدهٔ Codex را با T3 Code همگام کنید.

اطلاعات ورود آنتی‌گرویتی در کی‌چین مک ذخیره می‌شود و مدیریت ورود به Codex بر عهدهٔ ابزار رسمی خودش است.

### نصب روی مک

به مک با تراشهٔ اپل سیلیکون و نسخهٔ ۱۳ یا جدیدتر سیستم‌عامل نیاز دارد.

1. فایل نصب مک را از [صفحهٔ انتشارها](https://github.com/Recoba86/GravityBar/releases/latest) دانلود کنید.
2. فایل را باز کنید و برنامه را به پوشهٔ برنامه‌ها بکشید. برای ارتقا، ابتدا گرویتی‌بار را ببندید و در صورت نمایش پیام، گزینهٔ **Replace** را بزنید.
3. گرویتی‌بار را باز کنید. از آیکون نوار منو یا میان‌بر <kbd>⌥⌘A</kbd> استفاده کنید. تب **Antigravity** یا **Codex** را انتخاب کنید و برای افزودن حساب روی **Add Account** بزنید. اگر قبلاً وارد Codex CLI شده باشید، حساب فعلی در تب **Codex** نمایش داده می‌شود.

برای بررسی صحت دانلود، هر دو فایل انتشار را در یک پوشه ذخیره کنید و دستور زیر را در همان پوشه اجرا کنید.

```sh
shasum -a 256 -c SHA256SUMS.txt
```

ممکن است مک در اولین اجرا از شما تأیید بخواهد. [راهنمای اپل](https://support.apple.com/en-us/102445)

### مدیریت حساب‌های Codex

پس از نصب [ابزار رسمی Codex](https://developers.openai.com/codex/cli/)، تب **Codex** را انتخاب کنید. حساب فعلی به‌صورت خودکار نمایش داده می‌شود. با **Add Account** هر حساب جدید را در پروفایل جداگانه‌ای اضافه کنید.

با **Refresh** می‌توانید پلن، سهمیه و زمان ریست همهٔ حساب‌ها را بررسی کنید. گرویتی‌بار هر بار تا دو حساب را هم‌زمان بررسی می‌کند و از حساب انتخاب‌شده شروع می‌کند. به‌محض تأیید حساب، می‌توانید حتی حین دریافت سهمیه به آن سوییچ کنید. با باز کردن دوبارهٔ منو یا تب، نتایج موفق پس از پنج دقیقه و موارد ناموفق پس از ۳۰ ثانیه دوباره بررسی می‌شوند. به‌صورت پیش‌فرض نوار منو درصد باقی‌ماندهٔ سهمیهٔ هفتگی (`7d`) حساب فعال آنتی‌گرویتی و حساب فعال Codex را کنار هم نمایش می‌دهد (**Weekly %**)، و در **Settings** می‌توانید گزینهٔ اختیاری **Auto-start 5h Codex timer** را فعال کنید تا برای حساب‌های ChatGPT که پنجرهٔ پنج‌ساعته‌شان ۱۰۰٪ و بیکار است (با سهمیهٔ هفتگی باقی‌مانده)، حداکثر یک بار در هر پنج ساعت یک پیام کوتاه موقت (`--ephemeral`) با `codex exec` ارسال شود.

- برای ورود روی همین مک، **Sign In with Browser** را بزنید. با **Open Browser** صفحهٔ ورود را باز کنید یا با **Copy Link** لینک را در پروفایل دیگری از مرورگر خودتان باز کنید. گرویتی‌بار را باز نگه دارید تا ورود خودکار تکمیل شود.
- برای ورود از دستگاه دیگر خودتان، **Use Another Device** را بزنید. نشانی نمایش‌داده‌شده را روی آن دستگاه باز کنید و کد یک‌بارمصرف را در سایت OpenAI وارد کنید. این قابلیت باید برای حساب و فضای کاری شما فعال باشد.
- کنار حساب موردنظر **Switch** را بزنید، سپس با **Open Codex** آن را در ترمینال باز کنید. انتخاب شما بعد از بستن برنامه هم حفظ می‌شود. نشست‌های باز و اجرای مستقیم دستور `codex` تنظیمات خودشان را حفظ می‌کنند. برای اجرای حساب انتخاب‌شده در پوشهٔ جاری، از دستور بخش انگلیسی استفاده کنید.
- با روشن کردن **Sync with T3 Code** حساب انتخاب‌شده در سرویس اصلی Codex در T3 Code هم اعمال می‌شود. سپس هر بار که **Switch** را می‌زنید، گرویتی‌بار مسیر **Config folder** همین سرویس را تغییر می‌دهد. فیلد **Account folder** را خالی بگذارید تا اطلاعات ورود از همان پروفایل خوانده شود. برای اطمینان از استفاده از حساب جدید، گفت‌وگوی تازه‌ای باز کنید. سرویس‌های دیگر تغییر نمی‌کنند. خاموش کردن این گزینه مسیر قبلی را برمی‌گرداند. اگر تنظیمات سرویس جای دیگری عوض شده باشد یا در دسترس نباشد، می‌توانید همگام‌سازی را در گرویتی‌بار خاموش کنید و تنظیمات T3 Code دست‌نخورده می‌ماند.

لینک و کد ورود را در اختیار دیگران نگذارید. نیازی به وارد کردن لینک بازگشت یا توکن در برنامه نیست. با **Cancel** می‌توانید ورود را لغو کنید.

### بررسی سهمیهٔ آنتی‌گرویتی

برای بررسی سهمیه، [ابزار خط فرمان رسمی آنتی‌گرویتی](https://antigravity.google/docs/cli/tutorial/) را نصب کنید و با دستور `agy --version` از نصب آن مطمئن شوید. مسیر پیش‌فرض نصب گوگل `~/.local/bin/agy` است. گرویتی‌بار مسیرهای رایج دیگری از جمله `~/.gemini/bin/agy` را هم بررسی می‌کند.

منوی مک حساب‌های ذخیره‌شده را در یک چیدمان دو ستونه همراه با سهمیهٔ پنج‌ساعته (`5h`) و هفتگی (`7d`) Gemini نشان می‌دهد و امکان مرتب‌سازی بر اساس **Best**، **Weekly**، **Reset**، **Active** یا **A–Z** (با اولویت حساب‌های پین‌شده) را دارد. دکمه و مرتب‌سازی **Best** اول حساب‌های Pro و Ultra قابل‌استفاده و بعد زودترین ریست هفتگی را در نظر می‌گیرند. با منوی کنار مرتب‌سازی می‌توانید فقط حساب‌های **Ultra**، **Pro** یا **Basic** را ببینید. روی کارت، نامی که به حساب داده‌اید یا ایمیل آن نوشته می‌شود. اگر دست‌کم نیمی از سهمیهٔ هفتگی حسابی مانده باشد و کمتر از ۲۴ ساعت تا ریست آن باقی باشد، یک اعلان دریافت می‌کنید (**Unused weekly quota alerts** در تنظیمات). کنار هر سهمیه زمان مانده تا ریست دیده می‌شود و با بردن نشانگر روی آن، زمان دقیق ریست نمایش داده می‌شود. **Reset** حسابی را اول می‌آورد که سهمیهٔ هفتگی‌اش زودتر ریست می‌شود تا زودتر مصرفش کنید؛ حساب‌های تمام‌شده آخر می‌آیند. هر کارت یک برچسب رنگی دارد که به‌صورت خودکار از طریق ابزار رسمی آنتی‌گرویتی (`plan_tier` در `statusLine`) شناسایی می‌شود: **Ultra** (و در صورت گزارش شدن، **Ultra 5x** یا **Ultra 20x**)، **Pro**، **Pro Trial** و **Basic**/**Free**. اگر CLI فقط **Ultra** گزارش کند، می‌توانید از منوی پلن در جزئیات کارت یا Manage Accounts گزینهٔ **Ultra 5x** یا **Ultra 20x** را دستی انتخاب کنید. پلن انتخابی شما جای برچسب خودکار را می‌گیرد. با کلیک روی هر کارت، جزئیات همهٔ مدل‌ها، درصد دقیق باقی‌مانده، زمان آخرین بررسی و خطای احتمالی همان حساب نمایش داده می‌شود. گرویتی‌بار هنگام اجرا و سپس حدود هر پنج دقیقه سهمیه‌ها را بررسی می‌کند و نتیجهٔ هر حساب به‌محض دریافت نمایش داده می‌شود. اگر بررسی‌ای در حال اجرا نیست، با دکمهٔ **Check** می‌توانید همان لحظه بررسی را شروع کنید. هنگام خطا، آخرین نتیجهٔ معتبر حفظ می‌شود.

گرویتی‌بار فرمان رسمی `agy -p /quota` را برای هر حساب در یک پروفایل موقت اجرا می‌کند و بین حساب‌ها شش ثانیه مکث می‌کند. گوگل این فرمان را مستند کرده و اجرای ابزار دست‌نخورده را از طریق رابط‌های پشتیبانی‌شده مجاز می‌داند. مستندات گوگل مشخصاً به روش گرویتی‌بار برای استفاده از اطلاعات ورود ذخیره‌شده در پروفایل موقت نمی‌پردازد. [مستندات سهمیه](https://antigravity.google/docs/cli/commands/usage/) · [شرایط آنتی‌گرویتی](https://antigravity.google/terms)

گزینهٔ **Auto-start weekly Gemini timer** در **Settings** به‌صورت پیش‌فرض خاموش است. با روشن کردن آن، هنگام بررسی خودکار یا دستی، فقط برای حسابی پیام کوتاه فرستاده می‌شود که تایمر پنج‌ساعته‌اش فعال نباشد و هر دو سهمیهٔ پنج‌ساعته و هفتگی Gemini قبل از گرد کردن دقیقاً ۱۰۰٪ باشند. این کار سهمیه مصرف می‌کند و هر پنج ساعت برای هر حساب حداکثر یک بار انجام می‌شود. نتیجهٔ آخرین تلاش در تنظیمات دیده می‌شود. گوگل شروع تایمر با پیام را تضمین نکرده و ارسال خودکار چنین پیام‌هایی برای چند حساب را صراحتاً تأیید نکرده است.

برای ساخت از روی کد منبع، دستور ساخت بخش انگلیسی را اجرا کنید.

## License

[MIT License](LICENSE) · Copyright (c) 2026 Recoba86
