#!/bin/bash
#
# VPS Bootstrap Script for Debian 12/13
# Designed for Netcup VPS hosting web business
#
# Run as root on fresh VPS:
#   curl -sLO https://raw.githubusercontent.com/USERNAME/REPO/main/bootstrap.sh
#   chmod +x bootstrap.sh && ./bootstrap.sh
#
set -euo pipefail

# === DEFAULTS ===
DEFAULT_USER="admin"
DEFAULT_SSH_PORT="2222"
DEFAULT_TIMEZONE="Europe/London"

# === COLOURS ===
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# === FUNCTIONS ===
log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

prompt() {
    local var_name="$1"
    local prompt_text="$2"
    local default_val="${3:-}"

    if [ -n "$default_val" ]; then
        read -p "$prompt_text [$default_val]: " input
        eval "$var_name=\"${input:-$default_val}\""
    else
        while true; do
            read -p "$prompt_text: " input
            if [ -n "$input" ]; then
                eval "$var_name=\"$input\""
                break
            fi
            echo "This field is required."
        done
    fi
}

check_root() {
    if [ "$EUID" -ne 0 ]; then
        log_error "This script must be run as root"
        exit 1
    fi
}

check_debian() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        if [[ "$ID" != "debian" ]]; then
            log_warn "This script is designed for Debian. Detected: $ID $VERSION_ID"
            read -p "Continue anyway? [y/N] " -n 1 -r
            echo ""
            if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                exit 1
            fi
        else
            log_info "Detected: $PRETTY_NAME"
        fi
    fi
}

# === PRE-FLIGHT CHECKS ===
check_root
check_debian

echo ""
echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}  VPS Bootstrap Script${NC}"
echo -e "${CYAN}  Debian 12/13 + Docker + Caddy Stack${NC}"
echo -e "${CYAN}========================================${NC}"
echo ""
echo "Please provide configuration details:"
echo ""

# === INTERACTIVE CONFIGURATION ===
prompt NEW_USER "Admin username" "$DEFAULT_USER"
prompt ADMIN_EMAIL "Admin email (for SSL certs)"
prompt SSH_PORT "SSH port" "$DEFAULT_SSH_PORT"
prompt TIMEZONE "Timezone" "$DEFAULT_TIMEZONE"

echo ""
echo "----------------------------------------"
echo "Configuration summary:"
echo "  Username:  $NEW_USER"
echo "  Email:     $ADMIN_EMAIL"
echo "  SSH Port:  $SSH_PORT"
echo "  Timezone:  $TIMEZONE"
echo "----------------------------------------"
echo ""
read -p "Continue with these settings? [y/N] " -n 1 -r
echo ""
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    log_warn "Aborted."
    exit 1
fi

# === MAIN SETUP ===

log_info "Updating system packages..."
apt update && apt upgrade -y

log_info "Setting timezone to $TIMEZONE..."
timedatectl set-timezone "$TIMEZONE"

# Create admin user
log_info "Creating user $NEW_USER..."
if ! id "$NEW_USER" &>/dev/null; then
    adduser --gecos "" "$NEW_USER"
    usermod -aG sudo "$NEW_USER"
    log_info "User $NEW_USER created and added to sudo group"
else
    log_warn "User $NEW_USER already exists, skipping creation"
fi

# Install essential packages (sudo not always present on Debian minimal)
log_info "Installing essential packages..."
apt install -y \
    sudo \
    ufw \
    fail2ban \
    unattended-upgrades \
    apt-listchanges \
    curl \
    wget \
    git \
    htop \
    ncdu \
    tree \
    nano \
    apt-transport-https \
    ca-certificates \
    gnupg \
    lsb-release \
    rsync

# Install Docker
log_info "Installing Docker..."
if ! command -v docker &>/dev/null; then
    curl -fsSL https://get.docker.com | sh
    usermod -aG docker "$NEW_USER"
    systemctl enable docker
    log_info "Docker installed successfully"
else
    log_warn "Docker already installed, skipping"
fi

