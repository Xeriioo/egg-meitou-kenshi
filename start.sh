#!/bin/bash
# Meitou (Kenshi) dedicated server under Calagopus.
#
# The server has no console of its own and quits without saving on a signal: only RCON `stop`
# (or the web console) saves first. This wrapper therefore:
#   - starts the server in its own session (tini -g would otherwise hand it SIGTERM directly),
#     with RCON on loopback and a random password made at each start;
#   - sends every line typed in the Calagopus console to RCON (`help`, `players`, `say hi`, `save`...);
#   - on `stop` (the egg's stop command) or SIGTERM/SIGINT, asks RCON `stop` (save + exit) and waits.
set -u
cd /home/container || exit 1

RCON_PORT=27999
STOP_WAIT=${STOP_WAIT:-120}
export HOME=/home/container
export KENSHI_PATH="${KENSHI_PATH:-/kenshi/steamapps/common/Kenshi}"
export MEITOU_DATA_DIR=/home/container/data
export XDG_CONFIG_HOME=/home/container/data/config
MEITOU_RCON_PASSWORD="$(head -c 24 /dev/urandom | base64 | tr -d '/+=')"
export MEITOU_RCON_PASSWORD
mkdir -p data/logs data/config

if [ ! -f "$KENSHI_PATH/data/gamedata.base" ]; then
    echo "[meitou] No Kenshi install at $KENSHI_PATH (data/gamedata.base missing)."
    echo "[meitou] Attach the 'Kenshi install' mount to this server and check the KENSHI_PATH variable."
    exit 1
fi
if [ ! -x meitou/MeitouClient ] || [ ! -x bin/rcon ]; then
    echo "[meitou] Server files missing: reinstall the server from the Settings tab."
    exit 1
fi

args=(--server --no-gpu --listen "${SERVER_PORT}" --rcon-port "$RCON_PORT"
      --player-mode "${PLAYER_MODE:-clans}" --nav-prebake "${NAV_PREBAKE:-towns}")
[ "${MAX_PLAYERS:-0}" != "0" ] && args+=(--max-players "$MAX_PLAYERS")
[ "${PAUSE_WHEN_EMPTY:-1}" = "1" ] && args+=(--pause-when-empty)
[ -n "${MOTD:-}" ] && args+=(--motd "$MOTD")
# Web administration for the panel extension (bzh.clem.meitou): it reaches this port through a
# Wings tunnel to the container, so the port needs no allocation. New password at each start,
# handed over in a file only the server owner (and the panel) can read.
mkdir -p data/.meitou
if [ "${ADMIN_PORT:-0}" != "0" ]; then
    MEITOU_ADMIN_PASSWORD="$(head -c 24 /dev/urandom | base64 | tr -d '/+=')"
    export MEITOU_ADMIN_PASSWORD
    args+=(--admin-port "$ADMIN_PORT" --admin-bind 0.0.0.0)
    (umask 077; printf 'port=%s\npassword=%s\n' "$ADMIN_PORT" "$MEITOU_ADMIN_PASSWORD" > data/.meitou/admin.secret)
else
    rm -f data/.meitou/admin.secret
fi

# Per-server mod load order, seeded once from the Kenshi install's own mods.cfg.
if [ ! -f data/mods.cfg ]; then
    cp "$KENSHI_PATH/data/mods.cfg" data/mods.cfg 2>/dev/null || : > data/mods.cfg
fi
export MEITOU_MODS_CFG=/home/container/data/mods.cfg

# Installed mods for the extension: source, Workshop id, Name.mod, title, last update.
write_mod_inventory() {
    local mod dir id info title stamp
    for mod in "$KENSHI_PATH"/mods/*/*.mod; do
        [ -f "$mod" ] && printf 'local\t\t%s\t\t\n' "$(basename "$mod")"
    done
    for mod in "$KENSHI_PATH"/../../workshop/content/233860/*/*.mod; do
        [ -f "$mod" ] || continue
        dir=$(dirname "$mod"); id=$(basename "$dir")
        info=$(cat "$dir"/_*.info 2>/dev/null | tr -d '\r\n')
        title=$(sed -n 's:.*<title>\([^<]*\)</title>.*:\1:p' <<< "$info" | tr '\t' ' ')
        stamp=$(sed -n 's:.*<lastUpdate>\([^<]*\)</lastUpdate>.*:\1:p' <<< "$info")
        printf 'workshop\t%s\t%s\t%s\t%s\n' "$id" "$(basename "$mod")" "$title" "$stamp"
    done
}
write_mod_inventory > data/.meitou/mods.tsv.tmp && mv data/.meitou/mods.tsv.tmp data/.meitou/mods.tsv
read -r -a extra <<< "${EXTRA_ARGS:-}"
world=""
for a in "${extra[@]}"; do
    case "$a" in --new-game|--load|--continue) world=given ;; esac
done
if [ -z "$world" ]; then
    if [ -n "$(find data/save -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n 1)" ]; then
        args+=(--continue)
    else
        args+=(--new-game)
    fi
fi
args+=("${extra[@]}")

echo "[meitou] $(cat meitou/VERSION 2>/dev/null || echo 'unknown version'), Kenshi at $KENSHI_PATH"
echo "[meitou] MeitouClient ${args[*]}"
cd data || exit 1
setsid ../meitou/MeitouClient "${args[@]}" < /dev/null &
PID=$!
cd .. || exit 1

rcon() { bin/rcon -a "127.0.0.1:$RCON_PORT" -p "$MEITOU_RCON_PASSWORD" "$1"; }

stopping=0
graceful_stop() {
    [ "$stopping" = 1 ] && return
    stopping=1
    echo "[meitou] Saving the world and stopping (up to ${STOP_WAIT} s)..."
    rcon stop || echo "[meitou] RCON stop failed"
    for _ in $(seq 1 "$STOP_WAIT"); do
        kill -0 "$PID" 2>/dev/null || return
        sleep 1
    done
    echo "[meitou] Still running after ${STOP_WAIT} s: SIGTERM (unsaved play since the last autosave is lost)"
    kill -TERM "$PID" 2>/dev/null
}
trap graceful_stop TERM INT

while kill -0 "$PID" 2>/dev/null; do
    if IFS= read -r -t 1 line; then
        line="${line%$'\r'}"
        [ -z "$line" ] && continue
        if [ "$line" = "stop" ]; then
            graceful_stop
            break
        fi
        rcon "$line" || echo "[meitou] RCON command failed (is the server still starting?)"
    else
        # timeout (status > 128) is normal; a closed stdin must not spin
        [ $? -le 128 ] && sleep 1
    fi
done
wait "$PID"
code=$?
echo "[meitou] Server exited with code $code"
exit "$code"
