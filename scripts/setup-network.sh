#!/bin/bash
# setup-network.sh -- RUN ON THE MAC.
#
# Shares the Mac's internet connection with a HomePod running Linux over the
# USB NCM ethernet gadget. HomePod = 172.16.42.1, Mac end = 172.16.42.2.
#
# Usage:
#   ./setup-network.sh           start sharing (default)
#   ./setup-network.sh stop      undo it
#   ./setup-network.sh status    show current state
#   ./setup-network.sh start --portal-only
#                                the pod may reach ONE address and nothing else: the repair
#                                portal on the shop network (PORTAL_URL in
#                                ~/.config/homepod-hospital/portal.env, a numeric address).
#                                Use this for pods under test: they push their report and
#                                have no other way out. HOMEPOD_NAT_TO=<address> does the same.
#
# It calls sudo itself where needed, so it works with or without "sudo" in front.
# HomePod Hospital's Nicotine tab runs the same script ("Network for the HomePod")
# behind macOS's administrator prompt.
#
# What "start" does:
#   1. Finds the USB interface that talks to the HomePod
#   2. Gives it 172.16.42.2 if it does not have it yet
#   3. Enables IP forwarding (sysctl net.inet.ip.forwarding=1)
#   4. Loads a pf NAT rule: 172.16.42.0/24 -> the Mac's internet interface
#
# The HomePod init already sets "default via 172.16.42.2" and DNS at boot.

set -e

HOMEPOD_NET="172.16.42.0/24"
HOMEPOD_IP="172.16.42.1"
MAC_IP="172.16.42.2"
STATE_FILE="/tmp/homepod-nat.state"
NAT_TO="${HOMEPOD_NAT_TO:-any}"
PORTAL_ENV="${PORTAL_ENV:-$HOME/.config/homepod-hospital/portal.env}"

# The host part of PORTAL_URL in portal.env ("" when there is none).
portal_host() {
    [ -f "$PORTAL_ENV" ] || return 0
    sed -n 's/^PORTAL_URL=//p' "$PORTAL_ENV" | head -1 | sed -e 's/^"//' -e 's/"$//' -e 's#^[a-z]*://##' -e 's#[:/].*##'
}

