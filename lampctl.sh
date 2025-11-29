#!/bin/bash

# Native LAMP Control Panel + Virtual Host Manager
# For Ubuntu with Apache, PHP, MySQL/MariaDB (no XAMPP)
# MIT License – Copyright (c) 2025 Attila

set -e

# === CONFIGURATION ===
APACHE_SITES_AVAILABLE="/etc/apache2/sites-available"
APACHE_SITES_ENABLED="/etc/apache2/sites-enabled"
HOSTS_FILE="/etc/hosts"
VHOST_MARKER="# LAMPCTL VHOST:"
PROJECTS_BASE="/var/www/html"

# Detect MySQL or MariaDB service name
if systemctl list-unit-files | grep -q "^mysql\.service"; then
    DB_SERVICE="mysql"
elif systemctl list-unit-files | grep -q "^mariadb\.service"; then
    DB_SERVICE="mariadb"
else
    # Default fallback (most common)
    DB_SERVICE="mysql"
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Determine if an action requires root
needs_root() {
    local action="$1"
    [[ "$action" == "add" || "$action" == "remove" || \
       "$action" == "start" || "$action" == "stop" || "$action" == "restart" || \
       "$action" == "startdb" || "$action" == "stopdb" || "$action" == "restartdb" ]]
}

# Auto-relaunch with sudo if needed
if needs_root "$1" && [ "$EUID" -ne 0 ]; then
    echo -e "${YELLOW}This action requires root privileges.${NC}"
    echo "Restarting with sudo..."
    exec sudo "$0" "$@"
fi

# === HELPERS ===

log() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

error() {
    echo -e "${RED}[ERROR]${NC} $1" >&2
    exit 1
}

backup_vhost() {
    local site_file="$1"
    local backup="${site_file}.bak"
    if [ ! -f "$backup" ]; then
        cp "$site_file" "$backup"
        log "Backup created: $backup"
    fi
}

domain_valid() {
    local domain="$1"
    [[ "$domain" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?\.[a-zA-Z]{2,}$ ]]
}

vhost_exists() {
    local domain="$1"
    [ -f "$APACHE_SITES_AVAILABLE/${domain}.conf" ]
}

