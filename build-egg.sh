#!/bin/sh
# Builds meitou-kenshi.egg.json (Calagopus egg export format) from install.sh + start.sh.
# Import: Admin > Nests > Games > Import egg, or POST /api/admin/nests/<nest>/eggs/import (see README).
set -eu
cd "$(dirname "$0")"
script=$(awk 'FNR==NR { body = body $0 "\n"; next } /^@@START_SH@@$/ { printf "%s", body; next } { print }' start.sh install.sh)

jq -n --arg script "$script" '
def var(name; env; def_; desc; rules; secret):
  {name: name, name_translations: {}, description: desc, description_translations: {}, order: 0,
   env_variable: env, default_value: def_, user_viewable: true, user_editable: true, secret: secret, rules: rules};
{
  name: "Meitou (Kenshi)",
  description: "Dedicated server of Meitou, the open-source Kenshi engine (github.com/VlcekM/MeitouClient). Needs a Kenshi install mounted read-write (mount \"Kenshi install\"): Workshop mods are updated in it with SteamCMD at each start. Clients join with Meitou over UDP on the server port, with the same mods.",
  author: "clem@xyz.bzh",
  config: {
    files: {},
    startup: {done: ["hub       listening on"], strip_ansi: false},
    stop: {type: "command", value: "stop"}
  },
  scripts: {installation: {container: "ghcr.io/ptero-eggs/installers:ubuntu", entrypoint: "bash", content: $script}},
  startup_commands: {Default: "bash ./start.sh"},
  force_outgoing_ip: false,
  separate_port: false,
  features: [],
  docker_images: {"SteamCMD (Debian)": "ghcr.io/ptero-eggs/steamcmd:debian"},
  file_denylist: [],
  variables: [
    var("Version"; "VERSION"; "latest"; "Meitou release to install, e.g. 0.39.0, or latest (newest stable). Reinstall to apply."; ["required", "string", "max:20"]; false),
    var("Player mode"; "PLAYER_MODE"; "clans"; "clans: each player has a faction of their own. coop: everyone plays the same faction."; ["required", "string", "in:clans,coop"]; false),
    var("Max players"; "MAX_PLAYERS"; "8"; "Players seated at once (0 = no limit)."; ["required", "integer", "between:0,200"]; false),
    var("Pause when empty"; "PAUSE_WHEN_EMPTY"; "1"; "1: the clock stops while nobody is connected."; ["required", "string", "in:0,1"]; false),
    var("Message of the day"; "MOTD"; ""; "Shown to each joining player (empty = none)."; ["nullable", "string", "max:200"]; false),
    var("Navmesh pre-bake"; "NAV_PREBAKE"; "towns"; "none (least memory), towns (default), all (most memory)."; ["required", "string", "in:none,towns,all"]; false),
    var("Kenshi path"; "KENSHI_PATH"; "/kenshi/steamapps/common/Kenshi"; "Kenshi install inside the container (folder holding data/gamedata.base). Workshop mods are read from steamapps/workshop/content/233860 next to it."; ["required", "string", "max:200"]; false),
    var("Web admin port"; "ADMIN_PORT"; "27080"; "Port of the Meitou web administration inside the container, used by the panel extension through a Wings tunnel: no allocation needed (0 = off). New password at each start in data/.meitou/admin.secret."; ["required", "integer", "between:0,65535"]; false),
    var("Workshop mod updates"; "MODS_AUTO_UPDATE"; "1"; "1: at each start, enabled Workshop mods newer on Steam are downloaded with SteamCMD (players need the same versions to join). 0: never."; ["required", "string", "in:0,1"]; false),
    var("Log size cap (MiB)"; "LOG_CAP_MB"; "0"; "Each server log is trimmed past this size. 0 keeps the Meitou default (200 MiB)."; ["required", "integer", "between:0,10000"]; false),
    var("Extra arguments"; "EXTRA_ARGS"; ""; "Added to the server command line, e.g. --freeze-offline --boss-leash 0 --allow-non-latin-names."; ["nullable", "string", "max:500"]; false)
  ]
}' > meitou-kenshi.egg.json
echo "wrote meitou-kenshi.egg.json"
