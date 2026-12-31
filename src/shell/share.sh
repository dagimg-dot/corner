# share.sh FOLDER
# Copies what the login screen shows into FOLDER, a small home of its own: it
# runs as someone else, who can't look into this one. Does nothing until
# `corner login setup` has made that folder for us.

to=$1
[ -O "$to" ] || exit 0
state=.local/state/corner/state
settings=.config/corner/config.zon
umask 022

# A copy is never half there, and one that's the same stays.
put() {
    cmp -s "$1" "$to/$2" && return
    install -Dm644 "$1" "$to/$2.new" && mv -f "$to/$2.new" "$to/$2"
}

if [ -f "$HOME/$settings" ]; then put "$HOME/$settings" "$settings"; else rm -f "$to/$settings"; fi

for face in "$HOME/.face" "/usr/share/sddm/faces/$(id -un).face.icon"; do
    [ -f "$face" ] && put "$face" .face && break
done

# The same lines about wallpapers, but each names its copy.
mkdir -p "$to/pictures" "$to/${state%/*}"
while read -r key path; do
    case "$key" in wallpaper*) ;; *) continue ;; esac
    [ -f "$path" ] || continue
    copy=pictures/$(printf %s "$path" | cksum | cut -d ' ' -f 1)
    put "$path" "$copy" && echo "$key $to/$copy"
done < "$HOME/$state" > "$to/$state.new"
mv -f "$to/$state.new" "$to/$state"

for picture in "$to"/pictures/*; do
    grep -qF " $picture" "$to/$state" || rm -f "$picture"
done
