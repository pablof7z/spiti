#!/bin/sh
set -eu

export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export GIT_TERMINAL_PROMPT=0

mode="${1:?pass sync or test}"
shift
support="$HOME/Library/Application Support/SpitiIdleRender"

case "$mode" in
    sync) lock_timeout=0 ;;
    test) lock_timeout=120 ;;
    *) echo "Unknown idle rendering job: $mode" >&2; exit 64 ;;
esac

# Keep the checkout stable throughout an entire test and review.
exec /usr/bin/lockf -ks -t "$lock_timeout" "$support/checkout.lock" /bin/sh -eu -c '
    checkout=$1
    mode=$2
    shift 2
    cd "$checkout"

    if [ "$(git branch --show-current)" != master ] || [ -n "$(git status --porcelain)" ]; then
        echo "Expected a clean master checkout at $checkout" >&2
        exit 1
    fi

    git pull --ff-only --no-tags origin master
    if [ "$(git rev-parse HEAD)" != "$(git rev-parse FETCH_HEAD)" ]; then
        echo "The checkout has unpublished commits" >&2
        exit 1
    fi

    if [ "$mode" = test ]; then
        exec /bin/sh apps/ios/scripts/run-nightly-idle-render.sh "$@"
    fi
' spiti-launch "$support/checkout" "$mode" "$@"
