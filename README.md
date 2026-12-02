# GravityBar

GravityBar is a macOS menu bar app for switching Google Antigravity accounts and checking model quotas. It stores saved credentials in macOS Keychain and includes an optional CLI and status bar extension for the standalone Antigravity IDE.

[Download for Mac](https://github.com/Recoba86/GravityBar/releases/latest) · [فارسی](#فارسی)

## Install on Mac

Requires **Apple Silicon** and **macOS 13 or later**.

1. Download `GravityBar-macOS-arm64.dmg` from [Releases](https://github.com/Recoba86/GravityBar/releases/latest).
2. Open the disk image and drag GravityBar into Applications. When upgrading, quit GravityBar first and choose **Replace** when prompted.
3. Open GravityBar, then click its menu bar icon or press `⌥⌘A`. Use **Add New Account** to save an Antigravity session.

The app is ad-hoc signed. macOS may require confirmation on first launch. [Apple’s instructions](https://support.apple.com/en-us/102445)

## Checking quotas

Install Google's [Antigravity CLI](https://antigravity.google/docs/cli/tutorial/) and run `agy --version` to verify it. Google's installer places it in `~/.local/bin/agy` by default. GravityBar also checks `~/.gemini/bin/agy` and other common install paths.

The macOS menu immediately shows each account's last successful quota and when it was checked. GravityBar checks at startup and about every five minutes while running. Each account updates as its result arrives. Select **Check** to start a check when one isn't already running. A failed check shows an account-specific error and keeps the last successful result.

GravityBar runs the official Antigravity CLI (`agy -p /quota`) in a temporary profile for each saved account, with a six-second pause between accounts. Google documents `/quota` and permits running the unmodified CLI through supported interfaces. Google's documentation does not specifically address GravityBar's use of temporary profiles with saved credentials. [Antigravity quota documentation](https://antigravity.google/docs/cli/commands/usage/) · [Antigravity terms](https://antigravity.google/terms)

### Build from source

Building the macOS app requires Xcode Command Line Tools.

```sh
git clone https://github.com/Recoba86/GravityBar.git
cd GravityBar
./build_app.sh
```

Run `./install.sh` to build and install the app, set up the `gravitybar` CLI, and register the extension in existing Antigravity IDE profiles. The installer and optional GravityBar CLI require Python 3.

## فارسی

گرویتی‌بار یک برنامهٔ نوار منوی مک برای جابه‌جایی میان حساب‌های گوگل آنتی‌گرویتی و مشاهدهٔ سهمیهٔ مدل‌هاست. اطلاعات ورود حساب‌های ذخیره‌شده در کی‌چین مک نگهداری می‌شود.

### نصب روی مک

به مک با تراشهٔ اپل سیلیکون و نسخهٔ ۱۳ یا جدیدتر سیستم‌عامل نیاز دارد.

1. فایل نصب مک را از [صفحهٔ انتشارها](https://github.com/Recoba86/GravityBar/releases/latest) دانلود کنید.
2. فایل را باز کنید و برنامه را به پوشهٔ برنامه‌ها بکشید. برای ارتقا، ابتدا گرویتی‌بار را ببندید و در صورت نمایش پیام، گزینهٔ **Replace** را بزنید.
3. گرویتی‌بار را باز کنید. از آیکون نوار منو یا میان‌بر <kbd>⌥⌘A</kbd> استفاده کنید و حساب خود را اضافه کنید.

ممکن است مک در اولین اجرا از شما تأیید بخواهد. [راهنمای اپل](https://support.apple.com/en-us/102445)

### بررسی سهمیه

برای بررسی سهمیه، [ابزار خط فرمان رسمی آنتی‌گرویتی](https://antigravity.google/docs/cli/tutorial/) را نصب کنید و با دستور `agy --version` از نصب آن مطمئن شوید. مسیر پیش‌فرض نصب گوگل `~/.local/bin/agy` است. گرویتی‌بار مسیرهای رایج دیگری از جمله `~/.gemini/bin/agy` را هم بررسی می‌کند.

منوی مک آخرین سهمیهٔ معتبر و زمان بررسی هر حساب را بلافاصله نشان می‌دهد. گرویتی‌بار هنگام اجرا و سپس حدود هر پنج دقیقه سهمیه‌ها را بررسی می‌کند. نتیجهٔ هر حساب به‌محض دریافت نمایش داده می‌شود. اگر بررسی‌ای در حال اجرا نیست، با دکمهٔ **Check** می‌توانید همان لحظه بررسی را شروع کنید. هنگام خطا، پیام مربوط به همان حساب و آخرین نتیجهٔ معتبرش نمایش داده می‌شود.

گرویتی‌بار فرمان رسمی `agy -p /quota` را برای هر حساب در یک پروفایل موقت اجرا می‌کند و بین حساب‌ها شش ثانیه مکث می‌کند. گوگل این فرمان را مستند کرده و اجرای ابزار دست‌نخورده را از طریق رابط‌های پشتیبانی‌شده مجاز می‌داند. مستندات گوگل مشخصاً به روش گرویتی‌بار برای استفاده از اطلاعات ورود ذخیره‌شده در پروفایل موقت نمی‌پردازد. [مستندات سهمیه](https://antigravity.google/docs/cli/commands/usage/) · [شرایط آنتی‌گرویتی](https://antigravity.google/terms)

برای ساخت از روی کد منبع، دستور ساخت بخش انگلیسی را اجرا کنید.

## License

[MIT License](LICENSE) · Copyright (c) 2026 Recoba86
