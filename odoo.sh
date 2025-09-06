#!/bin/bash

set -e

# Pedir versión de Odoo
read -p "Ingrese la versión de Odoo (17.0, 18.0, etc.): " ODOO_VERSION
if [[ ! "$ODOO_VERSION" =~ ^[0-9]{2}\.[0-9]+$ ]]; then
    echo "Versión inválida. Ejemplo: 18.0"
    exit 1
fi

echo "Configurando sistema para Odoo $ODOO_VERSION en Ubuntu 24.04..."

# Variables de entorno
export LANG=C.UTF-8
export PYTHONHASHSEED=0
export NODE_PATH=/usr/lib/node_modules/
export npm_config_prefix=/usr

# 1️⃣ Actualizar sistema e instalar paquetes básicos
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    apt-transport-https build-essential ca-certificates curl faketime file \
    fonts-freefont-ttf fonts-noto-cjk gawk gnupg gsfonts libldap2-dev libjpeg9-dev \
    libsasl2-dev libxslt1-dev lsb-release npm ocrmypdf sed sudo unzip xfonts-75dpi \
    zip zlib1g-dev publicsuffix python3 python3-dev python3-pip python3-setuptools \
    python3-wheel python3-venv flake8 python3-dbfread python3-gevent python3-markdown \
    python3-mock python3-phonenumbers python3-websocket python3-google-auth libpq-dev \
    pylint python3-jwt python3-asn1crypto python3-html2text python3-suds python3-xmlsec \
    python3-markdown2 wget git

# 2️⃣ Instalar PostgreSQL
sudo apt-get install -y postgresql

# Verificar servicio PostgreSQL (sin interrumpir)
echo "🔎 Estado de PostgreSQL:"
sudo systemctl is-enabled postgresql || true
sudo systemctl status postgresql --no-pager || true

# 4️⃣ Instalar npm global packages
npm install --force -g rtlcss@3.4.0 es-check@6.0.0 eslint@8.1.0 prettier@2.7.1 eslint-config-prettier@8.5.0 eslint-plugin-prettier@4.2.1

# 5️⃣ Configurar PostgreSQL client y dependencias de Odoo
curl -sSL https://www.postgresql.org/media/keys/ACCC4CF8.asc -o /tmp/psql.asc
sudo mv /tmp/psql.asc /etc/apt/trusted.gpg.d/psql_client.asc
echo "deb http://apt.postgresql.org/pub/repos/apt/ $(lsb_release -s -c)-pgdg main" | sudo tee /etc/apt/sources.list.d/pgclient.list
sudo apt-get update

curl -sSL "https://raw.githubusercontent.com/odoo/odoo/$ODOO_VERSION/debian/control" -o /tmp/control.txt
sudo sed -n '/^Depends:/,/^[A-Z]/p' /tmp/control.txt \
    | awk '/^ [a-z]/ { gsub(/,/,"") ; gsub(" ", "") ; print $NF }' | sort -u \
    | xargs sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends

# 6️⃣ Instalar phonenumbers de Odoo
curl -sSL https://packages.odoo.com/pub/python3-phonenumbers_8.12.57-4+odoo1_all.deb -o /tmp/phonenumbers.deb
sudo apt-get install -y --no-install-recommends /tmp/phonenumbers.deb
rm /tmp/phonenumbers.deb

# 7️⃣ Añadir GeoIP de prueba
sudo mkdir -p /usr/share/GeoIP
sudo curl -sSL https://github.com/maxmind/MaxMind-DB/raw/main/test-data/GeoIP2-City-Test.mmdb -o /usr/share/GeoIP/GeoLite2-City.mmdb
sudo curl -sSL https://github.com/maxmind/MaxMind-DB/raw/main/test-data/GeoIP2-Country-Test.mmdb -o /usr/share/GeoIP/GeoLite2-Country.mmdb

# 8️⃣ Crear usuario de sistema para Odoo
sudo adduser --system --group --home=/opt/odoo --shell=/bin/bash odoo || true
sudo mkdir -p /opt/odoo/.local
sudo chown -R odoo:odoo /opt/odoo

