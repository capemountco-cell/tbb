FROM python:3.13-slim
WORKDIR /app
COPY twitterbot ./twitterbot
ENV PYTHONUNBUFFERED=1 TWITTER_DATA_DIR=/data
VOLUME ["/data"]
CMD ["python", "-m", "twitterbot", "run"]
