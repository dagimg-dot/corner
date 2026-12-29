# Prints "on" or "off", then one line per Bluetooth device: address, paired, connected,
# battery, kind and name, with tabs between.

LC_ALL=C bluetoothctl show | grep -q 'Powered: yes' && echo on || echo off

bluetoothctl devices | while read -r _ address _; do
    LC_ALL=C bluetoothctl info "$address" | awk -v address="$address" '
        /^\tName:/ || /^\tAlias:/ { sub(/^\t[A-Za-z]*: /, ""); name = $0 }
        /^\tPaired:/    { paired = $2 }
        /^\tConnected:/ { connected = $2 }
        /^\tIcon:/      { icon = $2 }
        /Battery Percentage:/ { gsub(/[()]/, "", $NF); battery = $NF }
        END { printf "%s\t%s\t%s\t%s\t%s\t%s\n", address, paired, connected, battery, icon, name }'
done
