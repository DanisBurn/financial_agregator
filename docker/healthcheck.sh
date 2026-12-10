#!/bin/sh
# Healthcheck образа. Для web проверяем, что gunicorn отвечает по HTTP,
# для bot / updater достаточно того, что основной процесс жив (иначе контейнер бы упал).
set -eu

# '[g]unicorn' — чтобы grep не находил собственную командную строку
if grep -qs '[g]unicorn' /proc/[0-9]*/cmdline; then
    host="$(printf '%s' "${DJANGO_ALLOWED_HOSTS:-localhost}" | cut -d, -f1 | sed 's/^\.//; s/^\*$/localhost/')"
    exec curl -fsS -o /dev/null -H "Host: ${host:-localhost}" "http://127.0.0.1:${PORT:-8000}/"
fi

exit 0
