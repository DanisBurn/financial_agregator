#!/bin/sh
# Общий entrypoint для web / bot / updater.
# Если контейнер стартовал от root: чиним права на /data (volume мог быть создан
# старой версией образа от root) и сбрасываем привилегии до пользователя app.
set -eu

if [ "$(id -u)" = "0" ]; then
    mkdir -p /data
    chown -R app:app /data
    # currency_rates.json / cbu_weekly_history.json перезаписываются updater'ом
    chown app:app /app /app/currency_rates.json /app/cbu_weekly_history.json 2>/dev/null || true
    exec setpriv --reuid=app --regid=app --init-groups "$@"
fi

exec "$@"
