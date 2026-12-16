# Sent as a fixed SSH command. Only protocol lines and binary bytes arrive on stdin.
set -eu
umask 077
printf 'PULSE/1 %s %s %s\n' "$(uname -s)" "$(uname -m)" "$(id -un)"
# The Mac checks the SSH host key and login before sending the first command.
read -r action
[ "$action" = inspect ] || exit 1
base="$HOME/.local/share/codex-pulse"
directory="$base/bin"
core="$directory/pulse-core"
[ ! -L "$directory" ] && [ ! -L "$base" ] && [ ! -L "$core" ] || exit 1

checksum() {
    result=$(sha256sum "$1")
    printf '%s\n' "${result%% *}"
}

installed=missing
if [ -e "$core" ]; then
    [ -f "$core" ] || exit 1
    installed=$(checksum "$core")
fi
printf 'PULSE/1 %s\n' "$installed"
read -r action digest size
case "$action" in
    remove)
        if [ "$installed" != missing ]; then
            [ "$installed" = "$digest" ] || exit 1
            rm -- "$core"
        fi
        echo 'PULSE/1 removed'
        exit 0
        ;;
    install)
        mkdir -p "$directory"
        temporary=$(mktemp "$directory/.install.XXXXXXXX")
        trap 'rm -f -- "$temporary"' EXIT
        head -c "$size" > "$temporary"
        [ "$(checksum "$temporary")" = "$digest" ] || exit 1
        chmod 700 "$temporary"
        mv -fT -- "$temporary" "$core"
        trap - EXIT
        ;;
    start)
        [ "$installed" = "$digest" ] || exit 1
        ;;
    *) exit 1 ;;
esac
exec "$core" remote-reader
