#!/usr/bin/env bash

# ==============================================================================
# Install MicroSocks (Lightweight, High-Performance SOCKS5 Proxy)
# Port: 1080 | Auth: rooot / aaaa5555
# ==============================================================================

source "$(dirname "$0")/common.sh" 2>/dev/null || true
source "$(dirname "$0")/system_utils.sh" 2>/dev/null || true
source "$(dirname "$0")/network_utils.sh" 2>/dev/null || true

SOCKS_PORT="1080"
DEFAULT_USER="rooot"
DEFAULT_PASS="aaaa5555"

install_microsocks() {
    local auth="${1:-true}"
    show_header
    print_info "Starting MicroSocks (SOCKS5) Installation..."
    
    check_root
    detect_system
    if declare -F detect_default_interface &>/dev/null && declare -F detect_all_ips &>/dev/null; then
        detect_default_interface
        detect_all_ips
    fi

    print_info "Installing build dependencies..."
    if [[ "$PKG_MANAGER" == "apt" ]]; then
        apt-get update -qq
        apt-get install -y -q gcc make git curl net-tools
    else
        $PKG_MANAGER install -y gcc make git curl net-tools || true
    fi

    print_info "Downloading and building MicroSocks from source..."
    local tmp_dir
    tmp_dir=$(mktemp -d) || {
        print_error "Failed to create temporary build directory."
        return 1
    }

    if ! git clone --depth 1 https://github.com/rofl0r/microsocks.git "$tmp_dir/microsocks" >/dev/null 2>&1; then
        if ! curl -fsSL https://github.com/rofl0r/microsocks/archive/refs/heads/master.tar.gz | tar -xz -C "$tmp_dir"; then
            print_error "Failed to download MicroSocks source code."
            rm -rf "$tmp_dir"
            return 1
        fi
        mv "$tmp_dir"/microsocks-* "$tmp_dir/microsocks" 2>/dev/null || true
    fi

    if [[ ! -d "$tmp_dir/microsocks" ]]; then
        print_error "MicroSocks source directory not found after download."
        rm -rf "$tmp_dir"
        return 1
    fi

    if ! (
        cd "$tmp_dir/microsocks" || exit 1
        make clean >/dev/null 2>&1 || true
        make -j"$(nproc 2>/dev/null || echo 2)" >/dev/null 2>&1 || exit 1
        if ! make install >/dev/null 2>&1; then
            cp microsocks /usr/local/bin/microsocks || exit 1
        fi
        [[ -f /usr/local/bin/microsocks ]] || cp microsocks /usr/local/bin/microsocks || exit 1
        chmod +x /usr/local/bin/microsocks || exit 1
    ); then
        print_error "Failed to build or install MicroSocks binary."
        rm -rf "$tmp_dir"
        return 1
    fi

    rm -rf "$tmp_dir"

    print_info "Stopping any conflicting proxy daemons on port ${SOCKS_PORT}..."
    local existing_unit
    while IFS= read -r existing_unit; do
        [[ -n "$existing_unit" ]] || continue
        systemctl stop "$existing_unit" >/dev/null 2>&1 || true
        systemctl disable "$existing_unit" >/dev/null 2>&1 || true
    done < <(systemctl list-units --all --no-legend 'microsocks@*.service' 2>/dev/null | awk '{print $1}')
    systemctl stop danted dante-server sockd dante microsocks 3proxy >/dev/null 2>&1 || true
    systemctl disable danted dante-server sockd dante microsocks >/dev/null 2>&1 || true
    local proc
    for proc in sockd danted microsocks 3proxy; do
        pkill -9 -x "$proc" 2>/dev/null || true
    done
    if command -v fuser &>/dev/null; then
        fuser -k "${SOCKS_PORT}/tcp" >/dev/null 2>&1 || true
    fi
    sleep 1

    if [[ ${#ALL_IPV4[@]} -gt 0 ]]; then
        print_info "Creating MicroSocks per-IP template service (/etc/systemd/system/microsocks@.service)..."
        rm -f /etc/systemd/system/microsocks.service

        local exec_cmd="/usr/local/bin/microsocks -i %i -b %i -p ${SOCKS_PORT}"
        if [[ "$auth" == "true" ]]; then
            exec_cmd="/usr/local/bin/microsocks -i %i -b %i -p ${SOCKS_PORT} -u ${DEFAULT_USER} -P ${DEFAULT_PASS}"
        fi

        cat > /etc/systemd/system/microsocks@.service << EOF
[Unit]
Description=MicroSocks SOCKS5 Proxy Server on %i
After=network.target

[Service]
Type=simple
ExecStart=${exec_cmd}
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

        systemctl daemon-reload

        local ip
        local -a failed_ips=()
        for ip in "${ALL_IPV4[@]}"; do
            print_info "Starting MicroSocks IP passthrough: ${ip}:${SOCKS_PORT} -> ${ip}"
            systemctl enable "microsocks@${ip}" >/dev/null 2>&1 || true
            systemctl restart "microsocks@${ip}" >/dev/null 2>&1 || true
            if ! systemctl is-active "microsocks@${ip}" &>/dev/null; then
                failed_ips+=("$ip")
            fi
        done

        # Firewall
        configure_firewall "$SOCKS_PORT"

        if [[ ${#failed_ips[@]} -eq 0 ]]; then
            print_success "MicroSocks SOCKS5 Proxy installed on ${#ALL_IPV4[@]} IP(s) with matching outgoing IP!"
            print_info "IPs      : ${ALL_IPV4[*]}"
            print_info "Port     : ${SOCKS_PORT}"
            if [[ "$auth" == "true" ]]; then
                print_info "Username : ${DEFAULT_USER}"
                print_info "Password : ${DEFAULT_PASS}"
            fi
        else
            print_error "Failed to start MicroSocks on IP(s): ${failed_ips[*]}"
            for ip in "${failed_ips[@]}"; do
                journalctl -u "microsocks@${ip}" --no-pager -n 15 2>/dev/null || true
            done
            return 1
        fi
    else
        print_info "Creating MicroSocks systemd service (/etc/systemd/system/microsocks.service)..."
        rm -f /etc/systemd/system/microsocks@.service

        local exec_cmd="/usr/local/bin/microsocks -i 0.0.0.0 -p ${SOCKS_PORT}"
        if [[ "$auth" == "true" ]]; then
            exec_cmd="/usr/local/bin/microsocks -i 0.0.0.0 -p ${SOCKS_PORT} -u ${DEFAULT_USER} -P ${DEFAULT_PASS}"
        fi

        cat > /etc/systemd/system/microsocks.service << EOF
[Unit]
Description=MicroSocks SOCKS5 Proxy Server
After=network.target

[Service]
Type=simple
ExecStart=${exec_cmd}
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

        systemctl daemon-reload
        systemctl enable microsocks >/dev/null 2>&1 || true
        systemctl restart microsocks >/dev/null 2>&1 || true

        # Firewall
        configure_firewall "$SOCKS_PORT"

        if systemctl is-active microsocks &>/dev/null; then
            print_success "MicroSocks SOCKS5 Proxy installed and started successfully!"
            print_info "Port     : ${SOCKS_PORT}"
            if [[ "$auth" == "true" ]]; then
                print_info "Username : ${DEFAULT_USER}"
                print_info "Password : ${DEFAULT_PASS}"
            fi
        else
            print_error "Failed to start MicroSocks service."
            journalctl -u microsocks --no-pager -n 20 2>/dev/null || true
            return 1
        fi
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    auth_req="true"
    if [[ "$1" == "--no-auth" || "$1" == "false" ]]; then
        auth_req="false"
    fi
    install_microsocks "$auth_req"
fi
