FROM python:3.12-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY bot.py .

# BOT_TOKEN و PUBLIC_URL رو از Railway -> Variables ست کن
CMD ["python", "bot.py"]
