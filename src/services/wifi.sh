# wifi.sh             prints whether Wi-Fi is on, the connection, the saved networks and those in range
# wifi.sh join NAME   joins a new network; its password, if any, comes on stdin

device=$(nmcli -t -f DEVICE,TYPE device | sed -n 's/:wifi$//p' | head -n 1)

saved() {
    nmcli -t -f UUID,TYPE connection show | sed -n 's/:802-11-wireless$//p'
}

if [ "$1" = join ]; then
    before=$(saved)
    nmcli --ask device wifi connect "$2" ifname "$device" 2>&1
    result=$?

    # Don't keep a network that never worked.
    if [ $result -ne 0 ]; then
        for uuid in $(saved); do
            case "$before" in *"$uuid"*) ;; *) nmcli connection delete "$uuid" ;; esac
        done
    fi
    exit $result
fi

echo @radio
nmcli radio wifi

echo @address
nmcli -g IP4.ADDRESS device show "$device" | head -n 1

echo @saved
uuids=$(saved)
[ -n "$uuids" ] && nmcli -t -f connection.uuid,802-11-wireless.ssid connection show $uuids

echo @networks
nmcli -t -f IN-USE,SIGNAL,FREQ,RATE,SECURITY,SSID device wifi list ifname "$device" --rescan no
