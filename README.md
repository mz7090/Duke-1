# Duke Dantalion — راهنمای نصب و استفاده (مرحله به مرحله)

## فایل‌های داخل این پکیج

| فایل | نقش |
|---|---|
| `RuleProfile.mqh` | تعریف قوانین هر Mode (شخصی / فاز۱ / فاز۲ / فاندد) |
| `StateStore.mqh` | ذخیره‌ی پایدار وضعیت حساب روی دیسک |
| `PropFirmGuard.mqh` | چک Daily Loss / Max Loss / Target / Consistency |
| `SMCEngine.mqh` | موتور اصلی ورود: Smart Money Concepts (Market Structure BOS/CHoCH + Order Block + FVG + Liquidity Sweep) روی سه تایم‌فریم |
| `TrendEngine.mqh` | فقط برای تشخیص جهت DXY داخل `CorrelationFilter.mqh` استفاده می‌شه (دیگه تو منطق ورود طلا نقشی نداره) |
| `MarketFilter.mqh` | فیلتر اسپرد، سشن، اخبار |
| `CorrelationFilter.mqh` | فیلتر همبستگی با DXY |
| `TradeLogger.mqh` | لاگ CSV هر معامله |
| `StatusPanel.mqh` | پنل بصری روی چارت |
| `DukeDantalion_Core.mq5` | فایل اصلی EA — همه‌چیز از اینجا اجرا می‌شه |
| `monte_carlo_analysis.py` | اسکریپت پایتون برای اعتبارسنجی آماری بعد از جمع‌آوری داده |

---

## مرحله ۱ — نصب فایل‌ها در متاتریدر

1. متاتریدر ۵ رو باز کن.
2. از منو بالا: `File` → `Open Data Folder`.
3. مسیر `MQL5/Experts/` رو باز کن و یه پوشه‌ی جدید بساز، مثلاً `DukeDantalion`.
4. تمام فایل‌های `.mqh` و فایل `DukeDantalion_Core.mq5` رو داخل همین پوشه کپی کن (فایل پایتون نیازی به کپی توی متاتریدر نداره، جدا نگهش دار).
5. برگرد به متاتریدر → `MetaEditor` رو باز کن (دکمه F4 یا از نوار ابزار).
6. توی MetaEditor، پنجره‌ی Navigator (سمت چپ) → `Experts` → `DukeDantalion` → دوبار کلیک روی `DukeDantalion_Core.mq5`.
7. دکمه‌ی `Compile` (یا F7) رو بزن.
8. پایین صفحه باید بنویسه: `0 errors, 0 warnings` (اگه خطا داد، متن دقیق خطا رو برام بفرست تا رفعش کنیم).

---

## مرحله ۲ — بک‌تست روی Strategy Tester (قبل از هر چیز، حتماً همینجا شروع کن)

1. توی متاتریدر: `View` → `Strategy Tester` (یا Ctrl+R).
2. تب `Expert Advisor`: `DukeDantalion_Core` رو انتخاب کن.
3. `Symbol`: XAUUSD (یا هر نمادی که می‌خوای).
4. `Period`: M1 (چون Execution Timeframe پیش‌فرض M1 هست).
5. `Date`: یه بازه‌ی حداقل ۲-۳ ماهه انتخاب کن.
6. `Model`: گزینه‌ی `Every tick based on real ticks` رو بزن (دقیق‌ترین حالت).
7. روی تب `Inputs` کلیک کن:
   - `InpAccountMode` = `MODE_PERSONAL` (برای تست اول، همیشه از شخصی شروع کن)
   - بقیه‌ی مقادیر رو فعلاً پیش‌فرض بذار
8. `Start` رو بزن.
9. برای دیدن ویژوال (شبیه Soft4FX): قبل از Start، تیک `Visual Mode` رو بزن — این‌جوری می‌تونی لحظه‌به‌لحظه ورود/خروج و پنل وضعیت روی چارت رو ببینی.

---

## مرحله ۳ — بررسی نتیجه‌ی بک‌تست

بعد از پایان تست:
- تب `Results` → لیست معاملات
- تب `Graph` → منحنی equity
- تب `Journal` → اگه EA چیزی Print کرده (مثلاً خطای retry سفارش) اینجا می‌بینی

اگه دیدی EA اصلاً معامله باز نکرد، احتمالاً `InpMinConfluenceScore` (پیش‌فرض ۶۵) خیلی سخت‌گیرانه‌س یا فیلتر DXY فعاله ولی بروکرت نماد DXY نداره — این دومی مشکلی نیست، فقط لاگ `Print` می‌کنه و فیلتر خودکار غیرفعال می‌شه.

---

## مرحله ۴ — تست حالت پراپ‌فرم (چالش FundedNext)

