#!/usr/bin/env bash
#
# Vollautomatische Einrichtung von recordLoom auf einem frischen Debian 13
# (z.B. Proxmox-LXC-Container) oder Raspberry Pi OS (Bookworm/Trixie).
#
# Aufruf als root:
#   curl -fsSL https://raw.githubusercontent.com/leshaze/deployLaravel/main/installer.sh | bash
# bzw. als Benutzer mit sudo-Rechten: ... | sudo bash
#
# Alle Einstellungen können per Umgebungsvariable überschrieben werden, z.B.:
#   curl -fsSL .../installer.sh | APP_URL=https://platten.example.lan bash
#
# Das Skript ist idempotent: ein erneuter Aufruf bringt System und App auf
# den aktuellen Stand, ohne Daten zu verlieren.

# Alles steckt in main(), damit bash bei "curl | bash" das komplette Skript
# einliest, bevor ein Befehl stdin lesen kann.
main() {
    set -Eeuo pipefail
    exec </dev/null

    CONF_DIR=/etc/recordloom

    # ------------------------------------------------------------------ Config
    # Bei einem erneuten Lauf bleiben die Werte aus recordloom.conf erhalten,
    # sofern sie nicht per Umgebungsvariable überschrieben werden.
    APP_NAME="${APP_NAME:-$(conf_get APP_NAME)}"
    APP_REPO="${APP_REPO:-$(conf_get APP_REPO)}"
    APP_BRANCH="${APP_BRANCH:-$(conf_get APP_BRANCH)}"
    APP_DIR="${APP_DIR:-$(conf_get APP_DIR)}"
    APP_TIMEZONE="${APP_TIMEZONE:-$(conf_get APP_TIMEZONE)}"
    SEED_DEMO_DATA="${SEED_DEMO_DATA:-$(conf_get SEED_DEMO_DATA)}"
    APP_SSH_KEY="${APP_SSH_KEY:-$(conf_get APP_SSH_KEY)}"
    APP_URL="${APP_URL:-$(conf_get APP_URL)}"
    KEEP_BACKUPS="${KEEP_BACKUPS:-$(conf_get KEEP_BACKUPS)}"
    KEEP_BACKUPS="${KEEP_BACKUPS:-14}"
    MAIL_BACKUP_BEFORE_DEPLOY="${MAIL_BACKUP_BEFORE_DEPLOY:-$(conf_get MAIL_BACKUP_BEFORE_DEPLOY)}"
    MAIL_BACKUP_BEFORE_DEPLOY="${MAIL_BACKUP_BEFORE_DEPLOY:-1}"
    # Sicherheitsupdates des Systems automatisch einspielen (auch im Container).
    ENABLE_AUTO_UPDATES="${ENABLE_AUTO_UPDATES:-$(conf_get ENABLE_AUTO_UPDATES)}"
    ENABLE_AUTO_UPDATES="${ENABLE_AUTO_UPDATES:-1}"
    APP_NAME="${APP_NAME:-recordLoom}"
    # recordLoom ist privat: Zugriff per SSH mit Deploy-Key (siehe README).
    # Die frühere HTTPS-Adresse funktioniert ohne Anmeldung nicht mehr.
    [ "$APP_REPO" = "https://github.com/leshaze/recordLoom.git" ] && APP_REPO=""
    APP_REPO="${APP_REPO:-git@github.com:leshaze/recordLoom.git}"
    APP_BRANCH="${APP_BRANCH:-main}"
    APP_DIR="${APP_DIR:-/var/www/recordLoom}"
    # Läuft das System in einem Container (z.B. Proxmox LXC)? Dort sind
    # Firewall, fail2ban, mDNS und Hostname Sache des Hosts.
    IS_CONTAINER=0
    if systemd-detect-virt --container --quiet 2>/dev/null || grep -qa 'container=' /proc/1/environ 2>/dev/null; then
        IS_CONTAINER=1
    fi
    local container_default=1
    [ "$IS_CONTAINER" = "1" ] && container_default=0
    # Neuer Hostname (leer = unverändert lassen). In einem Proxmox-Container
    # wird der Hostname in Proxmox gesetzt.
    APP_HOSTNAME="${APP_HOSTNAME:-}"
    # mDNS (avahi): die App ist unter https://<hostname>.local erreichbar.
    # Funktioniert auch im Proxmox-Container (Bridge ins LAN).
    ENABLE_MDNS="${ENABLE_MDNS:-1}"
    APP_TIMEZONE="${APP_TIMEZONE:-Europe/Berlin}"
    # PHP-Version (leer = Version der Distribution, sofern 8.4 oder 8.5,
    # sonst 8.4 aus dem Sury-Repository). recordLoom (Laravel 13 / Symfony 8)
    # benötigt PHP >= 8.4.1.
    PHP_VERSION="${PHP_VERSION:-}"
    # Node.js-Hauptversion aus NodeSource, falls die Distribution kein
    # Node.js >= NODE_MIN mitbringt. recordLoom benötigt Node.js 24
    # (@zxing/library für den Barcode-Scan).
    NODE_MAJOR="${NODE_MAJOR:-24}"
    NODE_MIN="${NODE_MIN:-24.24.0}"
    SWAP_SIZE_MB="${SWAP_SIZE_MB:-1024}"
    ENABLE_FIREWALL="${ENABLE_FIREWALL:-$container_default}"
    ENABLE_FAIL2BAN="${ENABLE_FAIL2BAN:-$container_default}"
    # root-Passwort sperren und Root-Login per SSH verbieten. "auto" = nur,
    # wenn es einen anderen Benutzer mit sudo-Rechten gibt (sonst würde man
    # sich z.B. in einem frischen Container aussperren).
    LOCK_ROOT="${LOCK_ROOT:-auto}"
    DISABLE_WIFI_POWERSAVE="${DISABLE_WIFI_POWERSAVE:-1}"
    # Raspberry Pi OS erzeugt beim ersten Start bereits eigene SSH-Schlüssel.
    REGENERATE_SSH_KEYS="${REGENERATE_SSH_KEYS:-0}"
    SEED_DEMO_DATA="${SEED_DEMO_DATA:-0}"
    DEPLOY_SCRIPT_URL="${DEPLOY_SCRIPT_URL:-https://raw.githubusercontent.com/leshaze/deployLaravel/main/deploy.sh}"

    LOG_FILE=/var/log/recordloom-install.log
    CERT_DIR=/etc/ssl/recordloom

    if [ "$(id -u)" -ne 0 ]; then
        echo "Bitte als root bzw. mit sudo ausführen." >&2
        exit 1
    fi

    touch "$LOG_FILE"
    chmod 640 "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
    trap 'error "Abbruch in Zeile $LINENO (Befehl: $BASH_COMMAND). Details: $LOG_FILE"' ERR
    validate_settings

    # Eigenes Verzeichnis für Downloads, die als root ausgeführt werden -
    # nicht unter festen Namen im für alle beschreibbaren /tmp.
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT

    export DEBIAN_FRONTEND=noninteractive
    export NEEDRESTART_MODE=a

    step "Starte Installation von $APP_NAME ($(date))"
    # shellcheck disable=SC1091
    . /etc/os-release
    info "System: $PRETTY_NAME ($(dpkg --print-architecture))$([ "$IS_CONTAINER" = "1" ] && echo ", Container")"

    # ------------------------------------------------------------ System update
    step "System aktualisieren"
    apt_get update
    apt_get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
    apt_install ca-certificates curl git openssh-client unzip openssl sqlite3 cron sudo
    systemctl enable --now cron
    if [ "$ENABLE_MDNS" = "1" ]; then
        setup_mdns
    fi

    # ------------------------------------------------------- Hostname/Zeitzone
    if [ -n "$APP_HOSTNAME" ] && [ "$(hostname)" != "$APP_HOSTNAME" ] && [ "$IS_CONTAINER" = "1" ]; then
        warn "Im Container den Hostnamen bitte in Proxmox setzen (Container → DNS) - APP_HOSTNAME wird ignoriert"
    elif [ -n "$APP_HOSTNAME" ] && [ "$(hostname)" != "$APP_HOSTNAME" ]; then
        step "Hostname auf $APP_HOSTNAME setzen"
        hostnamectl set-hostname "$APP_HOSTNAME"
        if grep -q '^127\.0\.1\.1' /etc/hosts; then
            sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$APP_HOSTNAME/" /etc/hosts
        else
            printf '127.0.1.1\t%s\n' "$APP_HOSTNAME" >>/etc/hosts
        fi
        if [ "$ENABLE_MDNS" = "1" ]; then
            systemctl restart avahi-daemon || true
        fi
    fi
    step "Zeitzone auf $APP_TIMEZONE setzen"
    timedatectl set-timezone "$APP_TIMEZONE" || warn "Zeitzone konnte nicht gesetzt werden"

    # -------------------------------------------------------------------- Swap
    # Der Vite-Build braucht auf Modellen mit wenig RAM zusätzlichen Swap.
    if [ -f /etc/dphys-swapfile ] && command -v dphys-swapfile >/dev/null; then
        step "Swap auf ${SWAP_SIZE_MB} MB setzen"
        if grep -q '^#\?CONF_SWAPSIZE=' /etc/dphys-swapfile; then
            sed -i "s/^#\?CONF_SWAPSIZE=.*/CONF_SWAPSIZE=$SWAP_SIZE_MB/" /etc/dphys-swapfile
        else
            echo "CONF_SWAPSIZE=$SWAP_SIZE_MB" >>/etc/dphys-swapfile
        fi
        dphys-swapfile swapoff || true
        dphys-swapfile setup
        dphys-swapfile swapon
    else
        info "dphys-swapfile nicht vorhanden - Swap wird nicht verändert (im Container legt Proxmox ihn fest)"
    fi

    # ------------------------------------------------------ WLAN Energiesparen
    if [ "$DISABLE_WIFI_POWERSAVE" = "1" ] && [ -e /sys/class/net/wlan0 ]; then
        step "WLAN-Energiesparmodus deaktivieren"
        if [ -d /etc/NetworkManager/conf.d ]; then
            printf '[connection]\nwifi.powersave = 2\n' >/etc/NetworkManager/conf.d/99-recordloom-wifi-powersave.conf
        fi
        apt_install iw
        iw dev wlan0 set power_save off || true
    fi

    # --------------------------------------------------------------------- PHP
    step "PHP installieren"
    if [ -z "$PHP_VERSION" ]; then
        local distro_php
        distro_php="$(apt-cache depends php-fpm 2>/dev/null | grep -oP 'php\K[0-9]+\.[0-9]+(?=-fpm)' | head -n1 || true)"
        case "$distro_php" in
            8.4 | 8.5) PHP_VERSION="$distro_php" ;;
            *) PHP_VERSION=8.4 ;;
        esac
    fi
    if ! apt-cache show "php${PHP_VERSION}-fpm" >/dev/null 2>&1; then
        info "php${PHP_VERSION} nicht in der Distribution - Sury-Repository wird eingerichtet"
        curl -fsSLo "$TMP_DIR/debsuryorg-archive-keyring.deb" https://packages.sury.org/debsuryorg-archive-keyring.deb
        dpkg -i "$TMP_DIR/debsuryorg-archive-keyring.deb"
        echo "deb [signed-by=/usr/share/keyrings/deb.sury.org-php.gpg] https://packages.sury.org/php/ ${VERSION_CODENAME} main" \
            >/etc/apt/sources.list.d/php-sury.list
        apt_get update
    fi
    info "Verwende PHP $PHP_VERSION"
    # Was recordLoom braucht: sqlite3 (Datenbank), mbstring/xml (Laravel,
    # dompdf), gd (Cover, PDF-Bilder), curl (Discogs), intl (Zahlen- und
    # Datumsformate von Laravel). Zip-Archive entpackt Composer mit unzip.
    local php_pkgs=(fpm cli common sqlite3 mbstring xml curl gd intl)
    php_pkgs=("${php_pkgs[@]/#/php${PHP_VERSION}-}")
    # Ab PHP 8.5 ist OPcache fest eingebaut und kein eigenes Paket mehr.
    if apt-cache show "php${PHP_VERSION}-opcache" >/dev/null 2>&1; then
        php_pkgs+=("php${PHP_VERSION}-opcache")
    fi
    apt_install "${php_pkgs[@]}"
    update-alternatives --set php "/usr/bin/php${PHP_VERSION}" >/dev/null 2>&1 || true

    cat >"/etc/php/${PHP_VERSION}/fpm/conf.d/99-recordloom.ini" <<'EOF'
