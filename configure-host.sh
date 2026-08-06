#!/bin/bash
# configure-host.sh
# This script changes a hostname, a LAN IP address, or an /etc/hosts entry.

# Ignore the signals required by the assignment.
trap '' TERM HUP INT

# Run as root because the configuration files need administrator permission.
if [ "$(id -u)" -ne 0 ]; then
    exec sudo "$0" "$@"
fi

VERBOSE=0
ACTIONS=0
LAN_INTERFACE="eth0"
NETPLAN_FILE="/etc/netplan/99-lab3-eth0.yaml"

# Check for verbose mode before doing any work.
for ARGUMENT in "$@"; do
    if [ "$ARGUMENT" = "-verbose" ]; then
        VERBOSE=1
    fi
done

show_message() {
    if [ "$VERBOSE" -eq 1 ]; then
        echo "$1"
    fi
}

show_error() {
    echo "ERROR: $1" >&2
    exit 1
}

# This is a simple IPv4 format check.
valid_ip() {
    echo "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'
}

# Add or correct one entry in /etc/hosts.
# Return 0 when a change was made and 1 when no change was needed.
update_hosts_file() {
    IP_ADDRESS="$1"
    HOST_NAME="$2"

    if grep -Eq "^[[:space:]]*$IP_ADDRESS[[:space:]]+$HOST_NAME([[:space:]]|$)" /etc/hosts; then
        return 1
    fi

    # Remove an old entry for the same host name, then add the correct one.
    sed -i -E "/^[[:space:]]*[^#].*[[:space:]]$HOST_NAME([[:space:]]|$)/d" /etc/hosts ||
        show_error "Could not update /etc/hosts."

    echo "$IP_ADDRESS $HOST_NAME" >> /etc/hosts ||
        show_error "Could not add an entry to /etc/hosts."

    return 0
}

change_name() {
    NEW_NAME="$1"
    OLD_NAME=$(hostname)
    CHANGED=0

    if [ "$OLD_NAME" != "$NEW_NAME" ]; then
        sed -i "s/\\<$OLD_NAME\\>/$NEW_NAME/g" /etc/hosts ||
            show_error "Could not update the hostname in /etc/hosts."
        CHANGED=1
    fi

    if ! grep -qw "$NEW_NAME" /etc/hosts; then
        echo "127.0.1.1 $NEW_NAME" >> /etc/hosts ||
            show_error "Could not add the hostname to /etc/hosts."
        CHANGED=1
    fi

    if [ "$(cat /etc/hostname 2>/dev/null)" != "$NEW_NAME" ]; then
        echo "$NEW_NAME" > /etc/hostname ||
            show_error "Could not update /etc/hostname."
        CHANGED=1
    fi

    if [ "$OLD_NAME" != "$NEW_NAME" ]; then
        hostnamectl set-hostname "$NEW_NAME" >/dev/null 2>&1 ||
            show_error "Could not apply the new hostname."
        CHANGED=1
    fi

    if [ "$CHANGED" -eq 1 ]; then
        logger "configure-host: changed hostname from $OLD_NAME to $NEW_NAME" ||
            show_error "Could not write to the system log."
        show_message "Hostname changed from $OLD_NAME to $NEW_NAME."
    else
        show_message "Hostname is already $NEW_NAME; no change required."
    fi
}

change_ip() {
    NEW_IP="$1"
    CURRENT_NAME=$(hostname)
    ADDRESS_OK=0
    FILE_OK=0
    NETWORK_CHANGED=0
    CHANGED=0

    if ! ip link show "$LAN_INTERFACE" >/dev/null 2>&1; then
        show_error "LAN interface $LAN_INTERFACE was not found."
    fi

    # Look at every address because the lab interface also has a management IP.
    if ip -4 address show dev "$LAN_INTERFACE" | grep -qw "$NEW_IP"; then
        ADDRESS_OK=1
    fi

    if [ -f "$NETPLAN_FILE" ] && grep -qF "$NEW_IP/24" "$NETPLAN_FILE"; then
        FILE_OK=1
    fi

    if [ "$ADDRESS_OK" -eq 0 ] || [ "$FILE_OK" -eq 0 ]; then
        cat > "$NETPLAN_FILE" <<EOF
network:
  version: 2
  ethernets:
    $LAN_INTERFACE:
      dhcp4: false
      addresses:
        - $NEW_IP/24
EOF

        if [ $? -ne 0 ]; then
            show_error "Could not write the Netplan file."
        fi

        chmod 600 "$NETPLAN_FILE" ||
            show_error "Could not set the Netplan file permissions."

        NETWORK_CHANGED=1
        CHANGED=1
    fi

    if update_hosts_file "$NEW_IP" "$CURRENT_NAME"; then
        CHANGED=1
    fi

    if [ "$NETWORK_CHANGED" -eq 1 ]; then
        netplan generate >/dev/null ||
            show_error "The Netplan configuration is not valid."
        netplan apply >/dev/null ||
            show_error "Could not apply the new IP address."
    fi

    if [ "$CHANGED" -eq 1 ]; then
        logger "configure-host: changed $LAN_INTERFACE IP address to $NEW_IP" ||
            show_error "Could not write to the system log."
        show_message "LAN interface $LAN_INTERFACE configured with IP $NEW_IP."
    else
        show_message "LAN interface $LAN_INTERFACE already has IP $NEW_IP; no change required."
    fi
}

change_host_entry() {
    ENTRY_NAME="$1"
    ENTRY_IP="$2"

    if update_hosts_file "$ENTRY_IP" "$ENTRY_NAME"; then
        logger "configure-host: updated /etc/hosts with $ENTRY_IP $ENTRY_NAME" ||
            show_error "Could not write to the system log."
        show_message "Updated /etc/hosts entry: $ENTRY_IP $ENTRY_NAME."
    else
        show_message "/etc/hosts already contains $ENTRY_IP $ENTRY_NAME; no change required."
    fi
}

# Read the command-line options from left to right.
while [ $# -gt 0 ]; do
    case "$1" in
        -verbose)
            shift
            ;;

        -name)
            if [ $# -lt 2 ]; then
                show_error "-name requires a hostname."
            fi
            change_name "$2"
            ACTIONS=$((ACTIONS + 1))
            shift 2
            ;;

        -ip)
            if [ $# -lt 2 ]; then
                show_error "-ip requires an IP address."
            fi
            if ! valid_ip "$2"; then
                show_error "$2 is not a valid IP address."
            fi
            change_ip "$2"
            ACTIONS=$((ACTIONS + 1))
            shift 2
            ;;

        -hostentry)
            if [ $# -lt 3 ]; then
                show_error "-hostentry requires a hostname and an IP address."
            fi
            if ! valid_ip "$3"; then
                show_error "$3 is not a valid IP address."
            fi
            change_host_entry "$2" "$3"
            ACTIONS=$((ACTIONS + 1))
            shift 3
            ;;

        *)
            show_error "Unknown option: $1"
            ;;
    esac
done

if [ "$ACTIONS" -eq 0 ]; then
    show_error "No configuration option was supplied."
fi

exit 0
