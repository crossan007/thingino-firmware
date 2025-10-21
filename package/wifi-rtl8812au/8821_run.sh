#!/bin/sh

LOGTAG="8821_run.sh"
REALTEK_MAC_PREFIX="e0:d3:62"  # <-- Change to match your adapter if needed

# Global variable to hold the detected Realtek interface name
RTL_IFACE=""

log() {
    echo "[$LOGTAG] $*"
    echo "[$LOGTAG] $*" >> /mnt/mmcblk0p1/8821_run.log
}

load_module() {
    if lsmod | grep -q '^88XXau'; then
        log "Realtek module already loaded."
    else
        log "Loading Realtek driver..."
        insmod /mnt/mmcblk0p1/88XXau.ko || { log "Failed to load 88XXau.ko"; exit 1; }
    fi
}

discover_onboard_ifaces() {
    # Find all wlan* interfaces whose MAC does NOT match the Realtek prefix
    ip link | awk -v rtk="$REALTEK_MAC_PREFIX" '
        $0 ~ /^[0-9]+:/ {iface=$2; gsub(":", "", iface)}
        $0 ~ /link\/ether/ {mac=$2; if (iface ~ /^wlan/ && mac !~ "^"rtk) print iface}
    '
}

wait_for_onboard_wlan() {
    log "Waiting for all onboard wlan interfaces to be available..."
    for i in $(seq 1 100); do
        ONBOARD_IFACES=$(discover_onboard_ifaces)
        ALL_PRESENT=true
        for IFACE in $ONBOARD_IFACES; do
            if ! ip link show "$IFACE" > /dev/null 2>&1; then
                ALL_PRESENT=false
                break
            fi
        done
        if $ALL_PRESENT && [ -n "$ONBOARD_IFACES" ]; then
            log "All onboard wlan interfaces are available: $ONBOARD_IFACES"
            return 0
        fi
        sleep 1
    done
    log "Timeout waiting for onboard wlan interfaces."
    exit 1
}

stop_wlan0() {
    log "Bringing down wlan0..."
    ip link set wlan0 down || log "Failed to bring down wlan0 (may already be down)"
    # stop dhchpd for wlan0
    if [ -f /var/run/udhcpc.wlan0.pid ]; then
        PID=$(cat /var/run/udhcpc.wlan0.pid)
        log "Stopping udhcpc for wlan0 (PID $PID)..."
        kill "$PID" || log "Failed to kill udhcpc for wlan0"
        rm -f /var/run/udhcpc.wlan0.pid
    fi
    # kill wpa_supplicant for wlan0
    for PID in $(pgrep -f "wpa_supplicant.*-i.*wlan0"); do
        log "Killing wpa_supplicant for wlan0 (PID $PID)..."
        kill "$PID" || log "Failed to kill wpa_supplicant for wlan0"
    done
}

find_rtl_iface() {
    # Find the wlan* interface whose MAC matches the Realtek prefix
    RTL_IFACE=$(ip link | awk -v prefix="$REALTEK_MAC_PREFIX" '
        $0 ~ /^[0-9]+:/ {iface=$2; gsub(":", "", iface)}
        $0 ~ /link\/ether/ && $2 ~ "^"prefix {print iface}
    ' | head -n1)
    if [ -z "$RTL_IFACE" ]; then
        log "Could not find Realtek interface with MAC prefix $REALTEK_MAC_PREFIX"
        exit 1
    else
        log "Detected Realtek interface: $RTL_IFACE"
    fi
}

cleanup_rtl_services() {
    # Kill any old wpa_supplicant for Realtek interface
    for PID in $(pgrep -f "wpa_supplicant.*-i.*$RTL_IFACE"); do
        log "Killing old wpa_supplicant (PID $PID) for $RTL_IFACE"
        kill $PID
    done

    # Kill any old udhcpc for Realtek interface
    if [ -f /var/run/udhcpc."$RTL_IFACE".pid ]; then
        PID=$(cat /var/run/udhcpc."$RTL_IFACE".pid)
        log "Killing old udhcpc for $RTL_IFACE (PID $PID)"
        kill $PID
        rm -f /var/run/udhcpc."$RTL_IFACE".pid
    fi

    # Extra: kill any duplicate udhcpc for $RTL_IFACE not tracked by pidfile
    for PID in $(pgrep -f "udhcpc.*-i.*$RTL_IFACE"); do
        log "Killing extra udhcpc (PID $PID) for $RTL_IFACE"
        kill $PID
    done
}

start_rtl_wlan8821() {
    log "Waiting for Realtek interface..."
    for i in $(seq 1 10); do
        find_rtl_iface
        if [ -n "$RTL_IFACE" ]; then
            break
        fi
        sleep 1
    done

    if [ -z "$RTL_IFACE" ]; then
        log "Could not find Realtek interface with MAC prefix $REALTEK_MAC_PREFIX"
        exit 1
    fi

    cleanup_rtl_services

    log "Bringing up $RTL_IFACE..."
    ip link set "$RTL_IFACE" up || { log "Failed to bring up $RTL_IFACE"; exit 1; }

    log "Starting wpa_supplicant for $RTL_IFACE..."
    wpa_supplicant -i "$RTL_IFACE" -c /etc/wpa_supplicant.conf -B || { log "Failed to start wpa_supplicant"; exit 1; }

    sleep 5

    BASE_HOSTNAME="$(hostname)"
    wlan8821_HOSTNAME="${BASE_HOSTNAME}-5g"
    log "Using DHCP hostname: $wlan8821_HOSTNAME"

    udhcpc -x hostname:$wlan8821_HOSTNAME -S -T1 -t15 -R -b -O search -O 100 -O 101 -O 160 -p /var/run/udhcpc."$RTL_IFACE".pid -i "$RTL_IFACE" || { log "DHCP failed for $RTL_IFACE"; exit 1; }

    # Check if the Realtek interface got an IP address
    IP_ADDR=$(ip -4 addr show "$RTL_IFACE" | awk '/inet / {print $2}' | cut -d/ -f1)
    if [ -n "$IP_ADDR" ]; then
        log "$RTL_IFACE got IP $IP_ADDR, stopping wlan0."
        stop_wlan0
    else
        log "$RTL_IFACE did not get an IP address, keeping wlan0 up."
    fi

    log "$RTL_IFACE setup complete."
}

main() {
    wait_for_onboard_wlan
    load_module
    start_rtl_wlan8821
}

if [ "$1" = "--sync" ]; then
    main
else
    main &
fi

exit 0