list_vhosts() {
    if ! ls "$APACHE_SITES_AVAILABLE"/*.conf >/dev/null 2>&1; then
        log "No virtual hosts found."
        return 0
    fi

    echo -e "${BLUE}Managed Virtual Hosts:${NC}"
    for file in "$APACHE_SITES_AVAILABLE"/*.conf; do
        if grep -q "^${VHOST_MARKER}" "$file" 2>/dev/null; then
            basename "$file" .conf
        fi
    done
}

apache_running() {
    systemctl is-active --quiet apache2
}

db_running() {
    systemctl is-active --quiet "$DB_SERVICE"
}

# === APACHE ACTIONS ===

start_apache() {
    log "Starting Apache..."
    systemctl start apache2
    log "Apache started."
}

stop_apache() {
    log "Stopping Apache..."
    systemctl stop apache2
    log "Apache stopped."
}

restart_apache() {
    log "Restarting Apache..."
    systemctl restart apache2
    log "Apache restarted."
}

# === DATABASE ACTIONS ===

start_db() {
    log "Starting ${DB_SERVICE}..."
    systemctl start "$DB_SERVICE"
    log "${DB_SERVICE^} started."
}

stop_db() {
    log "Stopping ${DB_SERVICE}..."
    systemctl stop "$DB_SERVICE"
    log "${DB_SERVICE^} stopped."
}

restart_db() {
    log "Restarting ${DB_SERVICE}..."
    systemctl restart "$DB_SERVICE"
    log "${DB_SERVICE^} restarted."
}

# === VIRTUAL HOST ACTIONS ===

add_vhost() {
    read -rp "Enter project path (relative to /var/www/html, e.g., myapp): " REL_PATH
    REL_PATH=$(echo "$REL_PATH" | sed 's#^/##')

    if [[ -z "$REL_PATH" ]]; then
        error "Project path cannot be empty."
    fi

    PROJECT_DIR="$PROJECTS_BASE/$REL_PATH"
    if [ ! -d "$PROJECT_DIR" ]; then
        read -rp "Directory '$PROJECT_DIR' does not exist. Create it? (Y/N): " -n1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            mkdir -p "$PROJECT_DIR"
            log "Created directory: $PROJECT_DIR"
        else
            error "Aborted. Please create the project directory first."
        fi
    fi

    DOCROOT="$PROJECT_DIR"
    if [ -d "$PROJECT_DIR/public" ]; then
        DOCROOT="$PROJECT_DIR/public"
        log "Detected Laravel/Composer project – using 'public/' as document root."
    elif [ -f "$PROJECT_DIR/wp-config.php" ] || [ -f "$PROJECT_DIR/index.php" ]; then
        log "Detected WordPress or standard PHP project – using root as document root."
    fi

    read -rp "Enter domain (e.g., myapp.test): " VHOST_NAME
    VHOST_NAME=$(echo "$VHOST_NAME" | tr '[:upper:]' '[:lower:]' | xargs)

    if ! domain_valid "$VHOST_NAME"; then
        error "Invalid domain. Use format like 'myapp.test'."
    fi

    if vhost_exists "$VHOST_NAME"; then
        error "Virtual host '$VHOST_NAME' already exists."
    fi

    VHOST_FILE="$APACHE_SITES_AVAILABLE/${VHOST_NAME}.conf"

    cat > "$VHOST_FILE" <<EOF
${VHOST_MARKER} $VHOST_NAME
<VirtualHost *:80>
    ServerName $VHOST_NAME
    DocumentRoot $DOCROOT

    <Directory $DOCROOT>
        Options Indexes FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    ErrorLog \${APACHE_LOG_DIR}/${VHOST_NAME}_error.log
    CustomLog \${APACHE_LOG_DIR}/${VHOST_NAME}_access.log combined
</VirtualHost>
EOF

    log "Virtual host config created: $VHOST_FILE"
    a2ensite "$VHOST_NAME" >/dev/null 2>&1
    log "Site enabled."

    if ! grep -q "127\.0\.0\.1[[:space:]]\+$VHOST_NAME$" "$HOSTS_FILE"; then
        echo "127.0.0.1 $VHOST_NAME" >> "$HOSTS_FILE"
        log "Added $VHOST_NAME to $HOSTS_FILE"
    else
        warn "Entry for $VHOST_NAME already exists in $HOSTS_FILE."
    fi

    log "Virtual host '$VHOST_NAME' created successfully."

    if apache_running; then
        read -rp "Reload Apache now? (Y/N): " -n1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            systemctl reload apache2
            log "Apache reloaded."
        else
            warn "Remember to reload/restart Apache for changes to take effect."
        fi
    else
        warn "Apache is not running. Start it to use the new vhost."
    fi
}

remove_vhost() {
    list_vhosts
    echo
    read -rp "Enter domain to remove: " VHOST_NAME
    VHOST_NAME=$(echo "$VHOST_NAME" | tr '[:upper:]' '[:lower:]' | xargs)

    if [[ -z "$VHOST_NAME" ]]; then
        warn "No domain entered. Aborting."
        return 1
    fi

    VHOST_FILE="$APACHE_SITES_AVAILABLE/${VHOST_NAME}.conf"

    if ! vhost_exists "$VHOST_NAME"; then
        error "Virtual host '$VHOST_NAME' not found."
    fi

    a2dissite "$VHOST_NAME" >/dev/null 2>&1
    rm -f "$VHOST_FILE"
    rm -f "$APACHE_SITES_ENABLED/${VHOST_NAME}.conf"

    sed -i "\\|127\.0\.0\.1[[:space:]]\+$VHOST_NAME\$|d" "$HOSTS_FILE"

    log "Removed virtual host '$VHOST_NAME'."

    if apache_running; then
        read -rp "Reload Apache now? (Y/N): " -n1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            systemctl reload apache2
            log "Apache reloaded."
        fi
    fi
}

# === MENU ===

show_menu() {
    clear
    echo -e "${GREEN}LAMP Control Panel${NC}"
    echo "==================="
    echo "1. Start Apache"
    echo "2. Stop Apache"
    echo "3. Restart Apache"
    echo "4. Start MySQL/MariaDB"
    echo "5. Stop MySQL/MariaDB"
    echo "6. Restart MySQL/MariaDB"
    echo "7. Add Virtual Host"
    echo "8. List / Remove Virtual Hosts"
    echo "9. Exit"
    echo
    read -rp "Choose an option [1-9]: " choice
}

main() {
    while true; do
        show_menu
        case "$choice" in
            1) start_apache ;;
            2) stop_apache ;;
            3) restart_apache ;;
            4) start_db ;;
            5) stop_db ;;
            6) restart_db ;;
            7) add_vhost ;;
            8) remove_vhost ;;
            9) log "Goodbye!"; exit 0 ;;
            *)
                warn "Invalid option. Press Enter to continue..."
                read -r
                ;;
        esac
        echo
        read -rp "Press Enter to return to menu..."
    done
}

# === CLI MODE ===
if [[ $# -gt 0 ]]; then
    case "$1" in
        start)     start_apache ;;
        stop)      stop_apache ;;
        restart)   restart_apache ;;
        startdb)   start_db ;;
        stopdb)    stop_db ;;
        restartdb) restart_db ;;
        add)       add_vhost ;;
        list)      list_vhosts ;;
        remove)    remove_vhost ;;
        *)
            error "Usage: $0 [start|stop|restart|startdb|stopdb|restartdb|add|list|remove]"
            ;;
    esac
else
    main
fi