# Configure UFW firewall
log_info "Configuring UFW firewall..."
ufw default deny incoming
ufw default allow outgoing
ufw allow "$SSH_PORT"/tcp comment 'SSH'
ufw allow 80/tcp comment 'HTTP'
ufw allow 443/tcp comment 'HTTPS'
ufw --force enable
log_info "Firewall enabled"

# Configure SSH hardening
log_info "Hardening SSH configuration..."

# Backup original config
cp /etc/ssh/sshd_config /etc/ssh/sshd_config.backup

# Apply hardening
cat > /etc/ssh/sshd_config.d/hardening.conf << EOF
# SSH Hardening Configuration
Port $SSH_PORT
PermitRootLogin no
MaxAuthTries 3
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
PasswordAuthentication yes
PermitEmptyPasswords no
ChallengeResponseAuthentication no
UsePAM yes
X11Forwarding no
PrintMotd no
ClientAliveInterval 300
ClientAliveCountMax 2
AllowUsers $NEW_USER
EOF

# Check if SSH key exists before disabling password auth
if [ -f "/home/$NEW_USER/.ssh/authorized_keys" ] && [ -s "/home/$NEW_USER/.ssh/authorized_keys" ]; then
    sed -i 's/PasswordAuthentication yes/PasswordAuthentication no/' /etc/ssh/sshd_config.d/hardening.conf
    log_info "SSH key found - password authentication disabled"
else
    log_warn "No SSH key found for $NEW_USER - password authentication remains enabled"
    log_warn "Add your SSH key, then manually disable password auth"
fi

systemctl restart sshd
log_info "SSH configuration updated (port $SSH_PORT)"

# Configure Fail2Ban
log_info "Configuring Fail2Ban..."
cat > /etc/fail2ban/jail.local << EOF
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
ignoreip = 127.0.0.1/8

[sshd]
enabled = true
port = $SSH_PORT
filter = sshd
logpath = /var/log/auth.log
maxretry = 3
EOF

systemctl enable fail2ban
systemctl restart fail2ban
log_info "Fail2Ban configured and running"

# Enable automatic security updates (Debian-specific config)
log_info "Enabling automatic security updates..."
cat > /etc/apt/apt.conf.d/20auto-upgrades << EOF
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

# Configure unattended-upgrades for Debian security updates
cat > /etc/apt/apt.conf.d/51unattended-upgrades-custom << EOF
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=\${distro_codename}-security,label=Debian-Security";
    "origin=Debian,codename=\${distro_codename},label=Debian";
};
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "false";
EOF

# Create directory structure
log_info "Creating directory structure..."
mkdir -p /srv/{caddy/data,caddy/config,sites,databases/mariadb/data,scripts,backups}
chown -R "$NEW_USER":"$NEW_USER" /srv

# Create Docker networks
log_info "Creating Docker networks..."
docker network create web 2>/dev/null || log_warn "Network 'web' already exists"
docker network create database 2>/dev/null || log_warn "Network 'database' already exists"

# Create Caddy docker-compose.yml
log_info "Creating Caddy configuration..."
cat > /srv/caddy/docker-compose.yml << 'EOF'
services:
  caddy:
    image: caddy:2-alpine
    container_name: caddy
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - ./data:/data
      - ./config:/config
      - /srv/sites:/srv/sites:ro
    networks:
      - web

networks:
  web:
    external: true
EOF

# Create starter Caddyfile with user's email
cat > /srv/caddy/Caddyfile << EOF
# Global options
{
    email $ADMIN_EMAIL
}

# Example site - replace with your domains
# example.com {
#     reverse_proxy container-name:80
#     encode gzip
# }
EOF

chown -R "$NEW_USER":"$NEW_USER" /srv/caddy

# Create MariaDB docker-compose.yml
log_info "Creating MariaDB configuration..."
mkdir -p /srv/databases/mariadb
cat > /srv/databases/mariadb/docker-compose.yml << 'EOF'
services:
  mariadb:
    image: mariadb:11
    container_name: mariadb
    restart: unless-stopped
    environment:
      MARIADB_ROOT_PASSWORD: ${MARIADB_ROOT_PASSWORD}
    volumes:
      - ./data:/var/lib/mysql
    networks:
      - database

