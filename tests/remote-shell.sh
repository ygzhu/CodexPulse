#!/bin/sh
# Run the shipped installer and native reader inside the test's temporary HOME.
# Only the SSH diagnostic, the guest OS and GNU-specific options are simulated.
set -eu
printf 'debug1: Server host key: ssh-ed25519 SHA256:%s\n' "$TEST_HOST_KEY" >&2
uname() {
    case "$1" in
        -s) echo Linux ;;
        -m) echo aarch64 ;;
        *) exit 1 ;;
    esac
}
sha256sum() {
    /usr/bin/shasum -a 256 "$1"
}
mv() {
    [ "$1" = -fT ] && [ "$2" = -- ] || exit 1
    /bin/mv -f "$3" "$4"
}
. "$1"
