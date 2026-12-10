# Развёртывание Financial Aggregator в Docker

Пошаговая инструкция: от чистого сервера до работающего сайта, Telegram Mini App и бота с HTTPS.

---

## 1. Из чего состоит развёртывание

Все сервисы описаны в `docker-compose.yml` и собираются из **одного образа** `financial_agregator:latest` (Dockerfile в корне). Роль контейнера определяется командой запуска.

| Сервис    | Контейнер        | Что делает                                                                 | Порт                  |
|-----------|------------------|-----------------------------------------------------------------------------|-----------------------|
| `mongo`   | `kursuz-mongo`   | MongoDB 7 — курсы валют, золото, прогнозы, история CBU                     | только внутри сети    |
| `web`     | `kursuz-web`     | Django + Gunicorn: сайт `/` и Telegram Mini App `/miniapp/`; при старте выполняет `migrate` | `WEB_PORT` (8886) |
| `updater` | `kursuz-updater` | `main_server.py`: парсит банки сразу после старта и затем каждый час, пишет в MongoDB | —            |
| `bot`     | `kursuz-bot`     | Telegram-бот (long polling), читает данные из MongoDB                      | —                     |
| `caddy`   | `kursuz-caddy`   | **опционально** (профиль `https`): HTTPS с автоматическим сертификатом Let's Encrypt | 80, 443     |

Данные хранятся в Docker volumes:

| Volume                | Что внутри                                   |
|-----------------------|----------------------------------------------|
| `kursuz_mongo_data`   | база MongoDB                                 |
| `kursuz_django_data`  | SQLite Django (`/data/db.sqlite3`): сессии, пользователи Mini App |
| `kursuz_caddy_data`   | сертификаты Let's Encrypt                    |

Особенности образа:

- multi-stage сборка (компиляторы не попадают в итоговый образ);
- процессы работают от непривилегированного пользователя `app` (uid 1000), entrypoint сам исправляет права на `/data`;
- часовой пояс `Asia/Tashkent` — время обновления на сайте и в боте показывается по Ташкенту;
- встроенный healthcheck: для `web` проверяется HTTP-ответ Gunicorn;
- логи ротируются (5 файлов по 10 МБ на контейнер), диск не переполнится.

---

## 2. Требования к серверу

- Linux (Ubuntu 22.04/24.04, Debian 12 и т.п.), архитектура x86_64 или arm64
- минимум **1 vCPU, 2 ГБ RAM, 10 ГБ диска** (образ ~850 МБ + MongoDB)
- исходящий доступ в интернет (парсеры обращаются к сайтам банков и cbu.uz)
- для Telegram Mini App — **домен** с A-записью на IP сервера и открытые порты **80 и 443**

> Telegram открывает Mini App только по `https://`. Без домена и HTTPS будут работать сайт (по http) и текстовый режим бота, но не кнопка Mini App.

---

## 3. Установка Docker (один раз)

Ubuntu / Debian:

```bash
curl -fsSL https://get.docker.com | sudo sh
```

```bash
sudo usermod -aG docker $USER
```

Перелогиньтесь (или `newgrp docker`) и проверьте:

```bash
docker version && docker compose version
```

Нужны Docker 24+ и Compose v2 (команда `docker compose`, не `docker-compose`).

---

## 4. Получение кода

```bash
git clone <URL-репозитория> financial_agregator
```

```bash
cd financial_agregator
```

---

## 5. Настройка `.env`

```bash
cp .env.example .env
```

Сгенерируйте секретный ключ Django:

```bash
python3 -c "import secrets; print(secrets.token_urlsafe(50))"
```

Откройте `.env` (`nano .env`) и заполните. Ниже — два готовых варианта.

### Вариант A: локально / тестовый сервер без домена

