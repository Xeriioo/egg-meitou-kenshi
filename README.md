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

- A Kenshi install (Steam or GOG, Windows build) with `data/gamedata.base`, mounted read-only into the container.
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

## Variables

`VERSION`, `PLAYER_MODE` (`clans`/`coop`), `MAX_PLAYERS`, `PAUSE_WHEN_EMPTY`, `MOTD`, `NAV_PREBAKE`,
`KENSHI_PATH`, `ADMIN_PORT`, `EXTRA_ARGS` (e.g. `--freeze-offline --no-offline-raids`).
See the upstream [dedicated server](https://github.com/VlcekM/MeitouClient/blob/master/docs/dedicated-server.md)
and [launch options](https://github.com/VlcekM/MeitouClient/blob/master/docs/launch-options.md) docs.

## Updating the egg

```sh
sh build-egg.sh
# then in Calagopus: Admin > Nests > Games > Meitou (Kenshi) > Update > Import (or re-import the JSON)
```

To update the game itself, set `VERSION` (or keep `latest`) and **Reinstall** the server: saves stay in `data/`.
