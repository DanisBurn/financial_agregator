# syntax=docker/dockerfile:1

# Единый образ для всех сервисов проекта: web (Django + Mini App), bot, updater.
# Какой сервис запускать, определяет команда контейнера:
#   /app/docker/start-web.sh | /app/docker/start-bot.sh | /app/docker/start-updater.sh

########################################
# Stage 1: сборка Python-зависимостей
########################################
FROM python:3.12-slim AS builder

ENV PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
    && rm -rf /var/lib/apt/lists/*

RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

COPY requirements.txt /tmp/requirements.txt
RUN pip install --upgrade pip && pip install -r /tmp/requirements.txt

########################################
# Stage 2: runtime-образ
########################################
FROM python:3.12-slim AS runtime

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/opt/venv/bin:$PATH" \
    PORT=8000 \
    TZ=Asia/Tashkent \
    SQLITE_PATH=/data/db.sqlite3

# curl     — нужен updater (main.py вызывает curl для истории CBU) и healthcheck
# tzdata   — корректное локальное время (Asia/Tashkent) в отметках обновления
# util-linux (setpriv) — сброс прав root -> app в entrypoint
RUN apt-get update && apt-get install -y --no-install-recommends \
        curl \
        tzdata \
        util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --system --gid 1000 app \
    && useradd --system --uid 1000 --gid app --home-dir /app --shell /usr/sbin/nologin app

COPY --from=builder /opt/venv /opt/venv

WORKDIR /app
COPY . /app

# collectstatic выполняется на этапе сборки, статика раздаётся через whitenoise.
# Временный ключ нужен только для импорта настроек Django во время сборки.
RUN chmod +x /app/docker/*.sh \
    && DJANGO_SECRET_KEY=build-only-key python /app/web/manage.py collectstatic --noinput \
    && mkdir -p /data \
    && chown -R app:app /app /data

VOLUME ["/data"]
EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=5 \
    CMD [ "/app/docker/healthcheck.sh" ]

ENTRYPOINT ["/app/docker/entrypoint.sh"]
CMD ["/app/docker/start-web.sh"]
