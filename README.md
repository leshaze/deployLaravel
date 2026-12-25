# deployLaravel

Skripte, um [recordLoom](https://github.com/leshaze/recordLoom) (Laravel 13,
SQLite, Vite 8, dompdf) vollautomatisch in einem **Proxmox-Container mit
Debian 13** einzurichten und später zu aktualisieren. Ein Raspberry Pi mit
Raspberry Pi OS funktioniert weiterhin (siehe
[Raspberry Pi](#raspberry-pi)).

| Datei          | Zweck                                                                                     |
| -------------- | ----------------------------------------------------------------------------------------- |
| `installer.sh` | Richtet das System ein (Pakete, PHP, Node.js, nginx + HTTPS) und deployt danach die App   |
| `deploy.sh`    | Installiert bzw. aktualisiert die App; wird als `recordloom-deploy` installiert           |

**Inhalt:**
[Voraussetzungen](#voraussetzungen) ·
[Installation](#installation) ·
[Konfiguration](#konfiguration) ·
[Updates](#updates) ·
[Scheduler](#scheduler-mail-backup-discogs-preise) ·
[Umzug vom Raspberry Pi](#umzug-vom-raspberry-pi-in-den-container) ·
[Sicherheit](#sicherheit) ·
[Fehlersuche](#fehlersuche) ·
[Dateien und Pfade](#dateien-und-pfade)

## Voraussetzungen

Ein LXC-Container in Proxmox (*Create CT*):

| Einstellung      | Empfehlung                                                              |
| ---------------- | ----------------------------------------------------------------------- |
| Template         | `debian-13-standard` (amd64)                                            |
| Typ              | unprivilegiert, Option **Nesting** aktiv (Standard bei neuen Containern; Debian 13 braucht es für systemd) |
| Hostname         | z.B. `recordloom` → die App ist unter `https://recordloom.local` erreichbar |
| CPU / RAM / Swap | 2 Kerne, 2048 MB RAM, 512 MB Swap (der Frontend-Build braucht Speicher) |
| Disk             | 8 GB (App mit `vendor/` und `node_modules/` etwa 1 GB, dazu Daten und Sicherungen) |
| Netzwerk         | feste IP-Adresse oder DHCP-Reservierung, damit die Adresse der App gleich bleibt |

Internetzugang ist während der Installation nötig. recordLoom braucht
PHP ≥ 8.4 (in Debian 13 enthalten) und Node.js ≥ 24.24.0 (kommt von NodeSource).

## Installation

Container starten und als root eine Konsole öffnen (Proxmox-Oberfläche
*Console* oder `pct enter <ID>` auf dem Proxmox-Host).

**1. Deploy-Key für das private Repository anlegen.** recordLoom ist privat,
der Container braucht deshalb einen SSH-Schlüssel mit Lesezugriff:

```bash
apt update && apt install -y curl openssh-client
mkdir -p /etc/recordloom
ssh-keygen -t ed25519 -N "" -C "recordloom-deploy@$(hostname)" -f /etc/recordloom/deploy_key
cat /etc/recordloom/deploy_key.pub
```

Die ausgegebene Zeile bei GitHub eintragen: recordLoom → *Settings → Deploy
keys → Add deploy key*, **ohne** „Allow write access“. Ein Deploy-Key gilt
nur für dieses eine Repository und kann nur lesen. Der Schlüssel darf keine
Passphrase haben, weil das Deploy-Skript ohne Rückfragen läuft. Die
ausführliche Anleitung mit Test und häufigen Fehlern steht unter
[SSH-Schlüssel](#ssh-schlüssel-für-das-private-repository).

Ein anderer Schlüssel wird nur verwendet, wenn `APP_SSH_KEY` ihn nennt, siehe
[SSH-Schlüssel](#ssh-schlüssel-für-das-private-repository).

**2. Installer starten:**

```bash
curl -fsSL https://raw.githubusercontent.com/leshaze/deployLaravel/main/installer.sh | bash
```

Fehlt der Deploy-Key (und ist `APP_SSH_KEY` leer), erzeugt der Installer selbst
`/etc/recordloom/deploy_key`, zeigt den öffentlichen Schlüssel an und hält
vor dem Deployment an. Nach dem Eintragen bei GitHub die Installation mit
`recordloom-deploy` abschließen.

Der Installer läuft ohne Rückfragen durch (10–20 Minuten) und endet mit der
Adresse der App, z.B. `https://recordloom.local` (zusätzlich ist sie über
die IP-Adresse erreichbar). Das Zertifikat ist selbst signiert, der Browser
zeigt deshalb einmalig eine Warnung. Das Protokoll steht in
`/var/log/recordloom-install.log`.

`<hostname>.local` funktioniert per mDNS: Der Container meldet sich über
avahi selbst im Netz, ein DNS-Server ist nicht nötig. Windows 10/11, macOS,
iOS und die meisten Linux-Systeme lösen solche Namen auf, Android nur
teilweise. Ist die Proxmox-Firewall für den Container aktiv, zusätzlich
UDP 5353 erlauben.

Soll die App stattdessen unter einem Namen aus dem lokalen DNS (z.B. vom
Router oder Pi-hole) laufen, diesen als Adresse mitgeben. Er landet dann in
der `.env` (für Links in Mails) und im Zertifikat:

```bash
curl -fsSL https://raw.githubusercontent.com/leshaze/deployLaravel/main/installer.sh \
  | APP_URL=https://recordloom.fritz.box bash
```

Der Installer kann jederzeit erneut ausgeführt werden. Er bringt das System
auf den aktuellen Stand und überschreibt weder Daten noch `.env`,
Zertifikat oder die Einstellungen in `/etc/recordloom/recordloom.conf`.

**3. Mail-Backup einrichten.** Vor jedem Update verschickt
`recordloom-deploy` die Datenbank per Mail und bricht ab, wenn das nicht
klappt (siehe [Updates](#updates)). Die frische `.env` hat dafür noch keine
Werte (`BACKUP_MAIL_TO` ist leer, `MAIL_MAILER=log` schreibt Mails nur ins
Log), das nächste Update würde deshalb abbrechen. Darum direkt nach der
Installation in `/var/www/recordLoom/.env` eintragen:

```dotenv
BACKUP_MAIL_TO=du@example.com
MAIL_MAILER=smtp
MAIL_HOST=smtp.example.com
MAIL_PORT=587
MAIL_USERNAME=du@example.com
MAIL_PASSWORD="geheim"
MAIL_ENCRYPTION=tls
MAIL_FROM_ADDRESS=du@example.com
```

und testen (bearbeitet wird die Datei mit `sudo -u www-data nano .env`):

```bash
cd /var/www/recordLoom
sudo -u www-data php artisan optimize               # neue .env übernehmen
sudo -u www-data php artisan backup:mail --force    # Mail muss ankommen
```

Dieselben Werte nutzt auch das tägliche Mail-Backup des
[Schedulers](#scheduler-mail-backup-discogs-preise). Wer kein Mail-Backup vor
Updates möchte, setzt `MAIL_BACKUP_BEFORE_DEPLOY="0"` in
`/etc/recordloom/recordloom.conf`. Solange es nicht eingerichtet ist, warnt
`recordloom-deploy` am Ende jedes Laufs.

Alle Befehle in dieser Anleitung laufen als root. Der Installer richtet
auch `sudo` ein; als root kann es vor den Befehlen entfallen.

### Was der Installer macht

1. System aktualisieren (`apt full-upgrade`), Zeitzone setzen
2. PHP ≥ 8.4 mit allen Erweiterungen für Laravel, dompdf und die
   Cover-Vorschaubilder (gd) installieren, Upload-Limit 16 MB
3. Composer (Prüfsumme wird online abgeglichen), Node.js ≥ 24.24.0, cron und sudo installieren
4. nginx mit HTTPS (selbst signiertes Zertifikat, 10 Jahre gültig) und
   Umleitung von HTTP auf HTTPS einrichten; alte, von Hand angelegte
   nginx-Seiten für die App werden deaktiviert. IPv6 wird nur verwendet,
   wenn der Container es hat.
5. Automatische Sicherheitsupdates einrichten
6. `/etc/recordloom/recordloom.conf` schreiben, `recordloom-deploy`
   installieren und die App deployen (ohne SSH-Schlüssel vorher einen
   Deploy-Key erzeugen, siehe oben)

Der Installer installiert nur die Pakete, die recordLoom braucht, und zwar
ohne die von apt „empfohlenen“ Zusatzpakete (`--no-install-recommends`).
Die würden sonst z.B. `xauth` mit X11-Bibliotheken, Perl- und
Desktop-Hilfsprogramme oder Übersetzungen mitbringen.

| Bereich  | Pakete |
| -------- | ------ |
| Basis    | `ca-certificates curl git openssh-client unzip openssl sqlite3 cron sudo` |
| PHP      | `php8.x-` `fpm cli common sqlite3 mbstring xml curl gd intl` (+ `opcache` bis PHP 8.4) |
| Node.js  | `nodejs` (NodeSource, mit npm); dafür einmalig `gpg` |
| Web      | `nginx` |
| Updates  | `unattended-upgrades` (abschaltbar) |
| Optional | `avahi-daemon` (mDNS), `ufw`, `fail2ban python3-systemd nftables`, `iw` (nur mit WLAN) |

Kleine X11-Bibliotheken (`libx11-6`, `libxpm4`) kommen trotzdem mit: Sie
sind eine feste Abhängigkeit von `php-gd`. Eine grafische Oberfläche wird
nicht installiert.

`apt full-upgrade` aktualisiert alle Pakete, die schon auf dem System sind.
Auf einem Image **mit Desktop** sind das auch Chromium, Firefox, Kernel und
Kamera-Bibliotheken – die stammen dann vom Image, nicht vom Installer. Für
einen Server deshalb Raspberry Pi OS **Lite** bzw. das Debian-Template ohne
Desktop verwenden.

Im Container erkennt der Installer, dass er nicht auf echter Hardware läuft,
und lässt alles weg, was dort Sache von Proxmox ist:

| Thema               | Im Container                                                              | Auf einem Raspberry Pi                    |
| ------------------- | ------------------------------------------------------------------------- | ----------------------------------------- |
| Firewall            | keine – in Proxmox unter *Container → Firewall* nur TCP 22, 80, 443 und UDP 5353 erlauben | ufw: SSH, HTTP, HTTPS, mDNS |
| fail2ban            | nein                                                                      | ja, für SSH                               |
| mDNS (`name.local`) | ja (avahi, für Container angepasst)                                       | ja (avahi)                                |
| Hostname            | in Proxmox setzen (*Container → DNS*), bestimmt `<hostname>.local`        | über `APP_HOSTNAME`                       |
| Swap                | in Proxmox setzen                                                         | 1024 MB über `dphys-swapfile` (bis Bookworm) |
| root sperren        | nur, wenn es einen anderen Benutzer mit sudo-Rechten gibt                  | ja (dort gibt es immer einen)             |

### Optionen des Installers

Diese Werte gelten nur für den Installer und werden als Umgebungsvariable übergeben:

| Variable                 | Standard                | Bedeutung                                                     |
| ------------------------ | ----------------------- | ------------------------------------------------------------- |
| `APP_URL`                | `https://<hostname>.local` | Adresse der App; wird in `recordloom.conf` gespeichert (ohne laufendes mDNS die IP) |
| `PHP_VERSION`            | *(automatisch)*         | PHP-Version erzwingen, z.B. `8.5` (mindestens 8.4)            |
| `NODE_MAJOR`             | `24`                    | NodeSource-Version, falls Node.js nachinstalliert werden muss |
| `NODE_MIN`               | `24.24.0`               | Mindestversion von Node.js                                    |
| `ENABLE_FIREWALL`        | Container `0`, sonst `1` | ufw einrichten                                               |
| `ENABLE_FAIL2BAN`        | Container `0`, sonst `1` | fail2ban einrichten                                          |
| `ENABLE_MDNS`            | `1`                     | avahi für `https://<hostname>.local`                          |
| `ENABLE_AUTO_UPDATES`    | `1`                     | Sicherheitsupdates automatisch einspielen, siehe [Automatische Sicherheitsupdates](#automatische-sicherheitsupdates); wird in `recordloom.conf` gespeichert |
| `LOCK_ROOT`              | `auto`                  | root-Passwort sperren und Root-Login per SSH verbieten; `auto` = nur, wenn ein anderer Benutzer sudo-Rechte hat |
| `APP_HOSTNAME`           | *(unverändert)*         | Neuer Hostname (nur Raspberry Pi; im Container in Proxmox setzen) |
| `SWAP_SIZE_MB`           | `1024`                  | Swap-Größe (nur Raspberry Pi mit `dphys-swapfile`)            |
| `DISABLE_WIFI_POWERSAVE` | `1`                     | WLAN-Energiesparen abschalten (nur mit WLAN)                  |
| `REGENERATE_SSH_KEYS`    | `0`                     | SSH-Hostschlüssel neu erzeugen                                |
| `DEPLOY_SCRIPT_URL`      | `deploy.sh` aus `main`  | Woher der Installer `recordloom-deploy` lädt                  |

Zusätzlich lassen sich alle Werte aus dem nächsten Abschnitt
(`APP_BRANCH` usw.) mitgeben. Sie landen dann in `recordloom.conf`.

### Raspberry Pi

Auf einem Raspberry Pi 3, 4 oder 5 mit **Raspberry Pi OS Lite (64-bit)**,
Trixie oder Bookworm, funktionieren die Skripte genauso. Im Raspberry Pi
Imager Hostname, Benutzer, WLAN und SSH einrichten, per SSH anmelden und
ausführen:

```bash
curl -fsSL https://raw.githubusercontent.com/leshaze/deployLaravel/main/installer.sh | sudo bash
```

Den Deploy-Key wie oben anlegen (mit `sudo` vor den Befehlen) oder vom
Installer erzeugen lassen. Unter Bookworm kommt PHP 8.4 aus dem Sury-Repository. Ein 32-bit-System
(`armhf`) funktioniert nicht, weil es Node.js 24 dafür nicht gibt.

## Konfiguration

`recordloom-deploy` liest seine Einstellungen aus
**`/etc/recordloom/recordloom.conf`**. Die Datei wird vom Installer angelegt
und kann von Hand bearbeitet werden. Sie ist kein Shell-Skript: Es zählen
nur Zeilen der Form `NAME="Wert"`, und die Werte werden geprüft (z.B. muss
`APP_DIR` mindestens zwei Ebenen tief liegen und darf kein Systemverzeichnis
sein). Bei einem ungültigen Wert bricht das Deployment mit einer Meldung ab.

```bash
sudo nano /etc/recordloom/recordloom.conf
sudo recordloom-deploy
```

| Variable         | Standard                                    | Bedeutung                                                   |
| ---------------- | ------------------------------------------- | ----------------------------------------------------------- |
| `APP_BRANCH`     | `main`                                      | Branch von recordLoom, der deployt wird                     |
| `APP_REPO`       | `git@github.com:leshaze/recordLoom.git`     | Git-Repository der App (SSH)                                |
| `APP_SSH_KEY`    | *(leer: `/etc/recordloom/deploy_key`)*      | Privater SSH-Schlüssel für das Repository, siehe unten      |
| `APP_DIR`        | `/var/www/recordLoom`                       | Installationsverzeichnis                                    |
| `APP_URL`        | *(vom Installer)*                           | Adresse der App (für die `.env` einer Neuinstallation)      |
| `APP_NAME`       | `recordLoom`                                | Name der App (für die `.env` einer Neuinstallation)         |
| `APP_TIMEZONE`   | `Europe/Berlin`                             | Zeitzone (für die `.env` einer Neuinstallation)             |
| `KEEP_BACKUPS`   | `14`                                        | Anzahl der aufbewahrten Datenbank-Sicherungen               |
| `SEED_DEMO_DATA` | `0`                                         | `1` = Demodaten bei der Erstinstallation einspielen         |
| `MAIL_BACKUP_BEFORE_DEPLOY` | `1`                              | `1` = vor jedem Update die Datenbank per Mail schicken, siehe [Updates](#updates) |
| `PHP_VERSION`    | *(vom Installer)*                           | PHP-Version, mit der `artisan` ausgeführt wird              |
| `NODE_MIN`       | *(vom Installer)*                           | Unterhalb dieser Node.js-Version warnt das Deploy-Skript    |

`PHP_VERSION` und `NODE_MIN` bestimmt der Installer bei jedem Lauf neu, alle
anderen Werte bleiben bei einem erneuten Lauf erhalten.

### Anderen Branch deployen

Dauerhaft: `APP_BRANCH` in `/etc/recordloom/recordloom.conf` ändern und
`sudo recordloom-deploy` ausführen.

Einmalig, ohne die Datei zu ändern (Umgebungsvariablen haben Vorrang vor
der Datei):

```bash
sudo APP_BRANCH=dev recordloom-deploy
```

Existiert der eingestellte Branch nicht mehr (z.B. weil er gemergt und
gelöscht wurde), deployt das Skript mit einer Warnung `main` und setzt
`APP_BRANCH` in der Datei auf `main` zurück.

### SSH-Schlüssel für das private Repository

recordLoom ist ein privates Repository. Der Server braucht deshalb einen
SSH-Schlüssel, der bei GitHub als **Deploy-Key** von recordLoom eingetragen
ist. Ein Deploy-Key gilt nur für dieses eine Repository und kann (ohne
„Allow write access“) nur lesen. Geht der Server verloren, wird nur dieser
Schlüssel bei GitHub gelöscht, das eigene GitHub-Konto bleibt unberührt.

#### 1. Schlüssel auf dem Server erzeugen

Als root auf dem Server bzw. im Container:

```bash
apt install -y openssh-client        # falls ssh-keygen fehlt
mkdir -p /etc/recordloom
ssh-keygen -t ed25519 -N "" -C "recordloom-deploy@$(hostname)" -f /etc/recordloom/deploy_key
chmod 600 /etc/recordloom/deploy_key
```

- `-N ""` = **keine Passphrase**. Das ist nötig, weil `recordloom-deploy`
  ohne Rückfragen läuft; ein Schlüssel mit Passphrase wird abgelehnt.
- `-C` ist nur ein Kommentar, an dem man den Schlüssel bei GitHub
  wiedererkennt.
- Es entstehen zwei Dateien: `/etc/recordloom/deploy_key` (privat, bleibt
  auf dem Server, nie weitergeben) und `/etc/recordloom/deploy_key.pub`
  (öffentlich, kommt zu GitHub).

Gibt es `/etc/recordloom/deploy_key` schon, fragt `ssh-keygen`, ob er
überschrieben werden soll. Mit `n` abbrechen, wenn der vorhandene Schlüssel
bereits bei GitHub eingetragen ist.

#### 2. Öffentlichen Schlüssel anzeigen

```bash
cat /etc/recordloom/deploy_key.pub
```

Die Ausgabe ist **eine** Zeile, etwa
`ssh-ed25519 AAAAC3Nza… recordloom-deploy@recordloom`. Die ganze Zeile
kopieren (in der Proxmox-Konsole markieren und mit Strg+C bzw. per
Rechtsklick kopieren; einfacher geht es über eine SSH-Verbindung vom eigenen
Rechner).

#### 3. Bei GitHub als Deploy-Key eintragen

1. Auf github.com das Repository **leshaze/recordLoom** öffnen (dafür sind
   Admin-Rechte am Repository nötig).
2. **Settings** → in der linken Spalte **Deploy keys** → **Add deploy key**.
3. **Title**: frei wählbar, z.B. `recordloom-container` oder der Hostname.
4. **Key**: die kopierte Zeile aus Schritt 2 einfügen.
5. **Allow write access** **nicht** anhaken – der Server muss nur lesen.
6. **Add key** klicken (GitHub fragt eventuell noch einmal nach dem
   Passwort bzw. der Zwei-Faktor-Bestätigung).

Direkter Link: `https://github.com/leshaze/recordLoom/settings/keys`.

#### 4. Zugriff testen

```bash
ssh -i /etc/recordloom/deploy_key -o IdentitiesOnly=yes -T git@github.com
```

Beim ersten Mal fragt SSH, ob der Host-Schlüssel von GitHub vertraut werden
soll: `yes` eingeben. GitHub antwortet mit „Hi leshaze/recordLoom! You've
successfully authenticated, but GitHub does not provide shell access.“ – das
ist der Erfolg (der Exit-Code 1 ist normal). Danach das Deployment starten
bzw. die Installation abschließen:

```bash
recordloom-deploy
```

#### Häufige Fehler

| Meldung | Ursache und Lösung |
| ------- | ------------------ |
| `Permission denied (publickey)` | Schlüssel nicht (oder bei einem anderen Repository) eingetragen, oder beim Kopieren abgeschnitten. Schritt 2 und 3 wiederholen |
| `Key is already in use` (bei GitHub) | Ein Deploy-Key darf bei GitHub nur einmal vorkommen. Für jeden Server einen eigenen Schlüssel erzeugen oder den alten Eintrag löschen |
| „… ist mit einer Passphrase geschützt“ (von `recordloom-deploy`) | Schlüssel neu erzeugen, diesmal mit `-N ""` |
| `ERROR: Repository not found.` | Der Schlüssel gehört zu einem anderen Repository, oder `APP_REPO` in `recordloom.conf` ist falsch |

#### Schlüssel austauschen

Neuen Schlüssel wie in Schritt 1 erzeugen (vorhandenen überschreiben), bei
GitHub unter *Deploy keys* den neuen eintragen und den alten **Delete**-en.
Ein gelöschter Deploy-Key funktioniert sofort nicht mehr – sinnvoll, wenn ein
Server ausgemustert wird oder der Schlüssel in falsche Hände geraten sein
könnte.

#### Welchen Schlüssel das Skript verwendet

Git läuft als `www-data`, der Schlüssel von root ist für diesen Benutzer
nicht lesbar. `recordloom-deploy` kopiert ihn deshalb nach
`/run/recordloom-ssh.*` (mit eigener SSH-Konfiguration und dem Host-Schlüssel
von GitHub) und löscht die Kopie direkt nach `git clone` bzw. `git fetch`,
also bevor Composer und npm starten. Verwendet wird:

1. `APP_SSH_KEY` aus `recordloom.conf`, falls gesetzt
2. sonst `/etc/recordloom/deploy_key`

Schlüssel aus `~/.ssh` werden nicht automatisch gesucht. Zeigt `APP_SSH_KEY`
in ein `.ssh`-Verzeichnis, warnt das Skript: Persönliche Schlüssel haben meist
Schreibzugriff auf alle eigenen Repositories.

**Umstellung einer bestehenden Installation**, die bisher ohne `APP_SSH_KEY`
einen persönlichen Schlüssel verwendet hat: `recordloom-deploy` bricht vor dem
Wartungsmodus mit einer Meldung ab. Einen Deploy-Key wie oben (Schritte 1 bis
3) anlegen und eintragen, danach `recordloom-deploy` erneut ausführen.

Ältere Installationen mit der früheren HTTPS-Adresse
stellt `recordloom-deploy` automatisch auf SSH um.

### Konfiguration der App (`.env`)

Die Einstellungen von recordLoom selbst stehen in `/var/www/recordLoom/.env`.
Bei einer Neuinstallation erzeugt `recordloom-deploy` sie aus
`.env.example` und setzt dabei u.a. `APP_ENV=production`, `APP_DEBUG=false`,
`APP_URL` (aus `recordloom.conf`), `APP_LOCALE=de`, `LOG_LEVEL=warning`
(tägliche Logdateien, 14 Tage) und `SESSION_SECURE_COOKIE=true`. Bei
späteren Läufen ergänzt es nur fehlende Werte, eigene Änderungen bleiben
erhalten.

`TRUSTED_HOSTS` nennt durch Komma getrennt die Namen und Adressen, unter
denen die App aufgerufen wird. Fehlt der Wert, trägt `recordloom-deploy` den
Host aus `APP_URL`, `<hostname>`, `<hostname>.local` und alle IPv4-Adressen
des Servers ein. Einen vorhandenen Wert ändert es nicht, warnt aber, wenn eine
aktuelle Adresse fehlt (z.B. nach einem Wechsel der IP-Adresse oder des
Hostnamens).

Mail-Server und Empfänger des Mail-Backups kann das Skript nicht kennen:
`BACKUP_MAIL_TO` bleibt leer und `MAIL_MAILER=log` aus `.env.example`. Beides
muss von Hand eingetragen werden, sonst bricht jedes Update ab (siehe
[Installation, Schritt 3](#installation)).

Nach jeder Änderung an der `.env` den Konfigurations-Cache neu aufbauen,
sonst bleibt die alte Konfiguration aktiv:

```bash
cd /var/www/recordLoom && sudo -u www-data php artisan optimize
```

Fehlt in einer älteren `.env` eine neue Variable von recordLoom, gilt der
Standardwert aus dem Code; er entspricht dem Wert in `.env.example`.
Nachtragen ist nur nötig, um etwas anderes einzustellen.

### Login und erster Admin

recordLoom startet mit Login (`RECORDLOOM_LOGIN=true`). Eine Registrierung
gibt es nicht, nach einer Neuinstallation existiert also noch kein Benutzer.
Den ersten Admin legt man so an (fragt nach dem Passwort):

```bash
cd /var/www/recordLoom
sudo -u www-data php artisan user:admin du@example.com --name="Dein Name"
```

Platten, die noch keinem Benutzer gehören (z.B. nach einem Umzug von einer
Version ohne Login), werden die Sammlung dieses Admins. Weitere Benutzer
lädt der Admin in der App unter *Verwaltung → Benutzer* ein; dafür muss das
Mail-Versenden eingerichtet sein.

Als Einzelplatz-App ohne Login: `RECORDLOOM_LOGIN=false` in der `.env`
setzen und `sudo recordloom-deploy` ausführen. Das ist nur sinnvoll, wenn die
App ausschließlich im eigenen Netz erreichbar ist.

### Hinter einem Reverse-Proxy

Steht vor dem Container ein Reverse-Proxy (z.B. Nginx Proxy Manager, Traefik
oder Caddy, etwa für einen Zugang von außen), muss recordLoom ihm vertrauen,
damit Links, Weiterleitungen und sichere Cookies stimmen:

```
TRUSTED_PROXIES=192.168.1.5        # IP-Adresse des Proxys, mehrere durch Komma getrennt
APP_URL=https://platten.example.org
TRUSTED_HOSTS=platten.example.org,recordloom,recordloom.local,192.0.2.10
```

nginx bremst Anfragen an `/login`, `/forgot-password` und `/reset-password`
je Client-Adresse (30 pro Minute, kurzzeitig bis 20 zusätzlich, danach Antwort
429). Hinter einem Proxy teilen sich sonst alle dessen Adresse. Deshalb den
Proxy in einer eigenen Datei eintragen, z.B.
`/etc/nginx/conf.d/recordloom-realip.conf` (der Installer überschreibt sie
nicht):

```nginx
set_real_ip_from 192.0.2.5;           # Adresse des Proxys
real_ip_header X-Forwarded-For;
```

Danach `sudo nginx -t && sudo systemctl reload nginx`.

In `TRUSTED_HOSTS` muss jeder Name stehen, den der Proxy an den Container
weiterreicht. Ein vorhandener Wert wird nicht automatisch ergänzt.

Leer (Standard) vertraut recordLoom keinem Proxy. `*` nur verwenden, wenn
der Container ausschließlich über den Proxy erreichbar ist.

## Updates

```bash
sudo recordloom-deploy            # nur, wenn sich etwas geändert hat
sudo recordloom-deploy --force    # immer alles neu bauen
sudo recordloom-deploy --no-mail-backup   # einmalig ohne Mail-Backup vorab
```

Das Skript holt zuerst den neuesten Stand aus Git. Hat sich seit dem letzten
erfolgreichen Lauf nichts geändert (Code, `recordloom.conf`, `.env`,
Deploy-Skript, PHP- und Node.js-Version), endet es nach wenigen Sekunden mit
„Bereits aktuell“, ohne Wartungsmodus. Sonst

1. schaltet es den Wartungsmodus ein,
2. schickt es die aktuelle Datenbank per Mail, genau wie das tägliche
   Mail-Backup des Schedulers (`php artisan backup:mail --force`, also auch
   ohne Änderung seit dem letzten Backup). **Nur wenn die Mail verschickt
   wurde, geht es weiter.** Schlägt der Versand fehl (z.B. `BACKUP_MAIL_TO`
   leer, `MAIL_MAILER=log` bzw. `array`, Mailserver nicht erreichbar,
   Anhang größer als
   `BACKUP_MAIL_MAX_MB`), bricht das Deployment ab, beendet den
   Wartungsmodus und die App läuft unverändert weiter. Die Mail wird noch mit
   dem bisherigen Code verschickt und liest die aktuelle `.env` (nicht die
   gecachte Konfiguration). Bei einer Neuinstallation ohne Datenbank entfällt
   der Schritt. Einmalig überspringen mit `--no-mail-backup`, dauerhaft
   abschalten mit `MAIL_BACKUP_BEFORE_DEPLOY="0"` in `recordloom.conf`,
3. setzt es den Code auf den Stand von `origin/<APP_BRANCH>`. Lokale Änderungen
   am Code werden vorher als Patch nach `/var/backups/recordloom/`
   gesichert und dann verworfen; `.env`, Datenbank und Cover bleiben erhalten,
4. führt es `composer install --no-dev` und `npm run build` aus; `npm ci`
   läuft nur, wenn sich `package-lock.json` oder Node.js geändert hat, und
   ohne die Install-Skripte der Pakete (`--ignore-scripts`),
5. sichert es die SQLite-Datenbank nach `/var/backups/recordloom/` und prüft
   die Sicherung (`PRAGMA integrity_check`); ist sie fehlerhaft, bricht es vor
   der Migration ab,
6. führt es `php artisan migrate --force` aus,
7. baut es die Laravel-Caches neu (`php artisan optimize`), schreibt den
   Cronjob für den Scheduler und lädt PHP-FPM neu,
8. beendet es den Wartungsmodus (auch wenn ein Schritt fehlschlägt) und
   prüft `https://localhost/up`.

Alle Befehle an der App laufen als `www-data`, dem Besitzer der App-Dateien,
und in einer eigenen Sitzung ohne Terminal (`setsid`). Strg+C wirkt deshalb
erst, wenn der laufende Schritt fertig ist.
Die Ausgabe jedes Laufs wird an `/var/log/recordloom-deploy.log` angehängt.
Es läuft immer nur ein Deployment gleichzeitig.

`recordloom-deploy` ist eine Kopie von `deploy.sh`. Neue Versionen des
Skripts kommen auf das System, wenn der Installer erneut läuft, oder direkt
mit den folgenden Befehlen. Installiert wird nur ein vollständig geladenes
Skript:

```bash
tmp="$(mktemp -d)"
curl -fsSLo "$tmp/deploy.sh" https://raw.githubusercontent.com/leshaze/deployLaravel/main/deploy.sh &&
    bash -n "$tmp/deploy.sh" &&
    [ "$(tail -n 1 "$tmp/deploy.sh")" = 'main "$@"' ] &&
    sudo install -m 755 "$tmp/deploy.sh" /usr/local/sbin/recordloom-deploy
rm -rf "$tmp"
```

### Automatische Sicherheitsupdates

Der Installer richtet `unattended-upgrades` ein, auch im Container. Täglich
werden Updates aus Debian-Security eingespielt, außerdem aus NodeSource und
Sury, falls diese Quellen eingerichtet sind. Ein Neustart passiert nie
automatisch; steht einer aus, weisen Installer und `recordloom-deploy` darauf
hin.

Composer ist kein apt-Paket und wird nur aktualisiert, wenn der Installer
erneut läuft. `recordloom-deploy` warnt bei jedem Lauf, wenn PHP (8.4.29 bzw.
8.5.14), Node.js (24.24.0) oder Composer (2.10.3) älter als die
Mindestversion sind.

```bash
sudo unattended-upgrade --dry-run --debug      # was würde eingespielt?
cat /var/log/unattended-upgrades/unattended-upgrades.log
```

Abschalten: Installer mit `ENABLE_AUTO_UPDATES=0` ausführen.

## Scheduler (Mail-Backup, Discogs-Preise)

`recordloom-deploy` schreibt `/etc/cron.d/recordloom` und prüft bei jedem
Lauf – auch wenn es sonst „Bereits aktuell“ ist –, ob die Datei stimmt und
cron läuft. Am Ende eines Updates zeigt es die geplanten Aufgaben an. Der Cronjob startet
jede Minute den Laravel-Scheduler als `www-data`:

```
* * * * * www-data cd /var/www/recordLoom && /usr/bin/php8.x artisan schedule:run >> /dev/null 2>&1
```

recordLoom prüft damit alle 15 Minuten, ob eine Aufgabe fällig ist, und holt
verpasste Läufe nach (z.B. wenn der Container aus war). Gesteuert wird das über die
`.env`:

| Variable                       | Wert vom Deploy | Bedeutung                                                     |
| ------------------------------ | --------------- | ------------------------------------------------------------- |
| `BACKUP_MAIL_TO`               | *(leer)*        | Empfänger des Mail-Backups – ohne Wert kein Backup (und kein Update, solange `MAIL_BACKUP_BEFORE_DEPLOY=1`) |
| `BACKUP_INTERVAL_DAYS`         | `1`             | Abstand der Mail-Backups in Tagen (nur wenn sich etwas geändert hat) |
| `DISCOGS_TOKEN`                | *(leer)*        | Persönlicher Token von discogs.com → Settings → Developers    |
| `DISCOGS_NIGHTLY_PRICES`       | `false`         | `true` = Discogs-Preise automatisch abgleichen                |
| `DISCOGS_PRICE_INTERVAL_HOURS` | `24`            | Abstand des Discogs-Preisabgleichs in Stunden                 |
| `QUEUE_CONNECTION`             | `database`      | Warteschlange für Benachrichtigungs-Mails, siehe unten        |

Weitere Einstellungen aus `.env.example`, die das Deploy-Skript nicht
anfasst (Standardwerte von recordLoom):

| Variable                 | Standard       | Bedeutung                                                       |
| ------------------------ | -------------- | --------------------------------------------------------------- |
| `BACKUP_MAIL_ENABLED`    | `true`         | `false` schaltet das Mail-Backup des Schedulers ab              |
| `BACKUP_MAIL_MAX_MB`     | `20`           | Größere Sicherungen werden nicht verschickt (Grenze des Mailservers beachten) |
| `BACKUP_LOG_FILES`       | `laravel*.log` | Diese Logdateien gehen mit der Backup-Mail mit und werden danach geleert; leer = keine |
| `BACKUP_LOG_MAX_KB`      | `2048`         | Pro Logdatei höchstens die letzten … KB in der Mail             |
| `BACKUP_COMPOSER_AUDIT`  | `true`         | Ergebnis von `composer audit` (bekannte Sicherheitslücken der PHP-Pakete) in der Backup-Mail; neue oder behobene Lücken schicken eine eigene Mail |
| `BACKUP_COMPOSER_BINARY` | `composer`     | Composer-Befehl; der Cronjob findet `/usr/local/bin/composer` bereits über seinen `PATH` |
| `DISCOGS_MARKETPLACE`    | `false`        | `true` = einzelne Platten auf dem Discogs-Marktplatz verkaufen (braucht `DISCOGS_TOKEN`) |

`BACKUP_LOG_*` und `BACKUP_COMPOSER_*` gibt es ab dem aktuellen Stand von
recordLoom `dev`. Die Logdateien schreibt das Deploy-Skript als tägliche
Dateien (`LOG_STACK=daily`, `LOG_DAILY_DAYS=14`), sie passen zum Muster
`laravel*.log`.

**Warteschlange (`queue:work`):** recordLoom verschickt Benachrichtigungs-Mails
nicht sofort beim Klick, sondern legt sie in eine Warteschlange in der
Datenbank. Der Scheduler startet jede Minute `queue:work --stop-when-empty`:
Der arbeitet die wartenden Mails ab und beendet sich, sobald die Schlange
leer ist (spätestens nach 4 Minuten). Ein dauerhaft laufender Worker ist so
nicht nötig. Mit `QUEUE_CONNECTION=sync` werden Mails direkt beim Klick
verschickt; die Aufgabe wird dann übersprungen. Ältere Installationen haben
noch `sync` in der `.env` – beides funktioniert, `database` hält die Seite
aber schnell, auch wenn der Mailserver langsam ist.

Für das Mail-Backup braucht es außerdem eine funktionierende
Mail-Konfiguration: `MAIL_MAILER`, `MAIL_HOST`, `MAIL_PORT`,
`MAIL_USERNAME`, `MAIL_PASSWORD`, `MAIL_FROM_ADDRESS` (Beispiel unter
[Installation, Schritt 3](#installation)).

Scheduler und Deploy-Skript verwenden denselben Befehl `backup:mail`: der
Scheduler mit `--if-due` (höchstens einmal pro `BACKUP_INTERVAL_DAYS` und nur
bei geänderten Daten), das Deploy-Skript mit `--force` (vor jedem Update,
auch ohne Änderung). Beide merken sich den gesendeten Stand, nach einem
Update schickt der Scheduler also keine zweite Mail mit denselben Daten.
`BACKUP_MAIL_ENABLED=false` schaltet nur den Scheduler ab; das Mail-Backup
vor Updates steuert `MAIL_BACKUP_BEFORE_DEPLOY` in `recordloom.conf`.

### Scheduler prüfen

```bash
cat /etc/cron.d/recordloom                          # Cronjob vorhanden?
systemctl status cron --no-pager                    # cron läuft?
journalctl -u cron --since "5 min ago" | grep schedule:run   # jede Minute ein Aufruf?

cd /var/www/recordLoom
sudo -u www-data php artisan schedule:list          # geplante Aufgaben
sudo -u www-data php artisan schedule:run           # einmal von Hand anstoßen
sudo -u www-data cat storage/app/private/schedule/last-runs.json   # letzte Läufe
```

`schedule:list` zeigt nur die Aufgaben, die aktiviert sind:
`backup:mail --if-due` nur mit gesetztem `BACKUP_MAIL_TO`,
`discogs:update-prices --if-due` nur mit `DISCOGS_TOKEN` und
`DISCOGS_NIGHTLY_PRICES=true`, `queue:work` nur ohne `QUEUE_CONNECTION=sync`.
Fehlt eine Aufgabe trotz richtiger `.env`, wurde nach der Änderung
`php artisan optimize` (bzw. `sudo recordloom-deploy`) vergessen.

Läuft eine Aufgabe trotz Eintrag nicht, kann eine Sperre von einem
abgebrochenen Lauf übrig sein (z.B. nach einem Stromausfall).
`withoutOverlapping` hält sie bis zu 24 Stunden. Freigeben mit:

```bash
sudo -u www-data php artisan schedule:clear-cache
```

Die Aufgaben lassen sich auch direkt starten:

```bash
sudo -u www-data php artisan backup:mail --force     # Backup sofort mailen
sudo -u www-data php artisan discogs:update-prices   # Preise sofort abgleichen
```

## Umzug vom Raspberry Pi in den Container

Der Container wird zuerst wie oben neu installiert. Danach kommen Datenbank,
Cover und `.env` vom Pi herüber. Der Pi muss dafür nicht auf dem neuesten
Stand sein: Die Migrationen laufen anschließend im Container.

**1. Auf dem Pi** die App anhalten (damit sich nichts mehr ändert) und die
Daten in ein Verzeichnis packen, das nur der eigene Benutzer lesen kann:

```bash
cd /var/www/recordLoom
sudo -u www-data php artisan down

umask 077
tmp="$(mktemp -d)"
copy="$(sudo -u www-data mktemp -d)"
sudo -u www-data sqlite3 database/database.sqlite ".backup '$copy/recordloom.sqlite'"
sudo -u www-data cat "$copy/recordloom.sqlite" >"$tmp/recordloom.sqlite"
sudo -u www-data rm -rf "$copy"
sudo tar -czf - .env storage/app/private >"$tmp/recordloom-files.tgz"
umask 022
echo "$tmp"      # diesen Pfad unten einsetzen
```

**2. Im Container** (als root) die Dateien vom Pi holen und einspielen
(`pi@192.0.2.20` durch Benutzer und Adresse des Pi ersetzen, `/tmp/tmp.XXXX`
durch den oben ausgegebenen Pfad):

```bash
tmp="$(mktemp -d)"
(umask 077; scp 'pi@192.0.2.20:/tmp/tmp.XXXX/*' "$tmp/")

cd /var/www/recordLoom
sudo -u www-data php artisan down
sudo -u www-data rm -f database/database.sqlite database/database.sqlite-wal database/database.sqlite-shm
sudo cat "$tmp/recordloom.sqlite" | sudo -u www-data tee database/database.sqlite >/dev/null
sudo cat "$tmp/recordloom-files.tgz" | sudo -u www-data tar -xzf - -C /var/www/recordLoom
sudo -u www-data nano .env     # APP_URL und TRUSTED_HOSTS prüfen
recordloom-deploy --force
```

Läuft alles, die Kopien auf **beiden** Geräten löschen (`rm -rf "$tmp"`, auf
dem Pi mit dem oben ausgegebenen Pfad). Sie enthalten `APP_KEY`, Zugangsdaten
und die Datenbank.

Die alte `.env` bringt `APP_KEY` sowie die Mail-, Backup- und
Discogs-Einstellungen mit. `recordloom-deploy` ergänzt fehlende Werte,
migriert die Datenbank und nimmt die App wieder online. Werte, die eine
Migration nicht exakt umwandeln kann (z.B. ein Datum wie „12.03.1974“),
hängt recordLoom an die Notiz des Datensatzes an.

**3. Auf dem Pi** danach den Scheduler abschalten, sonst verschickt er
weiter Backups. Haben Pi und Container denselben Hostnamen, den Pi am besten
ganz ausschalten: Sonst melden sich beide per mDNS, und einer wird zu
`<hostname>-2.local`.

```bash
sudo rm /etc/cron.d/recordloom
```

Eine Installation nach der alten Anleitung dieses Repositories (vor
`recordloom-deploy`) wird genauso umgezogen. Vorher auf dem Pi prüfen,
dass alle bisherigen Migrationen gelaufen sind:
`sudo -u www-data php artisan migrate:status`.

## Sicherheit

Die App-Dateien gehören `www-data`, dem Konto, unter dem auch die Web-App
läuft. Bei einer Lücke in der App muss dieses Konto als kompromittiert
gelten. Die Skripte sind darauf ausgelegt, dass daraus kein Root-Zugriff
wird:

- **root schreibt nicht im App-Verzeichnis.** `recordloom-deploy` läuft als
  root, führt aber alles, was Dateien der App anfasst (Git, Composer, npm,
  `artisan`, `.env`, Rechte, Datenbank-Sicherung), als `www-data` aus. Ein
  untergeschobener Symlink kann so keine Systemdatei treffen.
- **Der SSH-Schlüssel liegt nur beim Holen des Codes** für `www-data`
  lesbar vor. Verwendet wird ein Deploy-Key (nur dieses Repository, nur
  lesen), nicht der persönliche GitHub-Schlüssel.
- **Datenbank, Uploads, Logs und `.env`** sind für andere Benutzer des
  Systems nicht lesbar; Sicherungen liegen in einem Verzeichnis nur für root.
- **nginx** liefert nur `public/` aus, führt ausschließlich `index.php` aus,
  sperrt versteckte Dateien, setzt Sicherheits-Header auf allen Antworten und
  bremst die Anmeldeseiten.
- **Anfragen sind auf 1 MB begrenzt**, nur beim Hochladen von Covern und
  CSV-Dateien auf 20 MB.
- **PHP-FPM ist eingeschränkt:** Die Web-App kann keine Programme starten
  (`disable_functions`), und systemd schränkt den Dienst ein
  (`NoNewPrivileges`, `PrivateTmp`, `ProtectHome`, `ProtectSystem`). Startet
  er damit nicht (in LXC möglich), entfernt der Installer die
  systemd-Einschränkungen wieder und warnt. Mit `MAIL_MAILER=sendmail` kann
  die Web-App deshalb keine Mails verschicken, `smtp` verwenden.
- **Einstellungen werden geprüft**, bevor sie in Befehle, Cron- oder
  nginx-Konfiguration gelangen.

Was bleibt: `www-data` kann den Code der App ändern (bis zum nächsten
Deployment, das den Stand aus Git wiederherstellt). Der Installer vertraut
den Paketquellen von Debian, NodeSource, Sury und Composer sowie diesem
Repository (`curl … | bash`) über HTTPS.

## Fehlersuche

| Problem                                   | Lösung                                                         |
| ----------------------------------------- | -------------------------------------------------------------- |
| „Kein Zugriff auf git@github.com:…“       | Deploy-Key bei GitHub hinterlegt? Mit `ssh -i <schlüssel> -T git@github.com` testen; siehe [SSH-Schlüssel](#ssh-schlüssel-für-das-private-repository) |
| „Ungültige Einstellung: …“                | Der genannte Wert in `/etc/recordloom/recordloom.conf` bzw. beim Aufruf enthält unerlaubte Zeichen oder einen unzulässigen Pfad |
| „Der SSH-Schlüssel … ist … mit einer Passphrase geschützt“ | Schlüssel ohne Passphrase verwenden, z.B. einen eigenen Deploy-Key (siehe [Installation](#installation)) |
| „Es läuft bereits ein Deployment.“        | Ein anderer Lauf von `recordloom-deploy` ist noch aktiv; abwarten |
| Installer bricht ab                       | Meldung im Terminal bzw. in `/var/log/recordloom-install.log`; der Installer kann einfach erneut gestartet werden |
| Deploy bricht ab                          | Die Ausgabe steht auch in `/var/log/recordloom-deploy.log`. Der Wartungsmodus wird trotzdem beendet. Fehler beheben und `sudo recordloom-deploy` erneut ausführen, bis es durchläuft – vorher können Code und Datenbank auf unterschiedlichem Stand sein |
| „Das Mail-Backup ist fehlgeschlagen“     | Es wurde nichts geändert. `BACKUP_MAIL_TO` und `MAIL_*` in der `.env` prüfen, testen mit `cd /var/www/recordLoom && sudo -u www-data php artisan backup:mail --force`; notfalls `sudo recordloom-deploy --no-mail-backup` |
| Warnung „… startet mit den systemd-Einschränkungen nicht“ | Die App läuft ohne sie. In Proxmox **Nesting** aktivieren und den Installer erneut ausführen |
| „429 Too Many Requests“ bei der Anmeldung | Kurz warten. Hinter einem Reverse-Proxy `set_real_ip_from` eintragen, siehe [Hinter einem Reverse-Proxy](#hinter-einem-reverse-proxy) |
| „400 Bad Request“                         | Der aufgerufene Name bzw. die IP-Adresse fehlt in `TRUSTED_HOSTS` in der `.env`: ergänzen, dann `sudo recordloom-deploy` |
| Fehlerseite / HTTP 500                    | `sudo tail -n 50 /var/www/recordLoom/storage/logs/laravel-$(date +%F).log` |
| `.env` geändert, aber keine Wirkung       | `sudo recordloom-deploy` (erkennt die Änderung) oder schneller `cd /var/www/recordLoom && sudo -u www-data php artisan optimize` |
| „Bereits aktuell“, es soll aber neu gebaut werden | `sudo recordloom-deploy --force`               |
| Warnung „PHP / Node.js / Composer … ist älter als …“ | Installer erneut ausführen                          |
| Im Container starten Dienste nicht (z.B. nginx, php-fpm, cron) | In Proxmox unter *Container → Options → Features* **Nesting** aktivieren und den Container neu starten |
| App im Netz nicht erreichbar              | Proxmox-Firewall des Containers bzw. Datacenters: TCP 80 und 443 erlauben |
| Links in Mails zeigen auf die falsche Adresse | `APP_URL` in der `.env` korrigieren, danach `php artisan optimize` |
| `<hostname>.local` nicht erreichbar       | `systemctl status avahi-daemon` im Container; Proxmox-Firewall: UDP 5353 erlauben; auf dem Rechner `ping <hostname>.local` testen (Android kann `.local` oft nicht) |
| Warnung „Lokale Änderungen … verworfen“   | Die Änderungen liegen als `local-changes-*.patch` in `/var/backups/recordloom/` |

### Datenbank-Sicherung zurückspielen

Das Deploy-Skript sichert die Datenbank vor jeder Migration nach
`/var/backups/recordloom/database-<Datum>-<Zeit>.sqlite`:

```bash
cd /var/www/recordLoom
sudo -u www-data php artisan down
sudo -u www-data rm -f database/database.sqlite database/database.sqlite-wal database/database.sqlite-shm
sudo cat /var/backups/recordloom/database-<Datum>-<Zeit>.sqlite | sudo -u www-data tee database/database.sqlite >/dev/null
sudo -u www-data php artisan up
```

Die Dateien `-wal` und `-shm` gehören zum alten Stand und müssen mit
gelöscht werden.

Stammt die Sicherung von vor einem Update, danach
`sudo recordloom-deploy --force` ausführen, damit die Migrationen des aktuellen Codes erneut auf die
Datenbank angewendet werden.

### Skripte aus einem anderen Branch von deployLaravel testen

Der Installer lädt `deploy.sh` standardmäßig aus `main`. Für einen anderen
Branch beide URLs anpassen (`<branch>` ersetzen):

```bash
curl -fsSL https://raw.githubusercontent.com/leshaze/deployLaravel/<branch>/installer.sh \
  | sudo DEPLOY_SCRIPT_URL=https://raw.githubusercontent.com/leshaze/deployLaravel/<branch>/deploy.sh bash
```

Aus einem Klon (`git clone -b <branch> https://github.com/leshaze/deployLaravel.git`
und `sudo ./deployLaravel/installer.sh`) wird automatisch das `deploy.sh`
daneben verwendet.

### Prüfungen in GitHub Actions

Bei jedem Push und Pull-Request laufen `bash -n`, `shellcheck` und
[gitleaks](https://github.com/gitleaks/gitleaks) über die ganze Historie
(`.github/workflows/ci.yml`). Dependabot schlägt wöchentlich neue Versionen der
Actions vor. Die gitleaks-Version samt Prüfsumme steht in der Workflow-Datei und
wird von Hand erhöht.

## Dateien und Pfade

| Was                         | Pfad                                                  |
| --------------------------- | ----------------------------------------------------- |
| Einstellungen des Deploys   | `/etc/recordloom/recordloom.conf`                     |
| Deploy-Key (privat / öffentlich) | `/etc/recordloom/deploy_key`, `/etc/recordloom/deploy_key.pub` |
| SSH-Kopie beim Holen des Codes | `/run/recordloom-ssh.*` (wird danach gelöscht)      |
| Deploy-Skript               | `/usr/local/sbin/recordloom-deploy`                   |
| App                         | `/var/www/recordLoom`                                 |
| Konfiguration der App       | `/var/www/recordLoom/.env`                            |
| Datenbank                   | `/var/www/recordLoom/database/database.sqlite`        |
| Cover-Bilder                | `/var/www/recordLoom/storage/app/private/covers`      |
| Laravel-Logs                | `/var/www/recordLoom/storage/logs/`                   |
| Datenbank-Sicherungen, Patches | `/var/backups/recordloom/`                         |
| Scheduler-Cronjob           | `/etc/cron.d/recordloom`                              |
| Automatische Updates        | `/etc/apt/apt.conf.d/52recordloom-unattended`, `20auto-upgrades` |
| Installer-Protokoll         | `/var/log/recordloom-install.log`                     |
| Deploy-Protokoll            | `/var/log/recordloom-deploy.log`                      |
| Zuletzt deployter Stand     | `/etc/recordloom/last-deploy`                         |
| nginx                       | `/etc/nginx/sites-available/recordloom`, `conf.d/recordloom-limits.conf`, `snippets/recordloom-headers.conf` |
| Zertifikat                  | `/etc/ssl/recordloom/`                                |
| PHP-Einstellungen           | `/etc/php/<Version>/fpm/conf.d/99-recordloom.ini`     |
| Einschränkungen für PHP-FPM | `/etc/systemd/system/php<Version>-fpm.service.d/recordloom.conf` |
| fail2ban (nur Raspberry Pi) | `/etc/fail2ban/jail.d/recordloom.local`               |
| SSH (kein Root-Login, nur wenn root gesperrt) | `/etc/ssh/sshd_config.d/10-recordloom.conf` |
| Caches von Composer und npm | `/var/lib/recordloom/`                                |
