# egg-meitou-kenshi

Calagopus egg for the dedicated server of [Meitou](https://github.com/VlcekM/MeitouClient), the open-source
reimplementation of Kenshi. Players join with the Meitou client over UDP on the server's port and need the
same mods as the server.

## Files

| File | Role |
|---|---|
| `install.sh` | Installation script: downloads the Meitou Linux build (newest stable or `VERSION`), [gorcon/rcon-cli](https://github.com/gorcon/rcon-cli) and writes `start.sh`. Never touches `data/`. |
| `start.sh` | Startup wrapper, embedded into `install.sh` at build time. |
| `build-egg.sh` | Builds `meitou-kenshi.egg.json` (Calagopus export format) from the two scripts. |
| `meitou-kenshi.egg.json` | The egg to import. Rebuilt and checked by CI; commit it after `sh build-egg.sh`. |

## Why a wrapper

The Meitou server has no console input and quits **without saving** on SIGTERM/SIGINT; only RCON `stop` or the
web console save first. `start.sh`:

- starts the server in its own session (`setsid`) so `tini -g` in the yolk does not kill it directly;
- opens RCON on `127.0.0.1:27999` with a password made at each start;
- forwards every line typed in the Calagopus console to RCON (`help`, `players`, `say hello`, `save`, `kick ...`);
- on the egg's stop command (`stop`) or a signal, sends RCON `stop` (save, then exit) and waits up to `STOP_WAIT`
  (120 s) before falling back to SIGTERM.

The server autosaves every 10 minutes of unpaused play as well.

## Requirements on the node

- A Kenshi install (Steam or GOG, Windows build) with `data/gamedata.base`, mounted **read-write** into the
  container (SteamCMD updates the Workshop mods in it), owned by the Wings container user (uid 988).
  Homelab layout: `/mnt/storage/gameservers/kenshi/steamapps/common/Kenshi` (+ `steamapps/workshop/content/233860`
  for Workshop mods), Calagopus mount **Kenshi install** `/mnt/storage/gameservers/kenshi` → `/kenshi`, listed in
  Wings' `allowed_mounts`.
- Memory: about 2 GB with `NAV_PREBAKE=none`, 4.6 GB resident with `towns` (upstream measurement). Give the
  server 8 GB; the navmesh budget follows the container limit.
- Port: the primary allocation, UDP. The web administration (`ADMIN_PORT`, default 27080) needs no
  allocation: the panel extension `calagopus/calagopus-meitou` reaches it through a Wings tunnel. Its
  password is new at each start and written to `data/.meitou/admin.secret`.
- Mods: each server has its own load order in `data/mods.cfg` (seeded from the install's `data/mods.cfg`,
  passed as `MEITOU_MODS_CFG`); the installed mods are listed in `data/.meitou/mods.tsv` at each start.
- Workshop updates (`MODS_AUTO_UPDATE=1`): at each start the enabled Workshop mods, plus the ids queued in
  `data/.meitou/workshop-add.txt`, are compared with Steam (`GetPublishedFileDetails`, keyless) and the newer
  or missing ones downloaded with SteamCMD (anonymous login, `force_install_dir` = the Steam root above
  `KENSHI_PATH`). Queued mods join the end of the load order. State: `data/.meitou/workshop.tsv` (installed
  `time_updated` per item; items seen for the first time are recorded as current), history in
  `data/.meitou/mods-history.tsv`, last SteamCMD output in `data/.meitou/workshop.log`. The extension
  restarts an empty server when updates are waiting.
- Saves: without `--new-game`, `--load` or `--continue` in `EXTRA_ARGS`, a start runs what the extension asked in
  `data/.meitou/start-save` (one line: a save folder of `data/save`, loaded with `--load`, or `@new` for a new world),
  once: the file is deleted. Otherwise it continues the newest save, or starts a new world when there is none. The mod
  inventory also lists each mod's code mod id (`meitou.json`) and whether it has Lua scripts, for the extension's mod
  settings (kept by the server in `data/meitou.user.json`, `modSettings`).
- Runtime image `ghcr.io/ptero-eggs/steamcmd:debian` (32-bit libraries for SteamCMD); SteamCMD and `jq` are
  installed into the server volume by the install script.

## Variables

`VERSION`, `PLAYER_MODE` (`clans`/`coop`), `MAX_PLAYERS`, `PAUSE_WHEN_EMPTY`, `MOTD`, `NAV_PREBAKE`,
`KENSHI_PATH`, `ADMIN_PORT`, `MODS_AUTO_UPDATE`, `EXTRA_ARGS` (e.g. `--freeze-offline --no-offline-raids`).
See the upstream [dedicated server](https://github.com/VlcekM/MeitouClient/blob/master/docs/dedicated-server.md)
and [launch options](https://github.com/VlcekM/MeitouClient/blob/master/docs/launch-options.md) docs.

## Updating the egg

```sh
sh build-egg.sh
# then in Calagopus: Admin > Nests > Games > Meitou (Kenshi) > Update > Import (or re-import the JSON)
```

To update the game itself, set `VERSION` (or keep `latest`) and **Reinstall** the server: saves stay in `data/`.
