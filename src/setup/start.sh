#!/bin/sh
# greetd runs this to show the login screen: a niri with nothing in it but
# `corner login`. When that doesn't work twice, there's a plain text login.

here=$(dirname "$0")
export PATH=/usr/local/bin:/usr/bin CORNER_LOGIN_DONE="$XDG_RUNTIME_DIR/corner-login-done"

# At boot the screen may not be there yet. SDDM waits for the same.
for _ in $(seq 50); do
    [ "$(loginctl show-seat seat0 --property=CanGraphical --value)" = no ] || break
    sleep 0.2
done

for _ in 1 2; do
    rm -f "$CORNER_LOGIN_DONE"
    # With a mistake in them niri would take its own settings instead, and those
    # have a shortcut for a terminal.
    niri validate --config "$here/niri.kdl" > /dev/null 2>&1 || break

    # It learns its own number, to be ended by. Its output goes into the journal:
    # on this console it would show in between.
    sh -c 'CORNER_LOGIN_NIRI=$$ exec systemd-cat --identifier=corner-login niri --config "$0"' "$here/niri.kdl" &
    niri=$!
    # greetd stops only this script. A niri left behind would keep the screen.
    trap 'kill $niri; wait $niri; exit' TERM INT HUP
    wait $niri

    [ -e "$CORNER_LOGIN_DONE" ] && exit
    sleep 1
done

exec agreety --cmd niri-session