```env
DJANGO_SECRET_KEY=<сгенерированный-ключ>
DJANGO_DEBUG=1
DJANGO_ALLOWED_HOSTS=127.0.0.1,localhost,<IP-сервера>
WEB_PORT=8886
WEB_BIND=0.0.0.0

TELEGRAM_BOT_TOKEN=123456789:AA...
TELEGRAM_BOT_USERNAME=my_rates_bot

MINIAPP_URL=http://localhost:8886/miniapp/
MONGO_URI=
DOMAIN=
```

### Вариант B: продакшен с доменом и HTTPS

```env
DJANGO_SECRET_KEY=<сгенерированный-ключ>
DJANGO_DEBUG=0
DJANGO_ALLOWED_HOSTS=kurs.example.com
WEB_PORT=8886
# сайт наружу отдаёт только Caddy
WEB_BIND=127.0.0.1
WEB_CONCURRENCY=2

TELEGRAM_BOT_TOKEN=123456789:AA...
TELEGRAM_BOT_USERNAME=my_rates_bot
TELEGRAM_AUTH_MAX_AGE=86400

MINIAPP_URL=https://kurs.example.com/miniapp/
MINIAPP_DEFAULT_LANGUAGE=ru

# пусто = встроенный контейнер mongo
MONGO_URI=
DOMAIN=kurs.example.com
```

### Описание переменных

| Переменная | Назначение |
|---|---|
| `DJANGO_SECRET_KEY` | секретный ключ Django. **Обязательно свой** в продакшене |
| `DJANGO_DEBUG` | `1` — режим отладки, `0` — продакшен (включает secure-cookie, требует HTTPS) |
| `DJANGO_ALLOWED_HOSTS` | домены/IP, по которым разрешён доступ к сайту, через запятую. Хост из `MINIAPP_URL` добавляется автоматически |
| `WEB_PORT` | порт сайта на хосте |
| `WEB_BIND` | `0.0.0.0` — порт доступен извне; `127.0.0.1` — только с самого сервера (когда работает Caddy) |
| `WEB_CONCURRENCY` | число воркеров Gunicorn (≈ 2 × CPU) |
| `GUNICORN_TIMEOUT` | таймаут запроса, сек |
| `TELEGRAM_BOT_TOKEN` | токен от @BotFather. Без него бот не стартует, а Mini App не сможет проверить подпись |
| `TELEGRAM_BOT_USERNAME` | username бота без `@` |
| `TELEGRAM_AUTH_MAX_AGE` | сколько секунд действительны данные авторизации Mini App |
| `MINIAPP_URL` | публичный адрес Mini App, бот подставляет его в кнопку |
| `MINIAPP_DEFAULT_LANGUAGE` | `ru` / `uz` / `en` |
| `MONGO_URI` | пусто — встроенный MongoDB; либо внешний URI (MongoDB Atlas и т.п.) |
| `DOMAIN` | домен для HTTPS (используется только профилем `https`) |

---

## 6. Первый запуск

### Вариант A (без HTTPS)

```bash
docker compose up -d --build
```

Сайт: `http://<IP-сервера>:8886/`, Mini App: `http://<IP-сервера>:8886/miniapp/`.

### Вариант B (с HTTPS через Caddy)

1. Убедитесь, что DNS A-запись `kurs.example.com` указывает на IP сервера:

   ```bash
   dig +short kurs.example.com
   ```

2. Откройте порты 80/443 (если используется ufw):

   ```bash
   sudo ufw allow 80,443/tcp && sudo ufw allow 443/udp
   ```

3. Запустите с профилем `https`:

   ```bash
   docker compose --profile https up -d --build
   ```

Caddy сам получит сертификат за ~10–30 секунд. Сайт: `https://kurs.example.com/`.

> Порты 80 и 443 не должны быть заняты другим веб-сервером (nginx, apache). Если на сервере уже есть nginx — не используйте профиль `https`, а проксируйте домен на `127.0.0.1:8886` (пример в разделе 12).

### Что происходит при старте

1. стартует `mongo`, ждёт healthcheck;
2. `web` выполняет миграции SQLite и запускает Gunicorn;
3. `updater` сразу запускает полный цикл парсинга (1–2 минуты), записывает данные в MongoDB, затем засыпает до начала следующего часа;
4. `bot` стартует после того, как `web` стал healthy;
5. `caddy` (если включён) стартует после `web`.

