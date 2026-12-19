#!/usr/bin/env bash

# ==============================================================================
# Complete Server Proxy Purge Script (Clean All Proxy Installations)
# ==============================================================================

source "$(dirname "$0")/common.sh" 2>/dev/null || true
source "$(dirname "$0")/system_utils.sh" 2>/dev/null || true

uninstall_all_proxies() {
    show_header
    print_info "Starting Complete Server Proxy Purge..."
    
    check_root
    detect_system

    print_info "Stopping all proxy services..."
    local unit
    while IFS= read -r unit; do
        [[ -n "$unit" ]] || continue
        systemctl stop "$unit" >/dev/null 2>&1 || true
        systemctl disable "$unit" >/dev/null 2>&1 || true
    done < <(systemctl list-units --all --no-legend 'microsocks@*.service' 2>/dev/null | awk '{print $1}')
    systemctl stop squid microsocks danted dante-server sockd dante 3proxy >/dev/null 2>&1 || true
    systemctl disable squid microsocks danted dante-server sockd dante 3proxy >/dev/null 2>&1 || true

    print_info "Killing lingering processes on ports 8888, 1080, 3128..."
    local proc
    for proc in squid microsocks sockd danted 3proxy; do
        pkill -9 -x "$proc" 2>/dev/null || true
    done
    if command -v fuser &>/dev/null; then
        fuser -k 8888/tcp 1080/tcp 3128/tcp >/dev/null 2>&1 || true
    fi

    print_info "Removing installed proxy packages..."
    if [[ "$PKG_MANAGER" == "apt" ]]; then
        apt-get purge -y -q squid squid-common dante-server dante-client >/dev/null 2>&1 || true
        apt-get autoremove -y -q >/dev/null 2>&1 || true
    else
        $PKG_MANAGER remove -y squid dante-server dante >/dev/null 2>&1 || true
    fi

    print_info "Removing proxy binaries, configurations, logs, and caches..."
    rm -rf /etc/squid /var/log/squid /var/spool/squid
    rm -f /usr/local/bin/microsocks /usr/bin/microsocks
    rm -f /etc/systemd/system/microsocks.service /etc/systemd/system/microsocks@.service
    rm -f /etc/systemd/system/multi-user.target.wants/microsocks@*.service
    rm -f /etc/sockd.conf /etc/danted.conf /etc/pam.d/sockd /etc/pam.d/danted /var/log/danted.log /var/run/danted
    rm -f /etc/sysctl.d/99-proxy-performance.conf /etc/sysctl.d/99-proxy-optimize.conf
    
    systemctl daemon-reload

    print_info "Closing firewall ports (8888, 1080, 3128)..."
    local ports=("8888" "1080" "3128")
    if command -v ufw &>/dev/null && ufw status | grep -qi "active"; then
        for port in "${ports[@]}"; do
            ufw delete allow "${port}/tcp" >/dev/null 2>&1 || true
            ufw delete allow "${port}/udp" >/dev/null 2>&1 || true
        done
    elif command -v firewall-cmd &>/dev/null && systemctl is-active firewalld &>/dev/null; then
        for port in "${ports[@]}"; do
            firewall-cmd --permanent --remove-port="${port}/tcp" >/dev/null 2>&1 || true
            firewall-cmd --permanent --remove-port="${port}/udp" >/dev/null 2>&1 || true
        done
        firewall-cmd --reload >/dev/null 2>&1 || true
    elif command -v iptables &>/dev/null; then
        for port in "${ports[@]}"; do
            while iptables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null; do
                iptables -D INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null || break
            done
            while iptables -C INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null; do
                iptables -D INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || break
            done
        done
        if command -v netfilter-persistent &>/dev/null; then
            netfilter-persistent save >/dev/null 2>&1 || true
        elif command -v iptables-save &>/dev/null; then
            iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
        fi
    fi

    echo ""
    echo -e "${GREEN}${BOLD}==================================================${NC}"
    echo -e "${GREEN}${BOLD}🎉 Server Clean Completed! All proxies removed.  ${NC}"
    echo -e "${GREEN}${BOLD}==================================================${NC}"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    uninstall_all_proxies
fi
