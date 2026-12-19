#!/usr/bin/env bash

# ==============================================================================
# Install Squid Proxy
# ==============================================================================

source "$(dirname "$0")/common.sh" 2>/dev/null || true
source "$(dirname "$0")/system_utils.sh" 2>/dev/null || true
source "$(dirname "$0")/network_utils.sh" 2>/dev/null || true
source "$(dirname "$0")/user_manager.sh" 2>/dev/null || true

generate_squid_conf() {
    local auth="$1"
    local config_file="/etc/squid/squid.conf"
    
    print_info "Generating optimized Squid configuration..."
    
    # Backup original
    if [[ -f "$config_file" && ! -f "${config_file}.orig" ]]; then
        cp "$config_file" "${config_file}.orig"
    fi
    
    cat > "$config_file" << EOF
# ============================================================
# Optimized Squid Configuration
# ============================================================

# Performance & Tuning
workers ${CPU_CORES}
max_filedescriptors 1048576
cache_mem $(( RAM_MB / 4 )) MB
maximum_object_size_in_memory 512 KB
maximum_object_size 8 MB
cache_replacement_policy heap LFUDA
memory_replacement_policy heap GDSF
client_db off
half_closed_clients off
pconn_timeout 120 seconds
read_timeout 60 seconds
request_timeout 30 seconds

# DNS & Resolution Tuning
dns_nameservers 1.1.1.1 8.8.8.8 9.9.9.9
dns_timeout 5 seconds
dns_defnames off
ipcache_size 10240
ipcache_low 90
ipcache_high 95
fqdncache_size 10240

# Logging (Buffered for high performance)
access_log daemon:/var/log/squid/access.log logformat=squid buffer-size=64KB
cache_log /var/log/squid/cache.log
logfile_rotate 10

# ACLs
acl localnet src 10.0.0.0/8
acl localnet src 172.16.0.0/12
acl localnet src 192.168.0.0/16
acl localnet src fc00::/7
acl localnet src fe80::/10
acl SSL_ports port 443
acl Safe_ports port 80
acl Safe_ports port 21
acl Safe_ports port 443
acl Safe_ports port 70
acl Safe_ports port 210
acl Safe_ports port 1025-65535
acl Safe_ports port 280
acl Safe_ports port 488
acl Safe_ports port 591
acl Safe_ports port 777
acl CONNECT method CONNECT

# Rules
http_access deny !Safe_ports
http_access deny CONNECT !SSL_ports
http_access allow localhost manager
http_access deny manager

EOF

    if [[ "$auth" == "true" ]]; then
        # Authentication
        ensure_htpasswd
        init_passwd_file
        
        # Check basic_ncsa_auth path
        local auth_param=""
        if [[ -x "/usr/lib64/squid/basic_ncsa_auth" ]]; then
            auth_param="/usr/lib64/squid/basic_ncsa_auth"
        elif [[ -x "/usr/lib/squid/basic_ncsa_auth" ]]; then
            auth_param="/usr/lib/squid/basic_ncsa_auth"
        else
            auth_param=$(find /usr -name "basic_ncsa_auth" -type f -executable 2>/dev/null | head -n1)
        fi
        if [[ -z "$auth_param" ]]; then
            print_error "basic_ncsa_auth helper not found. Cannot configure Squid authentication."
            return 1
        fi
        
        cat >> "$config_file" << EOF
# Authentication Setup (Scaled helper processes)
auth_param basic program ${auth_param} ${PASSWD_FILE}
auth_param basic children 64 startup=10 idle=5
auth_param basic realm Proxy Authentication
auth_param basic credentialsttl 2 hours
acl authenticated proxy_auth REQUIRED
http_access allow authenticated
http_access deny all
EOF
    else
        cat >> "$config_file" << EOF
# No Authentication
http_access allow all
EOF
    fi

    # Ports & Per-IP Outgoing Routing (same incoming IP = same outgoing IP)
    if [[ ${#ALL_IPV4[@]} -gt 0 ]]; then
        echo "# Port Bindings & Per-IP Outgoing Routing" >> "$config_file"
        local ip safe_ip
        for ip in "${ALL_IPV4[@]}"; do
            safe_ip="${ip//./_}"
            {
                echo "http_port ${ip}:8888 name=port_${safe_ip}"
                echo "acl ip_${safe_ip} myportname port_${safe_ip}"
                echo "tcp_outgoing_address ${ip} ip_${safe_ip}"
            } >> "$config_file"
            print_info "Configured HTTP IP passthrough: ${ip}:8888 -> ${ip}"
        done
    else
        echo "# Port Bindings" >> "$config_file"
        echo "http_port 0.0.0.0:8888" >> "$config_file"
        if [[ "$HAS_IPV6" == "true" ]]; then
            echo "http_port [::0]:8888" >> "$config_file"
        fi
    fi
    
    # Refresh Patterns
    cat >> "$config_file" << EOF

# Refresh Patterns
refresh_pattern ^ftp:       1440    20%     10080
refresh_pattern ^gopher:    1440    0%      1440
refresh_pattern -i (/cgi-bin/|\?) 0 0%      0
refresh_pattern .           0       20%     4320

# Network Settings & Header Management
forwarded_for delete
via off
request_header_access Allow allow all
request_header_access Authorization allow all
request_header_access WWW-Authenticate allow all
request_header_access Proxy-Authorization allow all
request_header_access Proxy-Authenticate allow all
request_header_access Cache-Control allow all
request_header_access Content-Encoding allow all
request_header_access Content-Length allow all
request_header_access Content-Type allow all
request_header_access Date allow all
request_header_access Expires allow all
request_header_access Host allow all
request_header_access If-Modified-Since allow all
request_header_access Last-Modified allow all
request_header_access Location allow all
request_header_access Pragma allow all
request_header_access Accept allow all
request_header_access Accept-Charset allow all
request_header_access Accept-Encoding allow all
request_header_access Accept-Language allow all
request_header_access Content-Language allow all
request_header_access Mime-Version allow all
request_header_access Retry-After allow all
request_header_access Title allow all
request_header_access Connection allow all
request_header_access Keep-Alive allow all
request_header_access Proxy-Connection allow all
request_header_access User-Agent allow all
request_header_access Cookie allow all
request_header_access All allow all
EOF
    
    print_success "Squid configuration generated."
}

install_squid() {
    local auth="${1:-true}"
    
    show_header
    print_info "Starting Squid Installation..."
    
    check_root
    check_internet
    detect_system
    detect_network
    
    disable_selinux
    optimize_sysctl
    optimize_ulimit
    
    # Install
    install_packages squid curl net-tools tar wget
    
    # Configure
    if ! generate_squid_conf "$auth"; then
        print_error "Failed to generate Squid configuration."
        return 1
    fi
    
    # Ensure default user exists before starting Squid
    if [[ "$auth" == "true" ]]; then
        print_info "Setting up default user (rooot)..."
        add_user "rooot" "aaaa5555"
    fi
    
    # Validate config syntax before restart
    print_info "Validating Squid configuration..."
    if ! squid -k parse >/tmp/squid-parse.log 2>&1; then
        print_error "Squid configuration validation failed:"
        tail -n 25 /tmp/squid-parse.log 2>/dev/null || true
        rm -f /tmp/squid-parse.log
        return 1
    fi
    rm -f /tmp/squid-parse.log
    
    # Firewall
    configure_firewall 8888
    
    # Service
    print_info "Restarting and enabling Squid..."
    systemctl enable squid >/dev/null 2>&1 || true
    systemctl restart squid >/dev/null 2>&1 || true
    
    if systemctl is-active squid &>/dev/null; then
        print_success "Squid started successfully"
        print_success "Squid installation completed!"
        return 0
    else
        print_error "Failed to start Squid"
        journalctl -u squid --no-pager -n 25 2>/dev/null || true
        return 1
    fi
}

# Allow script to be run directly or sourced
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    auth_req="true"
    if [[ "$1" == "--no-auth" || "$1" == "false" ]]; then
        auth_req="false"
    fi
    install_squid "$auth_req"
fi