; recordLoom: Bild-Uploads und PDF-Erzeugung (dompdf)
upload_max_filesize = 16M
post_max_size = 20M
memory_limit = 256M
max_execution_time = 120
expose_php = Off
opcache.enable = 1
opcache.memory_consumption = 64
opcache.max_accelerated_files = 10000
opcache.validate_timestamps = 1
opcache.jit = disable
; Die Web-App startet keine Programme. Gilt nur für FPM, nicht für artisan,
; Composer und den Scheduler.
disable_functions = exec,passthru,shell_exec,system,proc_open,popen,pcntl_exec
display_errors = Off
session.use_strict_mode = 1
EOF
    restrict_php_fpm

    # ---------------------------------------------------------------- Composer
    step "Composer installieren"
    if command -v composer >/dev/null; then
        composer self-update --2 --no-interaction || warn "composer self-update fehlgeschlagen"
    else
        local expected actual
        expected="$(curl -fsSL https://composer.github.io/installer.sig)"
        curl -fsSLo "$TMP_DIR/composer-setup.php" https://getcomposer.org/installer
        actual="$(sha384sum "$TMP_DIR/composer-setup.php" | cut -d' ' -f1)"
        if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
            error "Composer-Installer: Prüfsumme stimmt nicht"
            exit 1
        fi
        php "$TMP_DIR/composer-setup.php" --quiet --install-dir=/usr/local/bin --filename=composer
    fi
    composer --version

    # ---------------------------------------------------------- Node.js / npm
    step "Node.js und npm installieren"
    local node_candidate
    node_candidate="$(apt-cache policy nodejs 2>/dev/null | awk '/Candidate:/ {print $2}')"
    if [ -f /etc/apt/sources.list.d/nodesource.list ] ||
        ! dpkg --compare-versions "${node_candidate:-0}" ge "$NODE_MIN"; then
        info "Node.js der Distribution (${node_candidate:-keins}) ist zu alt - NodeSource $NODE_MAJOR.x wird eingerichtet"
        case "$(dpkg --print-architecture)" in
            arm64 | amd64) ;;
            *)
                error "NodeSource unterstützt $(dpkg --print-architecture) nicht - bitte ein 64-bit-System (amd64/arm64) verwenden"
                exit 1
                ;;
        esac
        apt_install gpg
        install -d -m 755 /etc/apt/keyrings
        curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key |
            gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
        echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
            >/etc/apt/sources.list.d/nodesource.list
        apt_get update
        # Das nodejs-Paket von NodeSource bringt npm mit und kollidiert mit
        # dem npm-Paket der Distribution.
        apt_get purge npm || true
        apt_install nodejs
        apt_get autoremove --purge
    else
        apt_install nodejs npm
    fi
    if ! dpkg --compare-versions "$(node -p 'process.versions.node')" ge "$NODE_MIN"; then
        error "Node.js $(node -v) ist zu alt (benötigt wird >= $NODE_MIN)"
        exit 1
    fi
    info "Node.js $(node -v), npm $(npm -v)"

    # ------------------------------------------------------------------ nginx
    step "nginx mit HTTPS (selbst signiertes Zertifikat) einrichten"
    apt_install nginx
    local host first_ip ip
    host="$(hostname)"
    first_ip=""
    for ip in $(hostname -I 2>/dev/null); do
        case "$ip" in *:*) ;; *) first_ip="${first_ip:-$ip}" ;; esac
    done
    # Adresse der App (Links in Mails, Weiterleitungen). Ohne mDNS die erste
    # IPv4-Adresse - bei einem DNS-Namen im Netz besser APP_URL setzen.
    if [ -z "$APP_URL" ]; then
        if [ "$ENABLE_MDNS" = "1" ] || [ -z "$first_ip" ]; then
            APP_URL="https://${host}.local"
        else
            APP_URL="https://${first_ip}"
        fi
    fi
    # Ohne IPv6 im Kernel (in Containern häufig) würde nginx an [::] scheitern.
    local listen6_http="" listen6_https=""
    if [ -f /proc/net/if_inet6 ]; then
        listen6_http="listen [::]:80 default_server;"
        listen6_https="listen [::]:443 ssl default_server;"
    fi
    install -d -m 755 "$CERT_DIR"
    if [ ! -s "$CERT_DIR/recordloom.crt" ]; then
        local san="DNS:${host},DNS:${host}.local,DNS:localhost,IP:127.0.0.1"
        local url_host="${APP_URL#*://}"
        url_host="${url_host%%[:/]*}"
        case "$url_host" in
            "$host" | "$host.local" | localhost | [0-9]*.[0-9]*.[0-9]*.[0-9]*) ;;
            *) san="$san,DNS:$url_host" ;;
        esac
        for ip in $(hostname -I 2>/dev/null); do
            case "$ip" in *:*) ;; *) san="$san,IP:$ip" ;; esac
        done
        openssl req -x509 -nodes -newkey rsa:2048 -days 3650 \
            -keyout "$CERT_DIR/recordloom.key" -out "$CERT_DIR/recordloom.crt" \
            -subj "/CN=${host}" -addext "subjectAltName=$san"
        chmod 600 "$CERT_DIR/recordloom.key"
    else
        info "Zertifikat existiert bereits - übersprungen"
    fi

    # Die Sicherheits-Header stehen in einer eigenen Datei: Ein add_header in
    # einem location-Block verdrängt sonst alle Header des server-Blocks.
    install -d -m 755 /etc/nginx/snippets
    cat >/etc/nginx/snippets/recordloom-headers.conf <<'EOF'
