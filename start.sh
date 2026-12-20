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
# Each log is cut to its last four fifths past this size (Meitou 0.39+; server default 200 MiB).
if [ -n "${LOG_CAP_MB:-}" ] && [ "$LOG_CAP_MB" != "0" ]; then
    export MEITOU_LOG_CAP_MB="$LOG_CAP_MB"
fi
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

# Installed mods for the extension: source, Workshop id, Name.mod, title, last update, code mod
# id (meitou.json "id", the key of its settings in meitou.user.json), 1 when it has Lua scripts.
mod_code_fields() {
    local dir=$1 code="" lua=0
    if [ -f "$dir/meitou.json" ]; then
        # the first "id" is the mod's own (manifests put it first; dependencies come later)
        code=$(tr -d '\r\n' < "$dir/meitou.json" | grep -o '"id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 \
            | sed 's:.*"\([^"]*\)"$:\1:' | tr '\t' ' ')
    fi
    compgen -G "$dir/scripts/init/*.lua" > /dev/null && lua=1
    printf '%s\t%s' "$code" "$lua"
}
write_mod_inventory() {
    local mod dir id info title stamp
    for mod in "$KENSHI_PATH"/mods/*/*.mod; do
        [ -f "$mod" ] || continue
        printf 'local\t\t%s\t\t\t%s\n' "$(basename "$mod")" "$(mod_code_fields "$(dirname "$mod")")"
    done
    for mod in "$KENSHI_PATH"/../../workshop/content/233860/*/*.mod; do
        [ -f "$mod" ] || continue
        dir=$(dirname "$mod"); id=$(basename "$dir")
        info=$(cat "$dir"/_*.info 2>/dev/null | tr -d '\r\n')
        title=$(sed -n 's:.*<title>\([^<]*\)</title>.*:\1:p' <<< "$info" | tr '\t' ' ')
        stamp=$(sed -n 's:.*<lastUpdate>\([^<]*\)</lastUpdate>.*:\1:p' <<< "$info")
        printf 'workshop\t%s\t%s\t%s\t%s\t%s\n' "$id" "$(basename "$mod")" "$title" "$stamp" "$(mod_code_fields "$dir")"
    done
}
write_mod_inventory > data/.meitou/mods.tsv.tmp && mv data/.meitou/mods.tsv.tmp data/.meitou/mods.tsv

# Workshop mod updates. Players' Steam clients update their mods on their own and Meitou refuses a
# player whose mods differ from the server's, so the server follows the Workshop: at each start the
# enabled Workshop mods (and those queued by the extension in workshop-add.txt) newer on Steam than
# the copy installed here are downloaded with SteamCMD into the shared Kenshi install.
#   data/.meitou/workshop.tsv       id, Workshop time_updated of the installed copy
#   data/.meitou/mods-history.tsv   unix time, id, updated|added|failed, previous, new time_updated
#   data/.meitou/workshop.log       last SteamCMD run
STEAM_ROOT=$(cd "$KENSHI_PATH/../../.." 2>/dev/null && pwd)
WORKSHOP_DIR="$STEAM_ROOT/steamapps/workshop/content/233860"
WS_STATE=data/.meitou/workshop.tsv
WS_ADD=data/.meitou/workshop-add.txt
WS_HISTORY=data/.meitou/mods-history.tsv

# "id<TAB>time_updated" for the given ids, 100 per request (GetPublishedFileDetails needs no key).
steam_times() {
    local i=0 args=() id
    for id in "$@"; do
        args+=(--data-urlencode "publishedfileids[$i]=$id")
        i=$((i + 1))
        if [ "$i" = 100 ]; then
            _steam_post "$i" "${args[@]}" || return 1
            i=0 args=()
        fi
    done
    [ "$i" = 0 ] || _steam_post "$i" "${args[@]}"
}
_steam_post() {
    local count=$1; shift
    curl -fsS -m 30 --retry 2 -d "itemcount=$count" "$@" \
        https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/ \
        | bin/jq -r '.response.publishedfiledetails[] | select(.result == 1 and .consumer_app_id == 233860)
            | "\(.publishedfileid)\t\(.time_updated)"'
}

