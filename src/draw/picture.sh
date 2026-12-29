# picture.sh SIZE cover|contain NAME...
# Prints the first NAME that is a picture as raw BGRA pixels, SIZE is "66x66".
# A name is a file, a web address, an app or an icon. An app stands for its icon.

size=$1 fit=$2
shift 2
data=${XDG_DATA_HOME:-$HOME/.local/share}

if [ "$fit" = cover ]; then
    filter="scale=$size:force_original_aspect_ratio=increase:flags=area,crop=$(echo "$size" | tr x :)"
else
    filter="format=bgra,scale=$size:force_original_aspect_ratio=decrease:flags=area,pad=$(echo "$size" | tr x :):-1:-1:black@0"
fi

show() {
    case "$1" in
        *.svg|*.svgz) rsvg-convert --keep-aspect-ratio -w "${size%x*}" -h "${size#*x}" "$1" | timeout 5 ffmpeg -v error -i - -vf "$filter" -frames:v 1 -f rawvideo -pix_fmt bgra - ;;
        http*)        timeout 10 ffmpeg -v error -i "$1" -vf "$filter" -frames:v 1 -f rawvideo -pix_fmt bgra - ;;
        *)            timeout 5 ffmpeg -v error -i "file:$1" -vf "$filter" -frames:v 1 -f rawvideo -pix_fmt bgra - ;;
    esac
    exit
}

# The best file for an icon in the chosen theme, then in the common one.
# Drawings first, then the largest picture.
icon() {
    theme=$(gsettings get org.gnome.desktop.interface icon-theme 2>/dev/null | tr -d "'")
    for name in "$theme" hicolor Adwaita; do
        for root in "$data/icons" /usr/share/icons /var/lib/flatpak/exports/share/icons "$data/flatpak/exports/share/icons"; do
            [ -n "$name" ] && [ -d "$root/$name" ] || continue
            found=$(find -L "$root/$name" \( -iname "$1.svg" -o -iname "$1.png" \) 2>/dev/null | sort -V | awk '/\.svg$/ { svg = $0 } { last = $0 } END { print svg ? svg : last }')
            [ -n "$found" ] && show "$found"
        done
    done
    for file in /usr/share/pixmaps/"$1".*; do
        [ -f "$file" ] && show "$file"
    done
}

for name; do
    case "$name" in
        /*) [ -f "$name" ] && show "$name"; continue ;;
        http://*|https://*) show "$name" ;;
        ''|*/*) continue ;;
    esac

    for root in "$data/applications" /usr/share/applications /var/lib/flatpak/exports/share/applications "$data/flatpak/exports/share/applications"; do
        entry=$(find -L "$root" -maxdepth 1 -iname "${name%.desktop}.desktop" 2>/dev/null | head -n 1)
        [ -n "$entry" ] || continue
        value=$(sed -n 's/^Icon=//p' "$entry" | head -n 1)
        case "$value" in
            /*) [ -f "$value" ] && show "$value" ;;
            ?*) icon "$value" ;;
        esac
    done
    icon "$name"
done
exit 1