# Generiert von deployLaravel/installer.sh
add_header X-Frame-Options "SAMEORIGIN" always;
add_header X-Content-Type-Options "nosniff" always;
add_header Referrer-Policy "same-origin" always;
EOF
    # Anfragebremse für Anmeldung und Passwort-Zurücksetzen (je Client-Adresse).
    cat >/etc/nginx/conf.d/recordloom-limits.conf <<'EOF'
# Generiert von deployLaravel/installer.sh
limit_req_zone $binary_remote_addr zone=recordloom_auth:1m rate=30r/m;
EOF
    cat >/etc/nginx/sites-available/recordloom <<EOF
# Generiert von deployLaravel/installer.sh
server {
    listen 80 default_server;
    ${listen6_http}
    server_name _;
    server_tokens off;
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl default_server;
    ${listen6_https}
    server_name _;
    server_tokens off;
    root ${APP_DIR}/public;

    ssl_certificate ${CERT_DIR}/recordloom.crt;
    ssl_certificate_key ${CERT_DIR}/recordloom.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_timeout 1d;
    ssl_session_cache shared:SSL:10m;
    ssl_session_tickets off;

    include snippets/recordloom-headers.conf;

    index index.php;
    charset utf-8;
    client_max_body_size 1m;

    gzip on;
    gzip_types text/css application/javascript application/json image/svg+xml;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    # Gebremst, bevor PHP startet. Auch mit Schrägstrich am Ende.
    location ~ ^/login/*\$ {
        limit_req zone=recordloom_auth burst=20 nodelay;
        limit_req_status 429;
        try_files \$uri /index.php?\$query_string;
    }

    location ~ ^/forgot-password/*\$ {
        limit_req zone=recordloom_auth burst=20 nodelay;
        limit_req_status 429;
        try_files \$uri /index.php?\$query_string;
    }

    location ~ ^/reset-password(/|\$) {
        limit_req zone=recordloom_auth burst=20 nodelay;
        limit_req_status 429;
        try_files \$uri /index.php?\$query_string;
    }

    # Größere Anfragen nur dort, wo Cover und CSV-Dateien hochgeladen werden.
    location ~ ^/records(/[0-9]+|/import)?/*\$ {
        client_max_body_size 20M;
        try_files \$uri /index.php?\$query_string;
    }

    location /build/ {
        expires 1y;
        access_log off;
        include snippets/recordloom-headers.conf;
        add_header Cache-Control "public, immutable";
    }

    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }

    error_page 404 /index.php;

    # Nur intern (über try_files) erreichbar. Das Größenlimit hat die Location
    # davor schon geprüft, hier gilt deshalb das höchste.
    location ~ ^/index\.php(/|\$) {
        internal;
        client_max_body_size 20M;
        fastcgi_pass unix:/run/php/php${PHP_VERSION}-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        include fastcgi_params;
        # Die App sieht die Adresse der Verbindung, auch wenn nginx hinter
        # einem Reverse-Proxy per set_real_ip_from die Client-Adresse ermittelt.
        fastcgi_param REMOTE_ADDR \$realip_remote_addr;
        fastcgi_param HTTP_PROXY "";
        fastcgi_hide_header X-Powered-By;
        # Diese Header setzt nginx selbst (sonst stünden sie doppelt da).
        fastcgi_hide_header X-Frame-Options;
        fastcgi_hide_header X-Content-Type-Options;
        fastcgi_hide_header Referrer-Policy;
        fastcgi_read_timeout 120s;
    }

    # Andere PHP-Dateien weder ausführen noch als Quelltext ausliefern.
    location ~ \.php\$ {
        return 404;
    }

    location ~ /\.(?!well-known).* {
        deny all;
    }
}
EOF
    rm -f /etc/nginx/sites-enabled/default
    # Ältere, von Hand angelegte Seiten für die App (z.B. "recordLoom" mit
    # server_name recordloom.local und altem PHP-Socket) hätten Vorrang vor
    # dieser Seite und werden deshalb deaktiviert (die Datei bleibt erhalten).
    local site
    for site in /etc/nginx/sites-enabled/*; do
        [ -e "$site" ] || [ -L "$site" ] || continue
        [ "$(basename "$site")" = recordloom ] && continue
        if [ ! -e "$site" ] || grep -q "$APP_DIR" "$site"; then
            info "Alte nginx-Seite $(basename "$site") wird deaktiviert"
            rm -f "$site"
        fi
    done
    ln -sf /etc/nginx/sites-available/recordloom /etc/nginx/sites-enabled/recordloom
    nginx -t
    systemctl enable nginx
    systemctl reload-or-restart nginx

    # ---------------------------------------------------- Automatische Updates
    setup_auto_updates

    # -------------------------------------------------------------- Hardening
    if [ "$LOCK_ROOT" = "auto" ]; then
        if getent group sudo | cut -d: -f4 | grep -q '[^[:space:]]'; then
            LOCK_ROOT=1
        else
            LOCK_ROOT=0
            warn "Kein Benutzer mit sudo-Rechten vorhanden - root wird nicht gesperrt"
        fi
    fi
    if [ "$LOCK_ROOT" = "1" ]; then
        step "Root-Konto sperren und Root-Login per SSH deaktivieren"
        passwd -l root
        if [ -d /etc/ssh/sshd_config.d ]; then
            printf 'PermitRootLogin no\n' >/etc/ssh/sshd_config.d/10-recordloom.conf
        fi
    fi
    if [ "$REGENERATE_SSH_KEYS" = "1" ]; then
        info "SSH-Hostschlüssel werden neu erzeugt"
        rm -f /etc/ssh/ssh_host_*
        ssh-keygen -A
    fi
    if command -v sshd >/dev/null && sshd -t; then
        systemctl reload ssh || systemctl reload sshd || true
    fi

    if [ "$ENABLE_FIREWALL" = "1" ]; then
        step "Firewall (ufw) einrichten"
        apt_install ufw
        ufw allow OpenSSH >/dev/null || ufw allow 22/tcp >/dev/null
        ufw allow 80/tcp >/dev/null
        ufw allow 443/tcp >/dev/null
        if [ "$ENABLE_MDNS" = "1" ]; then
            ufw allow 5353/udp >/dev/null # mDNS (<hostname>.local)
        fi
        ufw --force enable
    elif [ "$IS_CONTAINER" = "1" ]; then
        info "Container: keine Firewall im Container - bitte die Proxmox-Firewall verwenden"
    fi

    if [ "$ENABLE_FAIL2BAN" = "1" ]; then
        step "fail2ban einrichten"
        # nftables: Debian sperrt Angreifer per nftables (banaction).
        apt_install fail2ban python3-systemd nftables
        # Seit Bookworm gibt es kein /var/log/auth.log mehr -> journald nutzen.
        cat >/etc/fail2ban/jail.d/recordloom.local <<'EOF'
[sshd]
enabled = true
backend = systemd
maxretry = 5
bantime = 1h
EOF
        systemctl enable fail2ban
        systemctl restart fail2ban
    fi

    # ------------------------------------------------------------------ Deploy
    step "Deploy-Skript installieren"
    install -d -m 755 "$CONF_DIR"
    cat >"$CONF_DIR/recordloom.conf" <<EOF
# Einstellungen für recordloom-deploy (geschrieben von deployLaravel/installer.sh).
# Nur Zeilen der Form NAME="Wert"; die Datei wird nicht als Shell-Skript ausgeführt.
# Änderungen bleiben bei einem erneuten Lauf des Installers erhalten.
# Danach "recordloom-deploy" (als root) ausführen.
APP_NAME="$APP_NAME"
APP_REPO="$APP_REPO"
APP_SSH_KEY="$APP_SSH_KEY"
APP_BRANCH="$APP_BRANCH"
APP_DIR="$APP_DIR"
APP_URL="$APP_URL"
APP_TIMEZONE="$APP_TIMEZONE"
PHP_VERSION="$PHP_VERSION"
NODE_MIN="$NODE_MIN"
SEED_DEMO_DATA="$SEED_DEMO_DATA"
KEEP_BACKUPS="$KEEP_BACKUPS"
MAIL_BACKUP_BEFORE_DEPLOY="$MAIL_BACKUP_BEFORE_DEPLOY"
ENABLE_AUTO_UPDATES="$ENABLE_AUTO_UPDATES"
EOF
    local script_dir=""
    if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    fi
    if [ -n "$script_dir" ] && [ -f "$script_dir/deploy.sh" ]; then
        install -m 755 "$script_dir/deploy.sh" /usr/local/sbin/recordloom-deploy
    else
        # Erst prüfen, dann installieren: ein abgebrochener Download soll
        # nicht als halbes Skript in /usr/local/sbin landen.
        curl -fsSLo "$TMP_DIR/deploy.sh" "$DEPLOY_SCRIPT_URL"
        if ! bash -n "$TMP_DIR/deploy.sh" || ! grep -q '^main "\$@"$' "$TMP_DIR/deploy.sh"; then
            error "Das heruntergeladene Deploy-Skript ist unvollständig ($DEPLOY_SCRIPT_URL)"
            exit 1
        fi
        install -m 755 "$TMP_DIR/deploy.sh" /usr/local/sbin/recordloom-deploy
    fi

    # Privates Repository per SSH: ohne vorhandenen Schlüssel einen Deploy-Key
    # erzeugen. Er muss erst bei GitHub eingetragen werden, deshalb wird dann
    # noch nicht deployt.
    case "$APP_REPO" in
        git@* | ssh://*)
            # Dieselbe Regel wie in recordloom-deploy: automatisch nur der
            # Deploy-Key, andere Schlüssel nur über APP_SSH_KEY.
            case "$APP_SSH_KEY" in
                */.ssh/*) warn "APP_SSH_KEY liegt in einem .ssh-Verzeichnis - besser einen eigenen Deploy-Key verwenden" ;;
            esac
            if [ -z "$APP_SSH_KEY" ] && [ ! -f "$CONF_DIR/deploy_key" ]; then
                step "Deploy-Key für das private Repository erzeugen"
                ssh-keygen -q -t ed25519 -N "" -C "recordloom-deploy@$(hostname)" -f "$CONF_DIR/deploy_key"
                chmod 600 "$CONF_DIR/deploy_key"
                trap - ERR
                echo
                echo -e "\e[93mDiesen öffentlichen Schlüssel bei GitHub hinterlegen:\e[0m"
                echo "  Repository → Settings → Deploy keys → Add deploy key (ohne Schreibzugriff)"
                echo
                cat "$CONF_DIR/deploy_key.pub"
                echo
                echo "Schlüssel aus ~/.ssh werden nicht automatisch verwendet (siehe README)."
                echo "Danach die Installation abschließen mit:  recordloom-deploy"
                echo "Log: $LOG_FILE"
                exit 0
            fi
            ;;
    esac

    step "recordLoom deployen"
    /usr/local/sbin/recordloom-deploy

    trap - ERR
    step "Fertig"
    echo -e "\e[92m$APP_NAME ist betriebsbereit:\e[0m"
    echo "  $APP_URL"
    for ip in $(hostname -I 2>/dev/null); do
        case "$ip" in *:*) ;; *) [ "https://$ip" = "$APP_URL" ] || echo "  https://$ip" ;; esac
    done
    echo "Hinweis: Das Zertifikat ist selbst signiert - der Browser zeigt einmalig eine Warnung."
    echo "Updates einspielen: recordloom-deploy (als root)"
    if [ -f /var/run/reboot-required ]; then
        warn "Nach den Updates steht ein Neustart aus - bitte bei Gelegenheit neu starten (reboot)"
    fi
    echo "Log: $LOG_FILE"
}

# Die Werte landen in Befehlen und Dateien, die als root verwendet werden
# (chown -R, nginx- und Cron-Konfiguration, recordloom.conf), deshalb sind
# nur unverdächtige Zeichen erlaubt.
validate_settings() {
    local bad="" flag
    [[ "$APP_NAME" =~ ^[A-Za-z0-9\ ._-]+$ ]] || bad="APP_NAME ($APP_NAME)"
    [[ "$APP_REPO" =~ ^(git@[A-Za-z0-9.-]+:[A-Za-z0-9._/-]+|(ssh|https)://[A-Za-z0-9@._:/-]+|(file://)?/[A-Za-z0-9._/-]+)$ ]] ||
        bad="APP_REPO ($APP_REPO)"
    [[ "$APP_BRANCH" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ && "$APP_BRANCH" != *..* ]] || bad="APP_BRANCH ($APP_BRANCH)"
    # Mindestens zwei Ebenen tief und kein Systemverzeichnis: APP_DIR wird
    # rekursiv dem Webserver-Benutzer übereignet.
    [[ "$APP_DIR" =~ ^/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+$ && "$APP_DIR" != *..* ]] || bad="APP_DIR ($APP_DIR)"
    case "$APP_DIR" in
        /bin/* | /boot/* | /dev/* | /etc/* | /lib*/* | /proc/* | /root/* | /run/* | /sbin/* | /sys/* | /usr/* | /var/lib/* | /var/log/* | /var/backups/*)
            bad="APP_DIR ($APP_DIR)"
            ;;
    esac
    [[ -z "$APP_URL" || "$APP_URL" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._/-]*)?$ ]] || bad="APP_URL ($APP_URL)"
    [[ "$APP_TIMEZONE" =~ ^[A-Za-z0-9_+/-]+$ ]] || bad="APP_TIMEZONE ($APP_TIMEZONE)"
    [[ -z "$APP_SSH_KEY" || "$APP_SSH_KEY" =~ ^/[A-Za-z0-9._/@+-]+$ ]] || bad="APP_SSH_KEY ($APP_SSH_KEY)"
    [[ -z "$APP_HOSTNAME" || "$APP_HOSTNAME" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || bad="APP_HOSTNAME ($APP_HOSTNAME)"
    [[ -z "$PHP_VERSION" || "$PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] || bad="PHP_VERSION ($PHP_VERSION)"
    [[ "$NODE_MAJOR" =~ ^[0-9]+$ ]] || bad="NODE_MAJOR ($NODE_MAJOR)"
    [[ "$NODE_MIN" =~ ^[0-9]+(\.[0-9]+)*$ ]] || bad="NODE_MIN ($NODE_MIN)"
    [[ "$SWAP_SIZE_MB" =~ ^[0-9]{1,6}$ ]] || bad="SWAP_SIZE_MB ($SWAP_SIZE_MB)"
    [[ "$KEEP_BACKUPS" =~ ^[0-9]{1,4}$ ]] || bad="KEEP_BACKUPS ($KEEP_BACKUPS)"
    [[ "$LOCK_ROOT" =~ ^(auto|0|1)$ ]] || bad="LOCK_ROOT ($LOCK_ROOT)"
    [[ "$DEPLOY_SCRIPT_URL" =~ ^https://[A-Za-z0-9._/-]+$ ]] || bad="DEPLOY_SCRIPT_URL ($DEPLOY_SCRIPT_URL)"
    for flag in SEED_DEMO_DATA MAIL_BACKUP_BEFORE_DEPLOY ENABLE_AUTO_UPDATES ENABLE_MDNS ENABLE_FIREWALL ENABLE_FAIL2BAN DISABLE_WIFI_POWERSAVE REGENERATE_SSH_KEYS; do
        [[ "${!flag}" =~ ^[01]$ ]] || bad="$flag (${!flag})"
    done
    if [ -n "$bad" ]; then
        error "Ungültige Einstellung: $bad"
        exit 1
    fi
}

# conf_get KEY: Wert aus /etc/recordloom/recordloom.conf (leer, wenn nicht vorhanden)
conf_get() {
    [ -f "$CONF_DIR/recordloom.conf" ] || return 0
    sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$CONF_DIR/recordloom.conf" | tail -n1
}

# PHP-FPM per systemd einschränken und (neu) starten. In manchen Containern
# (LXC) startet der Dienst damit nicht, dann bleibt es ohne Einschränkungen.
restrict_php_fpm() {
    local service="php${PHP_VERSION}-fpm"
    local dir="/etc/systemd/system/${service}.service.d"
    local dropin="$dir/recordloom.conf"
    install -d -m 755 "$dir"
    {
        echo '# Generiert von deployLaravel/installer.sh'
        echo '[Service]'
        echo 'NoNewPrivileges=yes'
        echo 'ProtectSystem=full'
        # Beides würde eine App unter diesen Verzeichnissen unsichtbar machen.
        case "$APP_DIR" in
            /tmp/* | /var/tmp/*) ;;
            *) echo 'PrivateTmp=yes' ;;
        esac
        case "$APP_DIR" in
            /home/*) ;;
            *) echo 'ProtectHome=yes' ;;
        esac
    } >"$dropin"
    chmod 644 "$dropin"
    systemctl daemon-reload
    systemctl enable "$service"
    if ! systemctl restart "$service" || ! systemctl is-active --quiet "$service"; then
        rm -f "$dropin"
        systemctl daemon-reload
        systemctl reset-failed "$service" || true
        systemctl restart "$service"
        warn "$service startet mit den systemd-Einschränkungen nicht - sie wurden entfernt (in LXC möglich)"
    fi
}

# Sicherheitsupdates per unattended-upgrades einspielen, ohne automatischen
# Neustart. Composer ist kein apt-Paket und wird nur vom Installer aktualisiert.
setup_auto_updates() {
    local conf=/etc/apt/apt.conf.d/52recordloom-unattended
    local periodic=/etc/apt/apt.conf.d/20auto-upgrades
    if [ "$ENABLE_AUTO_UPDATES" != "1" ]; then
        rm -f "$conf"
        if [ -f "$periodic" ] && grep -q 'deployLaravel' "$periodic"; then
            rm -f "$periodic"
        fi
        info "Automatische Updates sind abgeschaltet (ENABLE_AUTO_UPDATES=0)"
        return 0
    fi
    step "Automatische Sicherheitsupdates einrichten"
    apt_install unattended-upgrades
    {
        echo '// Generiert von deployLaravel/installer.sh'
        echo 'Unattended-Upgrade::Origins-Pattern {'
        # ${distro_codename} ersetzt unattended-upgrades selbst.
        # shellcheck disable=SC2016
        echo '    "origin=Debian,codename=${distro_codename},label=Debian-Security";'
        # shellcheck disable=SC2016
        echo '    "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";'
        if [ -f /etc/apt/sources.list.d/nodesource.list ]; then
            echo '    "site=deb.nodesource.com";'
        fi
        if [ -f /etc/apt/sources.list.d/php-sury.list ]; then
            echo '    "site=packages.sury.org";'
        fi
        echo '};'
        echo 'Unattended-Upgrade::Automatic-Reboot "false";'
    } >"$conf"
    printf '%s\n' '// Generiert von deployLaravel/installer.sh' \
        'APT::Periodic::Update-Package-Lists "1";' \
        'APT::Periodic::Unattended-Upgrade "1";' >"$periodic"
    chmod 644 "$conf" "$periodic"
    systemctl enable --now apt-daily.timer apt-daily-upgrade.timer ||
        warn "apt-Timer konnten nicht aktiviert werden: systemctl status apt-daily.timer"
}

# avahi für <hostname>.local einrichten. Die Begrenzung "rlimit-nproc" lässt
# avahi in Containern scheitern; damit ein Fehlstart nicht die Paket-
# installation abbricht, wird der Dienst erst nach der Anpassung gestartet.
setup_mdns() {
    local conf=/etc/avahi/avahi-daemon.conf
    if ! dpkg -s avahi-daemon >/dev/null 2>&1; then
        # Eine vorhandene policy-rc.d (z.B. in Container-Images) verhindert
        # den Start bereits und bleibt unangetastet.
        local own_policy=0
        if [ ! -e /usr/sbin/policy-rc.d ]; then
            own_policy=1
            printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
            chmod 755 /usr/sbin/policy-rc.d
        fi
        apt_install avahi-daemon || true
        if [ "$own_policy" = "1" ]; then
            rm -f /usr/sbin/policy-rc.d
        fi
    fi
    if [ -f "$conf" ]; then
        sed -i 's/^rlimit-nproc=/#rlimit-nproc=/' "$conf"
    fi
    systemctl enable avahi-daemon >/dev/null 2>&1 || true
    if systemctl restart avahi-daemon && systemctl is-active --quiet avahi-daemon; then
        info "mDNS aktiv: $(hostname).local"
    else
        warn "avahi-daemon läuft nicht - $(hostname).local ist nicht erreichbar (Adresse: IP bzw. APP_URL)"
        ENABLE_MDNS=0
    fi
}

apt_get() {
    apt-get -y -q -o DPkg::Lock::Timeout=600 "$@"
}

# Pakete ohne "Empfehlungen" installieren: Die bringen sonst z.B. xauth und
# X11-Bibliotheken (über openssh-client), Perl- und Desktop-Hilfsprogramme
# (über npm) oder Übersetzungen mit, die ein Server nicht braucht. Was davon
# wirklich nötig ist, steht ausdrücklich in der Paketliste.
apt_install() {
    apt_get install --no-install-recommends "$@"
}
step() { echo -e "\n\e[96m==> $*\e[0m"; }
info() { echo -e "\e[90m    $*\e[0m"; }
warn() { echo -e "\e[93m    WARNUNG: $*\e[0m"; }
error() { echo -e "\e[91mFEHLER: $*\e[0m" >&2; }

main "$@"
