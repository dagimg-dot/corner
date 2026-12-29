# Prints everything the sound page shows: pactl's whole list as one line of JSON,
# then PipeWire's settings (the default devices and which app is pinned where).
pactl -f json list
echo # pactl ends without a new line
pw-metadata -n default
