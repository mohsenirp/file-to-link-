"""
ربات تلگرامی تبدیل فایل به لینک مستقیم دانلود
------------------------------------------------
هر فایلی که کاربر برای ربات بفرسته، دانلود می‌شه و روی خود سرور
(همون جایی که ربات دیپلوی شده) به‌صورت استاتیک سرو می‌شه؛ ربات یه
لینک مستقیم (https://دامنه/files/...) برمی‌گردونه که از هر جایی
(از جمله سایت‌های داخلی که به تلگرام دسترسی مستقیم ندارن) قابل دانلوده.

⚠️ محدودیت تلگرام:
Bot API معمولی فقط اجازه‌ی دانلود فایل‌های حداکثر ۲۰ مگابایتی رو می‌ده.
برای فایل‌های بزرگ‌تر باید Local Bot API Server راه‌اندازی بشه (پیچیده‌تره).

متغیرهای محیطی لازم:
    BOT_TOKEN   -> توکن ربات از @BotFather
    PUBLIC_URL  -> آدرس عمومی سرویس، مثلاً https://your-app.up.railway.app
                   (بدون اسلش انتهایی)
    AUTH_USERS  -> (اختیاری) آی‌دی عددی کاربرهای مجاز، جدا با کاما
    PORT        -> (اختیاری، Railway خودش ست می‌کنه) پورت وب‌سرور
    STORAGE_DIR -> (اختیاری) مسیر ذخیره‌ی فایل‌ها، پیش‌فرض "storage"
"""

import logging
import os
import threading
import uuid
from pathlib import Path

import uvicorn
from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles
from telegram import Update
from telegram.ext import (
    Application,
    CommandHandler,
    ContextTypes,
    MessageHandler,
    filters,
)

logging.basicConfig(
    format="%(asctime)s - %(name)s - %(levelname)s - %(message)s",
    level=logging.INFO,
)
logger = logging.getLogger(__name__)

BOT_TOKEN = os.environ.get("BOT_TOKEN")
PUBLIC_URL = os.environ.get("PUBLIC_URL", "").rstrip("/")
PORT = int(os.environ.get("PORT", "8080"))
STORAGE_DIR = Path(os.environ.get("STORAGE_DIR", "storage"))
STORAGE_DIR.mkdir(parents=True, exist_ok=True)

_raw_auth_users = os.environ.get("AUTH_USERS", "")
AUTH_USERS = {
    int(uid.strip()) for uid in _raw_auth_users.split(",") if uid.strip().isdigit()
}

# حداکثر حجمی که Bot API معمولی اجازه‌ی دانلودش رو می‌ده
TELEGRAM_MAX_DOWNLOAD_MB = 20


def is_authorized(user_id: int) -> bool:
    return not AUTH_USERS or user_id in AUTH_USERS


# ---------- وب‌سرور برای سرو کردن فایل‌ها ----------
web_app = FastAPI()
web_app.mount("/files", StaticFiles(directory=str(STORAGE_DIR)), name="files")


@web_app.get("/")
def health_check():
    return {"status": "ok"}


def run_web_server() -> None:
    uvicorn.run(web_app, host="0.0.0.0", port=PORT, log_level="warning")


# ---------- بخش ربات تلگرام ----------
async def start(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    if not is_authorized(update.effective_user.id):
        await update.message.reply_text("⛔️ شما اجازه‌ی استفاده از این ربات رو ندارید.")
        return
    await update.message.reply_text(
        "سلام! هر فایلی (سند، ویدیو، صدا، عکس) برام بفرست، "
        "براش یه لینک مستقیم دانلود می‌سازم که هرجایی قابل استفاده‌ست.\n\n"
        f"⚠️ فایل‌های بزرگ‌تر از {TELEGRAM_MAX_DOWNLOAD_MB} مگابایت رو تلگرام "
        "به ربات‌ها نمی‌ده."
    )


async def handle_file(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    if not is_authorized(update.effective_user.id):
        await update.message.reply_text("⛔️ شما اجازه‌ی استفاده از این ربات رو ندارید.")
        return

    if not PUBLIC_URL:
        await update.message.reply_text(
            "❌ متغیر PUBLIC_URL روی سرور تنظیم نشده. به ادمین اطلاع بده."
        )
        return

    msg = update.message

    # پیدا کردن file_id و اسم اصلی فایل، بسته به نوع پیام
    tg_file = None
    original_name = None

    if msg.document:
        tg_file = msg.document
        original_name = msg.document.file_name
    elif msg.video:
        tg_file = msg.video
        original_name = msg.video.file_name or "video.mp4"
    elif msg.audio:
        tg_file = msg.audio
        original_name = msg.audio.file_name or "audio.mp3"
    elif msg.voice:
        tg_file = msg.voice
        original_name = "voice.ogg"
    elif msg.video_note:
        tg_file = msg.video_note
        original_name = "video_note.mp4"
    elif msg.photo:
        tg_file = msg.photo[-1]  # بزرگ‌ترین سایز
        original_name = "photo.jpg"
    else:
        await update.message.reply_text("فقط سند/ویدیو/صدا/عکس رو پشتیبانی می‌کنم.")
        return

    if tg_file.file_size and tg_file.file_size > TELEGRAM_MAX_DOWNLOAD_MB * 1024 * 1024:
        await update.message.reply_text(
            f"❌ حجم فایل بیشتر از {TELEGRAM_MAX_DOWNLOAD_MB} مگابایته و "
            "تلگرام اجازه‌ی دانلودش رو به ربات‌های عادی نمی‌ده."
        )
        return

    status = await update.message.reply_text("⏳ در حال دریافت فایل...")

    try:
        file_obj = await context.bot.get_file(tg_file.file_id)

        # پوشه‌ی یکتا برای هر فایل تا اسم‌ها تداخل نکنن
        folder_id = uuid.uuid4().hex
        folder_path = STORAGE_DIR / folder_id
        folder_path.mkdir(parents=True, exist_ok=True)

        safe_name = original_name or f"{folder_id}.bin"
        dest_path = folder_path / safe_name

        await file_obj.download_to_drive(custom_path=str(dest_path))

        link = f"{PUBLIC_URL}/files/{folder_id}/{safe_name}"
        await status.edit_text(f"✅ لینک مستقیم فایلت:\n{link}")

    except Exception:
        logger.exception("Failed to fetch/save file")
        await status.edit_text("❌ خطایی در دریافت فایل رخ داد.")


def main() -> None:
    if not BOT_TOKEN:
        raise RuntimeError("متغیر محیطی BOT_TOKEN تنظیم نشده.")
    if not PUBLIC_URL:
        logger.warning("PUBLIC_URL تنظیم نشده؛ لینک‌ها کار نخواهند کرد.")

    # وب‌سرور رو تو یه ترد جدا اجرا می‌کنیم تا هم‌زمان با polling ربات کار کنه
    threading.Thread(target=run_web_server, daemon=True).start()

    application = Application.builder().token(BOT_TOKEN).build()
    application.add_handler(CommandHandler("start", start))
    application.add_handler(
        MessageHandler(
            filters.Document.ALL
            | filters.VIDEO
            | filters.AUDIO
            | filters.VOICE
            | filters.VIDEO_NOTE
            | filters.PHOTO,
            handle_file,
        )
    )

    logger.info("Bot started, polling...")
    application.run_polling(allowed_updates=Update.ALL_TYPES)


if __name__ == "__main__":
    main()
