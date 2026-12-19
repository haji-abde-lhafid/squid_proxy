#!/bin/bash

# Squid Fix Script
set -e

echo "🔧 Troubleshooting Squid Installation..."

# Check Squid status and logs
echo "📋 Checking Squid status..."
systemctl status squid --no-pager -l | head -20

echo "📖 Checking Squid logs..."
journalctl -u squid --no-pager -n 20

# Check configuration syntax (do not abort before applying fixes)
echo "🔍 Checking configuration syntax..."
squid -k parse || true

# Common fixes
echo "🛠️  Applying common fixes..."

# 1. Detect basic_ncsa_auth path and password file
AUTH_HELPER=""
if [ -x "/usr/lib64/squid/basic_ncsa_auth" ]; then
    AUTH_HELPER="/usr/lib64/squid/basic_ncsa_auth"
elif [ -x "/usr/lib/squid/basic_ncsa_auth" ]; then
    AUTH_HELPER="/usr/lib/squid/basic_ncsa_auth"
else
    echo "❌ basic_ncsa_auth not found, installing required packages..."
    if command -v dnf &> /dev/null; then
        dnf install -y squid || true
    elif command -v yum &> /dev/null; then
        yum install -y squid || true
    fi
    AUTH_HELPER=$(find /usr -name "basic_ncsa_auth" -type f -executable 2>/dev/null | head -n1 || true)
fi

if [ -z "$AUTH_HELPER" ]; then
    echo "❌ Unable to locate basic_ncsa_auth helper."
    exit 1
fi
echo "Using auth helper: $AUTH_HELPER"

PASSWD_PATH="/etc/squid/passwd"
if [ ! -f "$PASSWD_PATH" ] && [ -f "/etc/squid/passwords" ]; then
    PASSWD_PATH="/etc/squid/passwords"
fi
echo "Using password file: $PASSWD_PATH"

# 2. Fix permissions
echo "🔐 Fixing permissions..."
if [ -f "$PASSWD_PATH" ]; then
    chown squid:squid "$PASSWD_PATH" 2>/dev/null || chown proxy:proxy "$PASSWD_PATH" 2>/dev/null || true
    chmod 640 "$PASSWD_PATH"
fi
if [ -d /var/spool/squid ]; then
    chown squid:squid /var/spool/squid 2>/dev/null || chown proxy:proxy /var/spool/squid 2>/dev/null || true
    chmod 755 /var/spool/squid
fi

# 3. Create minimal working config as backup
echo "📝 Creating minimal configuration..."
if [ -f /etc/squid/squid.conf ]; then
    cp /etc/squid/squid.conf /etc/squid/squid.conf.backup2
fi

cat > /etc/squid/squid_minimal.conf << EOF
http_port 8888
visible_hostname squid-proxy

# Minimal auth config
auth_param basic program ${AUTH_HELPER} ${PASSWD_PATH}
auth_param basic realm "Squid Proxy"
acl authenticated proxy_auth REQUIRED
http_access allow authenticated
http_access deny all

# Basic settings
forwarded_for delete
via off
EOF

# 4. Test with minimal config first
echo "🧪 Testing with minimal configuration..."
cp /etc/squid/squid_minimal.conf /etc/squid/squid.conf
squid -k parse

# 5. Reinitialize cache
echo "🗂️  Reinitializing cache..."
squid -z 2>/dev/null || true

# 6. Restart Squid
echo "🚀 Starting Squid..."
systemctl restart squid || true

if systemctl is-active --quiet squid; then
    echo "✅ Squid started successfully!"
    
    # Test the proxy
    echo "🧪 Testing proxy..."
    curl -s -o /dev/null -w "HTTP Status: %{http_code}\n" --max-time 10 \
         -x http://rooot:aaaa5555@localhost:8888 http://httpbin.org/ip
else
    echo "❌ Squid still failed to start"
    echo "📖 Latest logs:"
    journalctl -u squid --no-pager -n 10
    exit 1
fi