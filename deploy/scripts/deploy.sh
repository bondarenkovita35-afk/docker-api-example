#!/usr/bin/env bash
# =============================================================================
# deploy.sh - driftsätter API:t på en server där setup.sh redan har körts
#
#   sudo bash ~/deploy.sh
#
# Gör samma steg som docs/GUIDE.md, steg 6-12: databas, git clone, .env, venv,
# Supervisor, Nginx, backup, övervakning och CRON.
# Säkert att köra flera gånger: lösenord och data behålls, koden uppdateras.
# =============================================================================
set -Eeuo pipefail
trap 'echo "[FEL] deploy.sh stoppade på rad $LINENO: $BASH_COMMAND" >&2' ERR

REPO_URL="${REPO_URL:-https://github.com/bondarenkovita35-afk/docker-api-example.git}"
APP_USER="fastapi_service"
APP_DIR="/home/${APP_USER}/fastapi_app"
API_DIR="${APP_DIR}/api"
ENV_FILE="${API_DIR}/.env"
DB_NAME="fastapi_movies_db"
DB_USER="fastapi_user"
MONITOR_ENV="/etc/fastapi_app/monitor.env"

log() { echo -e "\n\033[0;32m==> $*\033[0m"; }
as_app() { sudo -u "${APP_USER}" -H "$@"; }
sql() { sudo -u postgres psql -v ON_ERROR_STOP=1 -qtA "$@"; }

[[ $EUID -eq 0 ]] || { echo "Kör med sudo: sudo bash $0" >&2; exit 1; }
id "${APP_USER}" >/dev/null 2>&1 || { echo "Kör setup.sh först" >&2; exit 1; }
cd /tmp

log "1/6 Kod från GitHub"
if [[ -d "${APP_DIR}/.git" ]]; then
    as_app git -C "${APP_DIR}" pull --ff-only
else
    as_app git clone "${REPO_URL}" "${APP_DIR}"
fi

log "2/6 PostgreSQL: databas och användare"
new_env=0
if [[ -f "${ENV_FILE}" ]]; then
    password=$(sed -n 's/^export PASSWORD=//p' "${ENV_FILE}")
else
    password=$(openssl rand -hex 16)
    new_env=1
fi
[[ "${password}" =~ ^[A-Za-z0-9]+$ ]] || { echo "PASSWORD i .env får bara ha bokstäver och siffror" >&2; exit 1; }
[[ "$(sql -c "SELECT 1 FROM pg_roles WHERE rolname='${DB_USER}'")" == "1" ]] || sql -c "CREATE ROLE ${DB_USER} LOGIN"
# Lösenordet skickas via stdin, så att det inte syns i processlistan
echo "ALTER ROLE ${DB_USER} WITH PASSWORD '${password}';" | sql
[[ "$(sql -c "SELECT 1 FROM pg_database WHERE datname='${DB_NAME}'")" == "1" ]] || sql -c "CREATE DATABASE ${DB_NAME} OWNER ${DB_USER}"
if (( new_env )); then
    install -m 600 -o "${APP_USER}" -g "${APP_USER}" /dev/null "${ENV_FILE}"
    sed "s/^export PASSWORD=.*/export PASSWORD=${password}/" "${APP_DIR}/.env.example" > "${ENV_FILE}"
fi

log "3/6 Python-miljö och tabeller"
[[ -x "${API_DIR}/venv/bin/python" ]] || as_app python3 -m venv "${API_DIR}/venv"
as_app "${API_DIR}/venv/bin/pip" install -q -r "${API_DIR}/requirements.txt"
# setup.py lägger in testdata varje gång, därför körs den bara om tabellerna saknas
if [[ -z "$(sql -d "${DB_NAME}" -c "SELECT to_regclass('public.movies')")" ]]; then
    as_app bash -c "cd '${API_DIR}' && venv/bin/python setup.py"
fi

log "4/6 Supervisor"
install -m 644 "${APP_DIR}/deploy/config/fastapi_app.conf" /etc/supervisor/conf.d/fastapi_app.conf
supervisorctl reread
supervisorctl update
supervisorctl restart fastapi_app

log "5/6 Nginx"
install -m 644 "${APP_DIR}/deploy/config/nginx_fastapi_app" /etc/nginx/sites-available/fastapi_app
ln -sfn /etc/nginx/sites-available/fastapi_app /etc/nginx/sites-enabled/fastapi_app
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl reload nginx

log "6/6 Backup, övervakning och CRON"
install -m 750 "${APP_DIR}/deploy/scripts/backup.sh" "${APP_DIR}/deploy/scripts/monitor_system.sh" /usr/local/bin/
if [[ ! -f "${MONITOR_ENV}" ]]; then
    webhook=""
    if [[ -t 0 ]]; then
        read -rsp "Klistra in Discord-webhook (syns inte) och tryck Enter: " webhook
        echo
    fi
    install -m 600 /dev/null "${MONITOR_ENV}"
    echo "DISCORD_WEBHOOK_URL=${webhook}" > "${MONITOR_ENV}"
fi
# Behåll andra rader i root-crontab, byt ut våra två
{ crontab -l 2>/dev/null | grep -vE 'backup\.sh|monitor_system\.sh' || true
  grep -E 'backup\.sh$|backup\.sh >|monitor_system\.sh$' "${APP_DIR}/deploy/config/crontab.txt"
} | crontab -
crontab -l

log "Kontroll"
for _ in $(seq 1 20); do
    curl -fsS -m 3 http://localhost/status >/dev/null 2>&1 && break
    sleep 1
done
supervisorctl status fastapi_app
bash "${APP_DIR}/deploy/scripts/smoke_test.sh"
echo -e "\n\033[0;32mDEPLOY KLAR!\033[0m Öppna http://<Elastic-IP>/docs i webbläsaren"
