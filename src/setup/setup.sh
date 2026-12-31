# Makes `corner login` the login screen, in place of the one you have, or undoes
# that. It's built into the program, which starts it with everything it needs.
#
# It changes nothing until the next restart, and removes no other login screen.
# What it writes:
#   /usr/local/lib/corner      the program and what starts it
#   /var/lib/corner-login      copies of your wallpaper, photo and settings
#   /etc/pam.d/corner-login*   how a password is checked and a session opened
#   /etc/greetd/config.toml    the one that was there is kept beside it

set -eu
umask 022
what=$1 program=$2 start=$3 niri=$4 share=$5

lib=/usr/local/lib/corner
folder=/var/lib/corner-login
config=/etc/greetd/config.toml
before=$lib/login-before # what to go back to
manager=/etc/systemd/system/display-manager.service

stop() { echo "$1" >&2; exit 1; }
[ "$(id -u)" = 0 ] || stop "This needs sudo: sudo $program login $what"

if [ "$what" = undo ]; then
    [ -f "$before" ] || stop "Corner isn't the login screen, so there is nothing to undo."
    case $(cat "$before") in
        none) systemctl disable greetd ;;
        *) systemctl enable --force "$(cat "$before")" ;; # takes greetd's place
    esac
    if [ -f "$config.before-corner" ]; then mv "$config.before-corner" "$config"; else rm -f "$config"; fi
    rm -rf "$lib" "$folder" /etc/pam.d/corner-login /etc/pam.d/corner-login-greeter
    echo "Undone. From the next restart on, logging in is as it was before Corner."
    exit
fi

who=${SUDO_USER-}
[ -n "$who" ] && [ "$who" != root ] || stop "Run this with sudo, as the person who logs in: sudo $program login setup"
home=$(getent passwd "$who" | cut -d : -f 6)
settings=$home/.config/niri/config.kdl

command -v greetd > /dev/null && id greeter > /dev/null 2>&1 || stop "The login screen needs greetd. Install that package first, then run this again."
[ -f /etc/pam.d/system-login ] || stop "This only knows Arch Linux's login rules, and yours are different. Nothing was changed."
# With [_], or it would find itself: this script is in there too.
grep -q 'pam_start[_]confdir' "$program" && stop "$program is a test build that takes any password."

# Everything is checked in here before anything changes.
new=$(mktemp -d)
trap 'rm -rf "$new"' EXIT

# Your screens, keyboard and pointer, so it looks and types like your desktop.
printf '%s\n' "$niri" > "$new/niri.kdl"
[ ! -f "$settings" ] || awk '/^(output|input|cursor)[ {]/ { on = 1 } on { print } /^}/ { on = 0 }' "$settings" >> "$new/niri.kdl"
niri validate --config "$new/niri.kdl" > "$new/log" 2>&1 || { cat "$new/log" >&2; stop "niri doesn't take these settings. Nothing was changed."; }

# First, so that whatever happens from here on can be undone.
install -d "$lib"
now=$(basename "$(readlink "$manager" || echo none)")
[ -f "$before" ] || echo "$now" > "$before"

install -m 755 "$program" "$lib/corner.new"
mv -f "$lib/corner.new" "$lib/corner"
printf '%s\n' "$start" > "$new/start.sh"
install -m 755 "$new/start.sh" "$lib/start.sh"
install -m 644 "$new/niri.kdl" "$lib/niri.kdl"

# Only the login screen may look into it.
install -d -m 2750 -o "$who" -g greeter "$folder"
# The shell does this from now on, whenever something changes.
runuser -u "$who" -- env HOME="$home" sh -c "$share" share "$folder" ||
    echo "The wallpaper couldn't be copied. The shell tries again when it starts."

# As SDDM has it: the keyring opens with the same password.
cat > /etc/pam.d/corner-login << 'END'
#%PAM-1.0
auth        include     system-login
-auth       optional    pam_gnome_keyring.so
-auth       optional    pam_kwallet5.so
account     include     system-login
password    include     system-login
session     optional    pam_keyinit.so          force revoke
session     include     system-login
-session    optional    pam_gnome_keyring.so    auto_start
-session    optional    pam_kwallet5.so         auto_start
END
cat > /etc/pam.d/corner-login-greeter << 'END'
#%PAM-1.0
auth        required    pam_permit.so
account     required    pam_permit.so
password    required    pam_deny.so
session     required    pam_unix.so
session     optional    pam_systemd.so
END

[ ! -f "$config" ] || [ -f "$config.before-corner" ] || cp -p "$config" "$config.before-corner"
cat > "$config" << END
# Written by \`corner login setup\`.
[terminal]
vt = 1

[general]
# niri-session reads your profile itself.
source_profile = false
service = "corner-login"

[default_session]
command = "$lib/start.sh"
user = "greeter"
service = "corner-login-greeter"
END

[ "$now" = greetd.service ] || systemctl enable --force greetd

echo "Corner is the login screen from the next restart on."
echo "If the screen ever stays black: Ctrl+Alt+F2, log in, then: sudo $lib/corner login undo"