# 9️⃣ Crear virtualenv bajo /opt/odoo y dar permisos
sudo -u odoo python3 -m venv /opt/odoo/venv --system-site-packages || true
sudo chown -R odoo:odoo /opt/odoo/venv
export PATH="/opt/odoo/venv/bin:$PATH"

# 🔟 Instalar pip packages esenciales
sudo -u odoo /opt/odoo/venv/bin/pip install --no-cache-dir ebaysdk==2.1.5 pdf417gen==0.7.1 astroid==3.3.9 pylint==3.3.6 paramiko==2.12.0

# 1️⃣1️⃣ Instalar requerimientos de Odoo
curl -sSL "https://raw.githubusercontent.com/odoo/odoo/$ODOO_VERSION/requirements.txt" -o /tmp/requirements.txt
sudo -u odoo /opt/odoo/venv/bin/pip install --no-cache-dir -r /tmp/requirements.txt

# 1️⃣2️⃣ Clonar Odoo (sin interrumpir si ya existe)
cd /opt/odoo
if [ -d "odoo-server" ]; then
    echo "⚠️ El directorio /opt/odoo/odoo-server ya existe. Omitiendo clonación."
else
    if ! sudo -u odoo git clone https://github.com/odoo/odoo.git --depth 1 --branch $ODOO_VERSION --single-branch odoo-server; then
        echo "❌ Error al clonar Odoo. Revisa la conexión o la versión ingresada."
    fi
fi

# 3️⃣ Instalar wkhtmltopdf (versión estable 0.12.6.1-2)
ARCH=$(dpkg --print-architecture)  # devuelve arm64 o amd64

cd /tmp
if [ "$ARCH" = "amd64" ]; then
    URL="https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-2/wkhtmltox_0.12.6.1-2.jammy_amd64.deb"
elif [ "$ARCH" = "arm64" ]; then
    URL="https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-2/wkhtmltox_0.12.6.1-2.jammy_arm64.deb"
else
    echo "Arquitectura $ARCH no soportada"
    exit 1
fi

wget "$URL"
sudo dpkg -i wkhtmltox_0.12.6.1-2.jammy_"$ARCH".deb || true
sudo apt install -f -y

# 1️⃣3️⃣ Crear archivo de configuración odoo.conf

# 🔑 Crear usuario PostgreSQL para Odoo con contraseña aleatoria
DB_PASS=$(openssl rand -base64 16)

sudo -u postgres psql -tc "SELECT 1 FROM pg_roles WHERE rolname='odoo'" | grep -q 1 || \
    sudo -u postgres psql -c "CREATE ROLE odoo WITH LOGIN SUPERUSER PASSWORD '$DB_PASS';"

echo "🔑 Usuario de PostgreSQL 'odoo' creado con contraseña aleatoria"

sudo tee /etc/odoo.conf > /dev/null <<EOF
[options]
db_host = False
db_port = False
db_user = odoo
db_password = $DB_PASS
addons_path = /opt/odoo/odoo-server/addons,/opt/odoo/odoo-server/odoo/addons
logfile = /var/log/odoo/odoo.log
default_productivity_apps = True
xmlrpc_port = 8069
admin_passwd = admin
EOF

sudo chown odoo:odoo /etc/odoo.conf
sudo chmod 640 /etc/odoo.conf
sudo mkdir -p /var/log/odoo && sudo chown odoo:odoo /var/log/odoo

# 1️⃣4️⃣ Crear servicio systemd
sudo tee /lib/systemd/system/odoo.service > /dev/null <<EOF
[Unit]
Description=Odoo $ODOO_VERSION Service
Requires=postgresql.service
After=network.target postgresql.service

[Service]
Type=simple
SyslogIdentifier=odoo
PermissionsStartOnly=true
User=odoo
Group=odoo
ExecStart=/opt/odoo/venv/bin/python3 /opt/odoo/odoo-server/odoo-bin -c /etc/odoo.conf
StandardOutput=journal+console
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable odoo
sudo systemctl start odoo || true
sudo systemctl status odoo --no-pager || true

echo "✅ Instalación completa para Odoo $ODOO_VERSION en Ubuntu 24.04"
echo "PostgreSQL y Odoo están configurados como servicios systemd"
