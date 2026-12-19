# DevOps-examination – utvecklingsmiljö för ett FastAPI-API (G)

Det här är min DevOps-examination på nivå G. Jag har satt upp en enkel produktionsmiljö för ett API i AWS.

Jag använder film-API:t från [UA-classroom/docker-api-example](https://github.com/UA-classroom/docker-api-example).
Det körs på en Ubuntu 24.04-server i EC2 med PostgreSQL, Supervisor och Nginx.
Jag sätter upp servern med ett Bash-skript. CRON kör backup och övervakning, och jag får larm i Discord.

**Video:** https://drive.google.com/file/d/12T_2XYN_4sO2CnxBiooDLUxkM1Osomgd/view?usp=sharing

## Arkitektur

```
   Min dator (Windows)                        Webbläsare
   ssh -i devops-key                          http://<Elastic-IP>/docs
        │ 22                                       │ 80
        ▼                                          ▼
 ┌──── AWS Security Group: in 22 (min IP), in 80 (alla) ────────────────────┐
 │  EC2 t3.micro, Ubuntu 24.04 LTS, Elastic IP                              │
 │  UFW: 22, 80   ·   fail2ban (SSH)                                        │
 │                                                                          │
 │  Nginx :80 ──► Uvicorn 127.0.0.1:8000 ──► FastAPI (api/main.py)          │
 │               Supervisor "fastapi_app"          │                        │
 │               användare fastapi_service         ▼                        │
 │                                   PostgreSQL 127.0.0.1:5432              │
 │                                   fastapi_movies_db / fastapi_user       │
 │                                                                          │
 │  root-crontab: 02:00  backup.sh         → /var/backups/fastapi_app       │
 │                */5    monitor_system.sh → Discord-webhook                │
 └──────────────────────────────────────────────────────────────────────────┘
```

Port 8000 och 5432 är **inte** öppna mot internet.

## G-krav och min lösning

| # | Krav | Min lösning |
|---|------|---------|
| 1 | EC2 free tier, Security Groups, Elastic IP, från scratch | t3.micro, SG 22/80, Elastic IP ([docs/GUIDE.md](docs/GUIDE.md) steg 1–2) |
| 2 | SSH-nycklar | AWS-nyckel för `ubuntu`. En andra dator eller användare kan läggas till med egen nyckel ([deploy/scripts/add_user.sh](deploy/scripts/add_user.sh)) |
| 3 | Bash-skript: alias, paket, extra användare, SCP + körning | [deploy/scripts/setup.sh](deploy/scripts/setup.sh) |
| 4 | Klona repot till en användares hemkatalog | `/home/fastapi_service/fastapi_app` |
| 5 | Backup med CRON (databas + loggar) | [deploy/scripts/backup.sh](deploy/scripts/backup.sh), kopia till min dator med `scp` |
| 6 | Schemalagd monitoring → Discord | [deploy/scripts/monitor_system.sh](deploy/scripts/monitor_system.sh): disk, CPU, RAM, API, Supervisor, misslyckade SSH-inloggningar |
| 7 | Process manager, `http://<ip>/docs` | Supervisor: [deploy/config/fastapi_app.conf](deploy/config/fastapi_app.conf), [deploy/start.sh](deploy/start.sh) |
| 8 | Reverse proxy | Nginx: [deploy/config/nginx_fastapi_app](deploy/config/nginx_fastapi_app) |
| 9 | PostgreSQL | lokalt på EC2, egen användare `fastapi_user` |

## Struktur

```
api/                      film-API:t (FastAPI + psycopg2)
  main.py db.py schemas.py exceptions.py
  setup.py                skapar tabeller + testdata (DB_USER kan nu sättas i .env)
  requirements.txt        låsta versioner
deploy/
  start.sh                startar Uvicorn (körs av Supervisor)
  config/fastapi_app.conf Supervisor
  config/nginx_fastapi_app Nginx
  config/crontab.txt      rader för sudo crontab -e
  config/monitor.env.example
  scripts/setup.sh        grundinstallation (scp + sudo bash)
  scripts/deploy.sh       driftsätter allt efter setup.sh
  scripts/add_user.sh     extra konto med egen SSH-nyckel
  scripts/backup.sh       pg_dump + loggar
  scripts/monitor_system.sh  övervakning + Discord
  scripts/smoke_test.sh   testar alla endpoints
docs/GUIDE.md             steg för steg (engelska), alla kommandon
TROUBLESHOOTING.md        vanliga fel och lösningar
.env.example              exempel, inga riktiga hemligheter
```

## Mina val

Jag utgick från repetitionsguiden i kursen, men jag har ändrat några saker.

| I guiden | Min lösning | Varför |
|--------|-----|--------|
| t2.micro | t3.micro | t2 finns inte i eu-north-1 |
| port 8000 öppen | stängd, Uvicorn på 127.0.0.1 | all trafik via Nginx, färre öppna portar |
| `/var/www/fastapi_app` | `/home/fastapi_service/fastapi_app` | G-kravet: användarens hemkatalog |
| DB-användare `postgres` | `fastapi_user` | API:t ska inte vara databasadmin |
| `start.sh` kör `setup.py` vid varje start | `setup.py` körs en gång | annars dupliceras testrecensioner |
| `--workers 2` | `--workers 1` | testat: med 2 workers kunde Supervisor inte starta om efter krasch (port upptagen); 1 GB RAM |
| monitor skriver bara logg | logg + Discord + SSH-kontroll | G-krav 6 |
| `cp jail.conf jail.local` | egen fil i `/etc/fail2ban/jail.d/` | testat: kopian skriver över `backend = systemd`, och fail2ban startar inte om `auth.log` saknas |
| ingen backup | backup.sh + CRON + scp | G-krav 5 |

## Testat

Först i en ren Ubuntu 24.04-container och sedan på EC2-servern:

- `setup.sh` och `deploy.sh`: utan fel. I containern även när de körs en andra gång.
- `smoke_test.sh` via Nginx: 10 PASS, 0 FAIL.
- Krasch (`kill -9`): Supervisor startar API:t igen.
- Omstart av servern: API, Nginx, PostgreSQL, CRON och fail2ban startar av sig själva.
- `backup.sh`: fungerar. Återställning med `pg_restore` i containern: alla rader kommer tillbaka.
- Port 8000 och 5432: går inte att nå från internet.
- Larm: meddelandet kommer fram i Discord.

## Säkerhet

- Inga hemligheter i Git (`.gitignore`): `.env` och `monitor.env` skapas bara på servern, rättigheter 600.
- SSH bara med nycklar, ingen root-inloggning, fail2ban, UFW (22, 80).
- API:t körs som `fastapi_service` utan sudo. Skript som root kör via CRON ligger i `/usr/local/bin` och ägs av root.
- HTTPS (VG): kräver en egen domän och ett certifikat från t.ex. Let's Encrypt (`certbot --nginx`).

## Efter inspelningen

Jag tar bort instansen, Elastic IP, Security Group, nyckelparet och Discord-webhooken.
Sedan kontrollerar jag Billing.
