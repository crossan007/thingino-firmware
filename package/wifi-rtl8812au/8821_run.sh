#!/bin/sh

## Place this script and the 88XXau.ko module on a FAT32 formatted
## partition mounted at /mnt/mmcblk0p1 to enable Realtek 8821au WiFi adapters.
##

LOGTAG="8821_run.sh"
REALTEK_MAC_PREFIX="e0:d3:62"  # <-- Change to match your adapter if needed

log() {
    echo "[$LOGTAG] $*"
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
}

start_rtl_wlan1() {
    log "Waiting for Realtek interface..."
    for i in $(seq 1 10); do
        IFACE=$(ip link | awk -v prefix="$REALTEK_MAC_PREFIX" '
            $0 ~ /^[0-9]+:/ {iface=$2; gsub(":", "", iface)}
            $0 ~ /link\/ether/ && $2 ~ "^"prefix {print iface}
        ')
        if [ -n "$IFACE" ]; then
            log "Found Realtek interface: $IFACE"
            break
        fi
        sleep 1
    done

    if [ -z "$IFACE" ]; then
        log "Could not find Realtek interface with MAC prefix $REALTEK_MAC_PREFIX"
        exit 1
    fi

    log "Bringing up $IFACE..."
    ip link set "$IFACE" up || { log "Failed to bring up $IFACE"; exit 1; }

    log "Starting wpa_supplicant for $IFACE..."
    wpa_supplicant -i "$IFACE" -c /etc/wpa_supplicant.conf -B || { log "Failed to start wpa_supplicant"; exit 1; }

    sleep 5

    BASE_HOSTNAME="$(hostname)"
    WLAN1_HOSTNAME="${BASE_HOSTNAME}-5g"
    log "Using DHCP hostname: $WLAN1_HOSTNAME"

    udhcpc -x hostname:$WLAN1_HOSTNAME -S -T1 -t15 -R -b -O search -O 100 -O 101 -O 160 -p /var/run/udhcpc."$IFACE".pid -i "$IFACE" || { log "DHCP failed for $IFACE"; exit 1; }

    # Check if wlan1 got an IP address
    IP_ADDR=$(ip -4 addr show "$IFACE" | awk '/inet / {print $2}' | cut -d/ -f1)
    if [ -n "$IP_ADDR" ]; then
        log "$IFACE got IP $IP_ADDR, stopping wlan0."
        stop_wlan0
    else
        log "$IFACE did not get an IP address, keeping wlan0 up."
    fi

    log "$IFACE setup complete."
}
(
    wait_for_onboard_wlan
    load_module
    start_rtl_wlan1
) &

exit 0