networks:
  database:
    external: true
EOF

# Generate random MariaDB root password
DB_ROOT_PASS=$(openssl rand -base64 24)
cat > /srv/databases/mariadb/.env << EOF
MARIADB_ROOT_PASSWORD=$DB_ROOT_PASS
EOF
chmod 600 /srv/databases/mariadb/.env

chown -R "$NEW_USER":"$NEW_USER" /srv/databases

# Create backup script
log_info "Creating backup script..."
cat > /srv/scripts/backup.sh << 'BACKUP_SCRIPT'
#!/bin/bash
set -euo pipefail

BACKUP_DIR="/srv/backups"
DATE=$(date +%Y-%m-%d_%H-%M)
RETENTION_DAYS=14
LOG_FILE="/var/log/backup.log"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"; }

log "Starting backup..."

# Create backup directory
mkdir -p "$BACKUP_DIR/$DATE"

# Database dumps
if docker ps --format '{{.Names}}' | grep -q mariadb; then
    log "Dumping databases..."
    source /srv/databases/mariadb/.env
    docker exec mariadb mariadb-dump -u root -p"$MARIADB_ROOT_PASSWORD" --all-databases \
        > "$BACKUP_DIR/$DATE/all-databases.sql" 2>/dev/null
fi

# Site files
log "Backing up sites..."
tar -czf "$BACKUP_DIR/$DATE/sites.tar.gz" -C /srv sites/ 2>/dev/null || true

# Caddy config
log "Backing up Caddy config..."
cp /srv/caddy/Caddyfile "$BACKUP_DIR/$DATE/" 2>/dev/null || true

# Clean old backups
log "Cleaning backups older than $RETENTION_DAYS days..."
find "$BACKUP_DIR" -maxdepth 1 -type d -mtime +$RETENTION_DAYS -exec rm -rf {} \; 2>/dev/null || true

log "Backup complete: $BACKUP_DIR/$DATE"
BACKUP_SCRIPT

chmod +x /srv/scripts/backup.sh
chown "$NEW_USER":"$NEW_USER" /srv/scripts/backup.sh

# Add backup cron job
log_info "Setting up daily backup cron job..."
(crontab -l 2>/dev/null || true; echo "0 3 * * * /srv/scripts/backup.sh >> /var/log/backup.log 2>&1") | crontab -

# Final ownership fix
chown -R "$NEW_USER":"$NEW_USER" /srv

# === SUMMARY ===
VPS_IP=$(hostname -I | awk '{print $1}')

echo ""
echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}  Bootstrap Complete!${NC}"
echo -e "${CYAN}========================================${NC}"
echo ""
echo "SSH Access:"
echo "  ssh -p $SSH_PORT $NEW_USER@$VPS_IP"
echo ""
echo "MariaDB Root Password (saved in /srv/databases/mariadb/.env):"
echo "  $DB_ROOT_PASS"
echo ""
echo "Directory Structure:"
echo "  /srv/caddy/      - Reverse proxy config"
echo "  /srv/sites/      - Client websites"
echo "  /srv/databases/  - Database containers"
echo "  /srv/scripts/    - Maintenance scripts"
echo "  /srv/backups/    - Local backups"
echo ""
echo -e "${YELLOW}Next Steps:${NC}"
echo ""
echo "  1. Add your SSH key (from your local machine):"
echo "     ssh-copy-id -p $SSH_PORT $NEW_USER@$VPS_IP"
echo ""
echo "  2. Test SSH login from another terminal!"
echo ""
echo "  3. After confirming SSH works, disable password auth:"
echo "     sudo sed -i 's/PasswordAuthentication yes/PasswordAuthentication no/' /etc/ssh/sshd_config.d/hardening.conf"
echo "     sudo systemctl restart sshd"
echo ""
echo "  4. Start the database:"
echo "     cd /srv/databases/mariadb && docker compose up -d"
echo ""
echo "  5. Start Caddy:"
echo "     cd /srv/caddy && docker compose up -d"
echo ""
echo "  6. Add your first site following the guide"
echo ""
log_info "Done! Save the MariaDB password shown above."