# ---------------------------------------------------------------------------
# Find the USB interface connected to the HomePod
# ---------------------------------------------------------------------------
find_usb_if() {
    local iface found=""

    # 1. An interface that already has a 172.16.42.x address (normal case:
    #    the HomePod's DHCP server hands the Mac 172.16.42.2).
    found=$(ifconfig -l | tr ' ' '\n' | while read -r iface; do
        if ifconfig "$iface" 2>/dev/null | grep -q "inet 172\.16\.42\."; then
            echo "$iface"
            break
        fi
    done)

    # 2. A hardware port whose name looks like the Linux USB gadget.
    #    (The gadget's product string is "Linux on HomePod (B238a)".)
    if [ -z "$found" ] && command -v networksetup >/dev/null 2>&1; then
        found=$(networksetup -listallhardwareports 2>/dev/null | awk '
            /^Hardware Port:/ { port = tolower($0) }
            /^Device:/ {
                if (port ~ /homepod|hoolock|ncm|cdc|rndis|gadget/) { print $2; exit }
            }')
    fi

    # 3. Last resort: anything whose ifconfig header mentions NCM/CDC/USB.
    if [ -z "$found" ]; then
        for iface in $(ifconfig -l); do
            if ifconfig "$iface" 2>/dev/null | head -1 | grep -qi "ncm\|cdc\|usb\|rndis"; then
                found="$iface"
                break
            fi
        done
    fi

    if [ -n "$found" ]; then echo "$found"; fi
}

# ---------------------------------------------------------------------------
# Find the Mac's internet interface (never the HomePod one)
# ---------------------------------------------------------------------------
find_inet_if() {
    local usb_if="$1" inet_if
    inet_if=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')

    # The HomePod's DHCP server advertises itself as a router. If macOS picked
    # the HomePod link as its default route, look for another default route.
    if [ -z "$inet_if" ] || [ "$inet_if" = "$usb_if" ]; then
        inet_if=$(netstat -rn -f inet 2>/dev/null | awk -v usb="$usb_if" '
            $1 == "default" && $NF != usb { print $NF; exit }')
    fi
    if [ -n "$inet_if" ]; then echo "$inet_if"; fi
}

# ---------------------------------------------------------------------------
do_start() {
    local USB_IF INET_IF NAT_CONF out

    USB_IF=$(find_usb_if)
    if [ -z "$USB_IF" ]; then
        echo "ERROR: Cannot find USB ethernet interface to HomePod."
        echo "Make sure the HomePod is booted into Linux and USB is connected."
        echo "Try: ifconfig | grep -B4 172.16.42"
        echo "     networksetup -listallhardwareports"
        exit 1
    fi
    echo "Found HomePod USB interface: $USB_IF"

    # Configure IP if needed
    if ! ifconfig "$USB_IF" | grep -q "inet 172\.16\.42\.2 "; then
        echo "Configuring $USB_IF with $MAC_IP..."
        sudo ifconfig "$USB_IF" "$MAC_IP" netmask 255.255.255.0 up
    fi

    INET_IF=$(find_inet_if "$USB_IF")
    if [ -z "$INET_IF" ]; then
        echo "ERROR: No default route / internet connection found on the Mac"
        echo "(other than the HomePod link itself). Connect Wi-Fi or Ethernet first."
        exit 1
    fi
    echo "Internet interface: $INET_IF"

    # Remember whether pf was already on, so "stop" can put things back.
    # HomePod Hospital runs this whole script as root, so the note in /tmp is made
    # fresh (never written through something another account left there).
    # A start while sharing is already on keeps the first note: by now pf is on because of us.
    local pf_was=0
    if [ -f "$STATE_FILE" ] && [ ! -L "$STATE_FILE" ] && grep -qx "pf_was_enabled=[01]" "$STATE_FILE"; then
        pf_was=$(sed -n 's/^pf_was_enabled=\([01]\)$/\1/p' "$STATE_FILE" | head -1)
    elif sudo pfctl -s info 2>/dev/null | grep -q "Status: Enabled"; then
        pf_was=1
    fi
    rm -f "$STATE_FILE" 2>/dev/null || sudo rm -f "$STATE_FILE"
    ( set -C; echo "pf_was_enabled=$pf_was" > "$STATE_FILE" )

    # Enable IP forwarding
    sudo sysctl -w net.inet.ip.forwarding=1

    # Set up NAT with pfctl.
    # First try a ruleset that keeps Apple's default anchors (same layout as
    # /etc/pf.conf, plus our one NAT rule). If pf rejects it, fall back to the
    # bare one-line NAT ruleset.
    NAT_CONF=$(mktemp /tmp/homepod-nat.XXXXXX)
    echo "Enabling NAT: $HOMEPOD_NET -> $INET_IF (the pod may reach: $NAT_TO)"

    cat > "$NAT_CONF" << PFEOF
scrub-anchor "com.apple/*"
nat-anchor "com.apple/*"
nat on $INET_IF from $HOMEPOD_NET to $NAT_TO -> ($INET_IF)
rdr-anchor "com.apple/*"
dummynet-anchor "com.apple/*"
anchor "com.apple/*"
load anchor "com.apple" from "/etc/pf.anchors/com.apple"
PFEOF

    if ! out=$(sudo pfctl -f "$NAT_CONF" 2>&1); then
        cat > "$NAT_CONF" << PFEOF
nat on $INET_IF from $HOMEPOD_NET to $NAT_TO -> ($INET_IF)
PFEOF
        if ! out=$(sudo pfctl -f "$NAT_CONF" 2>&1); then
            echo "ERROR: pfctl refused the NAT rule:"
            echo "$out"
            rm -f "$NAT_CONF"
            exit 1
        fi
    fi
    rm -f "$NAT_CONF"

    # Turn pf on ("already enabled" is fine).
    sudo pfctl -e >/dev/null 2>&1 || true

    if ! sudo pfctl -s nat 2>/dev/null | grep -q "172\.16\.42\.0/24"; then
        echo "ERROR: NAT rule is not loaded. Check: sudo pfctl -s nat"
        exit 1
    fi

    echo ""
    echo "=== Network sharing active ==="
    if [ "$NAT_TO" = any ]; then
        echo "HomePod ($USB_IF) can now reach the internet through $INET_IF"
    else
        echo "HomePod ($USB_IF) can now reach $NAT_TO through $INET_IF, and nothing else"
    fi
    if ping -c 1 -t 2 "$HOMEPOD_IP" >/dev/null 2>&1; then
        echo "HomePod $HOMEPOD_IP answers ping."
    else
        echo "WARNING: HomePod $HOMEPOD_IP does not answer ping yet."
    fi
    echo "Test from HomePod: wget -q -O- http://example.com/"
    echo ""
    echo "To stop: $0 stop"
}

# ---------------------------------------------------------------------------
do_stop() {
    # The note is read as text, never run: this may be root, and /tmp is anyone's.
    local pf_was_enabled=1
    if [ -f "$STATE_FILE" ] && [ ! -L "$STATE_FILE" ] && grep -qx "pf_was_enabled=0" "$STATE_FILE"; then
        pf_was_enabled=0
    fi

    echo "Stopping HomePod network sharing..."
    sudo sysctl -w net.inet.ip.forwarding=0

    # Put the stock macOS ruleset back.
    if [ -f /etc/pf.conf ]; then
        sudo pfctl -f /etc/pf.conf >/dev/null 2>&1 || true
    fi
    # Only switch pf off if it was off before we started.
    if [ "$pf_was_enabled" = "0" ]; then
        sudo pfctl -d >/dev/null 2>&1 || true
    fi
    rm -f "$STATE_FILE" 2>/dev/null || sudo rm -f "$STATE_FILE"
    echo "Stopped. NAT rule removed, IP forwarding off."
}

# ---------------------------------------------------------------------------
do_status() {
    local USB_IF
    echo "=== IP forwarding ==="
    sysctl net.inet.ip.forwarding

    echo ""
    echo "=== HomePod interface ==="
    USB_IF=$(find_usb_if)
    if [ -n "$USB_IF" ]; then
        echo "Interface: $USB_IF"
        ifconfig "$USB_IF" 2>/dev/null | grep -E "inet |status|ether" || true
    else
        echo "Not found"
    fi

    echo ""
    echo "=== Internet interface ==="
    USB_IF=$(find_inet_if "$USB_IF")
    echo "${USB_IF:-Not found}"

    echo ""
    echo "=== NAT rules (needs sudo) ==="
    sudo pfctl -s nat 2>/dev/null || echo "(pf not running)"

    echo ""
    echo "=== Connectivity ==="
    if ping -c 1 -t 2 "$HOMEPOD_IP" >/dev/null 2>&1; then
        echo "HomePod $HOMEPOD_IP reachable"
    else
        echo "HomePod $HOMEPOD_IP NOT reachable"
    fi
}

if [ "${1:-}" = "--portal-only" ] || [ "${2:-}" = "--portal-only" ]; then
    NAT_TO=$(portal_host)
    case "$NAT_TO" in
        ''|*[!0-9.]*)
            echo "ERROR: --portal-only needs PORTAL_URL=http://<numeric address>:<port> in $PORTAL_ENV"
            echo "(the pod cannot look names up; found: '${NAT_TO:-nothing}')"
            exit 1 ;;
    esac
    [ "${1:-}" = "--portal-only" ] && set -- start
fi

case "${1:-start}" in
    start)  do_start ;;
    stop)   do_stop ;;
    status) do_status ;;
    *)      echo "Usage: $0 [start|stop|status]"; exit 1 ;;
esac
