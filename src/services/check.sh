# One look at the way out. Prints
#   @way DEVICE KIND            what the internet is reached through (nothing when there is no way)
#   @link DEVICE KIND ROUTER    the Wi-Fi or cable behind it, and its router when it has one
#   router ... / internet ...   what ping heard from each, three tries each
# KIND is wifi, cable or vpn.

kind() {
    case $(cat "/sys/class/net/$1/type" 2>/dev/null) in 512 | 65534) echo vpn && return ;; esac
    if [ -e "/sys/class/net/$1/phy80211" ]; then echo wifi; else echo cable; fi
}

way=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1)
[ -n "$way" ] && echo "@way $way $(kind "$way")"

# The first default route that isn't a tunnel: they're listed best first.
link=$(ip -4 route show default 2>/dev/null |
    sed -n 's/^default via \([^ ]*\) dev \([^ ]*\).*/\2 \1/p; s/^default dev \([^ ]*\).*/\1/p' |
    while read -r device gateway; do
        kind=$(kind "$device")
        [ "$kind" = vpn ] || { echo "$device $kind $gateway"; break; }
    done)
[ -n "$link" ] && echo "@link $link"

# Both at once, so a silent one doesn't hold up the other.
ask() {
    LC_ALL=C ping -n -c 3 -i 0.2 -W 1 "$1" 2>/dev/null
}
router=$(echo "$link" | cut -s -d ' ' -f 3)
[ -n "$router" ] && ask "$router" | sed 's/^/router /' &
[ -n "$way" ] && { ask 1.1.1.1 || ask 9.9.9.9; } | sed 's/^/internet /' &
wait
