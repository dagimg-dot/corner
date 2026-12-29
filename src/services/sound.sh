# Prints the sound outputs, microphones and playing apps as one JSON object.
printf '{"output":"%s","input":"%s","sinks":%s,"sources":%s,"apps":%s}' \
    "$(pactl get-default-sink)" "$(pactl get-default-source)" \
    "$(pactl -f json list sinks)" "$(pactl -f json list sources)" "$(pactl -f json list sink-inputs)"
