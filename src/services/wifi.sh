# wifi.sh             prints whether Wi-Fi is on, the connection, the saved networks and those in range
# wifi.sh join NAME   joins a new network; its password, if any, comes on stdin
# wifi.sh share       prints a QR code that joins the network in use, drawn with "#"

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

# The password goes from NetworkManager to qrencode through pipes and the shell's
# own memory: never into an argument, a variable of the environment or a file.
if [ "$1" = share ]; then
    uuid=$(nmcli -t -f UUID,TYPE,DEVICE connection show --active | sed -n "s/:802-11-wireless:$device\$//p")
    [ -n "$uuid" ] || exit 1
    get() { nmcli -e no -s -g "$1" connection show uuid "$uuid"; }
    # The signs that mean something in the code's text.
    escape() { sed 's/[\\;,:"]/\\&/g'; }

    case $(get 802-11-wireless-security.key-mgmt) in
    wpa-psk | sae) type=WPA ;;
    '' | owe) type=nopass ;;
    *) exit 1 ;;
    esac

    password=
    if [ $type = WPA ]; then
        password=$(get 802-11-wireless-security.psk | escape)
        [ -n "$password" ] || exit 1
    fi
    name=$(get 802-11-wireless.ssid | escape)
    hidden=
    [ "$(get 802-11-wireless.hidden)" = yes ] && hidden='H:true;'

    printf 'WIFI:T:%s;S:%s;P:%s;%s;' "$type" "$name" "$password" "$hidden" | qrencode -l Q -t ASCII -m 0 -o -
    exit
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