1. برگرد به تب `Inputs`.
2. `InpAccountMode` رو بذار روی `MODE_PROP_PHASE1`.
3. `Start` بزن.
4. توی Visual Mode، پنل چارت باید نشون بده: نوار Daily Loss، نوار Target Progress، و اگه به هر کدوم برسه، `Guard` قرمز می‌شه و پیام مربوطه رو نشون می‌ده (مثلاً `BLOCKED: Daily Loss Limit reached`).

**نکته‌ی مهم:** توی این تست، هیچ Inputـی برای درصد Daily Loss/Max Loss نمی‌بینی چون این اعداد برای پراپ‌فرم عمداً قفل‌شده‌ن (مستقیم توی `RuleProfile.mqh` هاردکد شدن) تا اشتباه تایپی باعث نقض قوانین واقعی نشه.

---

## مرحله ۵ — اجرا روی حساب دمو (قبل از هر پول واقعی)

1. یه حساب دمو با همون بروکری که قراره چالش رو ازش بگیری باز کن (یا دمو خودِ FundedNext اگه بده).
2. `DukeDantalion_Core` رو از Navigator بکش روی چارت XAUUSD (تایم‌فریم فرقی نمی‌کنه چون خودِ EA داخلی M1/M15/H1 رو جدا می‌خونه).
3. توی پنجره‌ی تنظیمات که باز می‌شه:
   - تب `Common`: تیک `Allow Algo Trading` رو بزن
   - تب `Inputs`: `InpAccountMode` رو انتخاب کن
4. `OK`.
5. بالای چارت باید یه آیکون لبخند سبز (یا نشونه‌ی فعال بودن الگو-تریدینگ) ببینی، و پنل وضعیت گوشه‌ی چپ-بالای چارت ظاهر بشه.

---

## مرحله ۶ — عوض کردن Mode (شخصی ↔ پراپ)

- **فقط وقتی هیچ پوزیشن بازی نداری** Mode رو عوض کن.
- روی چارت راست‌کلیک → `Expert Advisors` → `Properties` → تب `Inputs` → `InpAccountMode` رو عوض کن → `OK`.
- اگه پوزیشن باز داشته باشی، EA خودش امتناع می‌کنه و توی `Journal`/`Experts` تب پیام میده که اول پوزیشن رو ببند.

---

## مرحله ۷ — جمع‌آوری لاگ و تحلیل با Monte Carlo

1. بعد از چند هفته اجرا (دمو یا بک‌تست طولانی)، برو به `File` → `Open Data Folder` → `MQL5/Files/`.
2. دنبال فایل `DukeDantalion_TradeLog_XAUUSD_991100.csv` بگرد (عدد آخر = Magic Number ای که استفاده کردی).
3. این فایل رو کپی کن کنار `monte_carlo_analysis.py` روی سیستم خودت (جایی که پایتون نصبه).
4. توی ترمینال/CMD:
   ```
   pip install pandas numpy
   python monte_carlo_analysis.py DukeDantalion_TradeLog_XAUUSD_991100.csv --starting-balance 100000 --max-loss-pct 10 --sims 5000
   ```
5. خروجی بهت می‌گه: احتمال شکستن Max Loss Limit با همین کیفیت معاملات چقدره، و بدترین Drawdown محتمل (نه فقط میانگین) چقدره.

---

## مرحله ۸ — Walk-Forward (اعتبارسنجی ضد بیش‌برازش)

اگه خواستی پارامترها (مثل `InpMinConfluenceScore` یا `InpAtrSlBuffer`) رو Optimize کنی:
1. توی Strategy Tester، تب `Settings` → `Optimization` رو فعال کن.
2. تیک `Forward` رو بزن و مثلاً `1/2 of period` انتخاب کن.
3. توی تب `Inputs`، کنار پارامترهایی که می‌خوای Optimize بشن تیک بزن و بازه‌ی Start/Step/Stop بده.
4. `Start`.
5. بعد از پایان، نتیجه‌ی In-Sample (بخش اول) رو با Out-of-Sample (بخش Forward) مقایسه کن — اگه اختلاف فاحش بود یعنی پارامترها روی گذشته Overfit شدن، نه واقعاً یاد گرفتن.

---

## اگه به مشکل خوردی

- خطای Compile → متن دقیق خطا رو بفرست.
- EA پوزیشن باز نمی‌کنه → چک کن `Algo Trading` فعاله، و `InpMinConfluenceScore` رو موقتاً کمتر کن (مثلاً ۵۰) تا ببینی اصلاً سیگنال تولید می‌شه یا نه.
- نماد DXY پیدا نشد → طبیعیه اگه بروکرت نداره؛ فیلتر خودکار غیرفعال می‌شه و بقیه‌ی منطق عادی کار می‌کنه.