# Queued items now installed join the end of the load order; the others stay queued.
add_queued_mods() {
    [ -f "$WS_ADD" ] || return 0
    local id mod
    for id in $(grep -Eo '^[0-9]{1,20}$' "$WS_ADD"); do
        if [ -d "$WORKSHOP_DIR/$id" ]; then
            for mod in "$WORKSHOP_DIR/$id"/*.mod; do
                [ -f "$mod" ] || continue
                mod=$(basename "$mod")
                tr -d '\r' < data/mods.cfg | grep -qxF "$mod" || printf '%s\n' "$mod" >> data/mods.cfg
            done
        else
            echo "$id"
        fi
    done > "$WS_ADD.tmp"
    mv "$WS_ADD.tmp" "$WS_ADD"
    [ -s "$WS_ADD" ] || rm -f "$WS_ADD"
}

update_workshop_mods() {
    [ "${MODS_AUTO_UPDATE:-1}" = 1 ] || return 0
    if [ ! -x steamcmd/steamcmd.sh ] || [ ! -x bin/jq ]; then
        echo "[meitou] SteamCMD missing: reinstall the server to get Workshop mod updates."
        return 0
    fi
    if [ -z "$STEAM_ROOT" ] || ! mkdir -p "$WORKSHOP_DIR" 2>/dev/null || [ ! -w "$WORKSHOP_DIR" ]; then
        echo "[meitou] The Kenshi install is read-only: Workshop mods are not updated."
        return 0
    fi
    touch "$WS_STATE" "$WS_HISTORY"

    local enabled queued ids
    enabled=$(awk -F'\t' 'NR == FNR { if ($1 == "workshop") id[$3] = $2; next }
        { sub(/\r$/, "") } ($0 in id) { print id[$0] }' data/.meitou/mods.tsv data/mods.cfg)
    queued=$(grep -Eo '^[0-9]{1,20}$' "$WS_ADD" 2>/dev/null)
    mapfile -t ids < <(printf '%s\n%s\n' "$enabled" "$queued" | grep -E '^[0-9]+$' | sort -u)
    [ "${#ids[@]}" = 0 ] && return 0

    local times
    if ! times=$(steam_times "${ids[@]}"); then
        echo "[meitou] The Steam Workshop did not answer: mods not checked."
        return 0
    fi

    # Queued ids that are not Kenshi Workshop items are dropped.
    if [ -f "$WS_ADD" ]; then
        awk -F'\t' 'NR == FNR { ok[$1] = 1; next } ($1 in ok)' - "$WS_ADD" <<< "$times" > "$WS_ADD.tmp"
        mv "$WS_ADD.tmp" "$WS_ADD"
    fi

    # Decide per item: download (missing or newer on Steam) or adopt (first sight of a copy
    # already installed: its time is recorded as current, as it came from an up-to-date client).
    local plan now
    now=$(date +%s)
    plan=$(awk -F'\t' -v dir="$WORKSHOP_DIR" -v queued="$(tr '\n' ' ' <<< "$queued")" '
        BEGIN { n = split(queued, q, " "); for (i = 1; i <= n; i++) isq[q[i]] = 1 }
        FILENAME == ARGV[1] { have[$1] = $2; next }
        {
            id = $1; t = $2
            present = (system("test -d \"" dir "/" id "\"") == 0)
            prev = (id in have) ? have[id] : "-"
            if (!present) print id "\tget\t" (isq[id] ? "added" : "updated") "\t" prev "\t" t
            else if (!(id in have)) print id "\tadopt\t-\t-\t" t
            else if (t + 0 > have[id] + 0) print id "\tget\tupdated\t" have[id] "\t" t
        }' "$WS_STATE" - <<< "$times")

    # Adopted items: record their time.
    awk -F'\t' '$2 == "adopt" { print $1 "\t" $5 }' <<< "$plan" >> "$WS_STATE"

    local get
    mapfile -t get < <(awk -F'\t' '$2 == "get" { print $1 }' <<< "$plan")
    if [ "${#get[@]}" = 0 ]; then
        echo "[meitou] Workshop mods up to date (${#ids[@]} checked)."
        add_queued_mods
        return 0
    fi

    echo "[meitou] Downloading ${#get[@]} Workshop mod(s) with SteamCMD..."
    local cmd=(+force_install_dir "$STEAM_ROOT" +login anonymous) id
    for id in "${get[@]}"; do cmd+=(+workshop_download_item 233860 "$id" validate); done
    timeout 1800 steamcmd/steamcmd.sh "${cmd[@]}" +quit > data/.meitou/workshop.log 2>&1
    grep -E 'Success\. Downloaded item|ERROR|Failed' data/.meitou/workshop.log | sed 's/^/[steamcmd] /' | tail -n 40

    # Record the results; new items are appended to the load order.
    local kind prev t ok
    while IFS=$'\t' read -r id _ kind prev t; do
        [ -z "$id" ] && continue
        ok=0
        grep -q "Success\. Downloaded item $id " data/.meitou/workshop.log && [ -d "$WORKSHOP_DIR/$id" ] && ok=1
        if [ "$ok" = 1 ]; then
            awk -F'\t' -v id="$id" '$1 != id' "$WS_STATE" > "$WS_STATE.tmp" && mv "$WS_STATE.tmp" "$WS_STATE"
            printf '%s\t%s\n' "$id" "$t" >> "$WS_STATE"
            printf '%s\t%s\t%s\t%s\t%s\n' "$now" "$id" "$kind" "$prev" "$t" >> "$WS_HISTORY"
        else
            printf '%s\t%s\tfailed\t%s\t%s\n' "$now" "$id" "$prev" "$t" >> "$WS_HISTORY"
        fi
    done < <(awk -F'\t' '$2 == "get"' <<< "$plan")
    tail -n 2000 "$WS_HISTORY" > "$WS_HISTORY.tmp" && mv "$WS_HISTORY.tmp" "$WS_HISTORY"
    add_queued_mods
    write_mod_inventory > data/.meitou/mods.tsv.tmp && mv data/.meitou/mods.tsv.tmp data/.meitou/mods.tsv
}
update_workshop_mods

read -r -a extra <<< "${EXTRA_ARGS:-}"
world=""
for a in "${extra[@]}"; do
    case "$a" in --new-game|--load|--continue) world=given ;; esac
done
# The extension's choice for this start only: a save folder of data/save (--load) or @new.
START_SAVE=data/.meitou/start-save
if [ -z "$world" ] && [ -f "$START_SAVE" ]; then
    choice=$(head -n 1 "$START_SAVE" | tr -d '\r')
    rm -f "$START_SAVE"
    if [ "$choice" = "@new" ]; then
        args+=(--new-game); world=given
        echo "[meitou] Starting a new world (asked from the panel)."
    elif [ -n "$choice" ] && [[ "$choice" != *..* ]] && [ -f "data/save/$choice/quick.save" ]; then
        args+=(--load "save/$choice"); world=given
        echo "[meitou] Loading the save '$choice' (asked from the panel)."
    else
        echo "[meitou] The save '$choice' asked from the panel does not exist: continuing the newest one."
    fi
fi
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