> Сразу после первого запуска сайт может показывать пустые данные — дождитесь в логах updater строки `[*] Следующее обновление: ...`.

---

## 7. Проверка

```bash
docker compose ps
```

Все сервисы должны быть `Up`, у `web`, `mongo` — `(healthy)`.

```bash
docker compose logs -f updater
```

```bash
curl -I http://127.0.0.1:8886/ru/
```

Ожидается `HTTP/1.1 200 OK`. Проверка API:

```bash
curl -s http://127.0.0.1:8886/ru/api/dashboard/ | head -c 300
```

Проверка данных в MongoDB:

```bash
docker compose exec mongo mongosh --quiet banks_data --eval 'db.getCollectionNames().forEach(c=>print(c, db[c].countDocuments()))'
```

---

## 8. Настройка Telegram-бота и Mini App

1. В [@BotFather](https://t.me/BotFather): `/newbot` → получите **token** и **username**, впишите в `.env`.
2. `/mybots` → ваш бот → **Bot Settings → Menu Button** → укажите URL `https://kurs.example.com/miniapp/`.
3. (Опционально) `/newapp` — зарегистрировать Mini App с тем же URL.
4. Примените изменения `.env`:

   ```bash
   docker compose up -d
   ```

5. Напишите боту `/start` — должна появиться кнопка открытия Mini App.

> Бот работает через long polling, вебхук и входящие порты ему не нужны. Один токен — один запущенный бот: если тот же токен работает где-то ещё (Fly.io, локально), будет ошибка `409 Conflict`.

---

## 9. Повседневные операции

| Задача | Команда |
|---|---|
| Статус | `docker compose ps` |
| Логи всех сервисов | `docker compose logs -f --tail=100` |
| Логи одного сервиса | `docker compose logs -f web` |
| Перезапуск сервиса | `docker compose restart bot` |
| Остановить всё | `docker compose down` |
| Запустить снова | `docker compose up -d` (с HTTPS: `docker compose --profile https up -d`) |
| Обновить данные вручную | `docker compose exec updater python -c "import main_server; main_server.refresh_report_server(verbose=True)"` |
| Django shell | `docker compose exec web python web/manage.py shell` |
| Создать админа (`/admin/`) | `docker compose exec web python web/manage.py createsuperuser` |
| Прогнать тесты в образе | `docker compose run --rm --no-deps web sh -c "cd /app && pytest -q"` |

> Если используете профиль `https`, добавляйте `--profile https` к командам `up`, `down`, `ps`, `logs`, иначе Compose не увидит контейнер `caddy`.

После изменения `.env` достаточно `docker compose up -d` — Compose пересоздаст только изменившиеся контейнеры.

---

## 10. Обновление до новой версии кода

```bash
cd financial_agregator
```

```bash
git pull
```

```bash
docker compose up -d --build
```

(с HTTPS — `docker compose --profile https up -d --build`). Данные в volumes сохраняются. Удалить старые слои образов:

```bash
docker image prune -f
```

Откат на предыдущую версию: `git checkout <коммит>` и снова `docker compose up -d --build`.

---

## 11. Резервное копирование

Создать каталог для бэкапов:

```bash
mkdir -p backups
```

**MongoDB** — дамп в архив:

```bash
docker compose exec -T mongo mongodump --archive --gzip > backups/mongo-$(date +%F).archive.gz
```

Восстановление:

```bash
docker compose exec -T mongo mongorestore --archive --gzip --drop < backups/mongo-2026-12-09.archive.gz
```

**SQLite Django**:

```bash
docker compose cp web:/data/db.sqlite3 backups/db-$(date +%F).sqlite3
```

Ежедневный бэкап через cron (`crontab -e`, путь замените на свой):

```cron
0 3 * * * cd /opt/financial_agregator && docker compose exec -T mongo mongodump --archive --gzip > backups/mongo-$(date +\%F).archive.gz
```

> Данные MongoDB восстанавливаются парсерами за один цикл, но история прогнозов и CBU накапливается со временем — бэкап её сохраняет.

---

## 12. Альтернативы

### Внешний MongoDB (Atlas)

Укажите в `.env` `MONGO_URI=mongodb+srv://user:pass@cluster.mongodb.net/?appName=App`. Встроенный контейнер `mongo` при этом продолжит запускаться (на него завязан `depends_on`), но использоваться не будет. В Atlas добавьте IP сервера в **Network Access**.

### Существующий nginx вместо Caddy

В `.env`: `WEB_BIND=127.0.0.1`, запуск без профиля `https`. Конфиг nginx:

```nginx
server {
    server_name kurs.example.com;

    location / {
        proxy_pass http://127.0.0.1:8886;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

Сертификат — через `sudo certbot --nginx -d kurs.example.com`.

### Запуск одного образа без Compose

```bash
docker build -t financial_agregator:latest .
```

```bash
docker run -d --name kursuz-web --env-file .env -p 8886:8000 -v kursuz_django_data:/data financial_agregator:latest
```

Для бота и updater передайте другую команду: `... financial_agregator:latest /app/docker/start-bot.sh` или `/app/docker/start-updater.sh`.

### Fly.io

Тот же Dockerfile используется в `fly.toml`, `fly.bot.toml`, `fly.updater.toml` — см. README, раздел «Деплой на Fly.io».

---

## 13. Решение проблем

| Симптом | Причина и решение |
|---|---|
| `Bad Request (400)` в браузере, `web` в статусе `unhealthy` | домен/IP не перечислен в `DJANGO_ALLOWED_HOSTS`. Добавьте и выполните `docker compose up -d` |
| бот перезапускается, в логах `Token must contain a colon` / `401 Unauthorized` | неверный `TELEGRAM_BOT_TOKEN` |
| бот: `409 Conflict: terminated by other getUpdates request` | тот же токен запущен в другом месте — остановите второй экземпляр |
| Mini App не открывается в Telegram | `MINIAPP_URL` не `https://`, или неправильный URL в Menu Button у BotFather |
| после логина в Mini App / админке не держится сессия при `DJANGO_DEBUG=0` | сайт открыт по `http://` — в продакшене нужен HTTPS (cookie помечены `Secure`) |
| на сайте нет данных | updater ещё не закончил первый цикл — `docker compose logs -f updater` |
| в логах updater `[-] Ошибка в <Bank>` | сайт конкретного банка недоступен или поменял вёрстку; остальные банки обновляются. Требует правки парсера в `banks/` |
| Caddy: `could not get certificate` | DNS не указывает на сервер или порты 80/443 закрыты/заняты |
| `Bind for 0.0.0.0:80 failed: port is already allocated` | порт 80/443 занят другим веб-сервером — см. «Существующий nginx» |
| `permission denied` на `/data` | перезапустите контейнер: entrypoint сам исправит права (`docker compose up -d --force-recreate web`) |

Полностью удалить проект **вместе с данными** (необратимо):

```bash
docker compose --profile https down -v
```

---

## 14. Безопасность

- `.env` содержит секреты и **не должен** попадать в git (уже в `.gitignore` и `.dockerignore`).
- В продакшене: `DJANGO_DEBUG=0`, уникальный `DJANGO_SECRET_KEY`, `WEB_BIND=127.0.0.1` за HTTPS-прокси.
- MongoDB наружу не публикуется — доступна только контейнерам внутри сети Compose.
- **Внимание:** в коде (`main.py`, `web/rates/services/home_page.py`) зашит запасной `MONGO_URI` с логином и паролем MongoDB Atlas. Он попал в историю git, поэтому пароль этого пользователя Atlas следует сменить, а значение по умолчанию — убрать из кода. В Docker он не используется: Compose всегда передаёт `MONGO_URI` явно.
