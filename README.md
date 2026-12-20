# egg-meitou-kenshi

[Calagopus](https://calagopus.com) egg for the dedicated server of [Meitou](https://github.com/VlcekM/MeitouClient),
the open-source Kenshi engine with multiplayer. Tested with Meitou 0.39.

Pairs with the panel extension [calagopus-meitou](https://github.com/Xeriioo/calagopus-meitou) (optional).

## Install

1. Import `meitou-kenshi.egg.json` in Calagopus (Admin → Nests → Import egg).
2. Create a mount pointing at a Kenshi install (Steam or GOG, Windows build) and attach it to the server
   as `/kenshi`. It must be writable by the container user: SteamCMD updates Workshop mods in it.
3. Create the server with one UDP allocation and about 8 GB of memory, then install it.

Players connect with the Meitou client and need the same mods as the server.

## What the egg does

- Downloads the Meitou Linux build (`latest` or the `VERSION` you set) and
  [rcon-cli](https://github.com/gorcon/rcon-cli). Reinstalling keeps `data/` (saves, settings, mods).
- Forwards the Calagopus console to RCON: `help`, `players`, `say hello`, `save`, `warn`, `kick`…
- Stops cleanly. Meitou quits without saving on a signal, so the stop command and SIGTERM go through
  RCON `stop` (save, then exit), with a 120 s fallback.
- Keeps a per-server mod load order in `data/mods.cfg`, seeded from the Kenshi install.
- Updates enabled Workshop mods with SteamCMD at each start (`MODS_AUTO_UPDATE`).
- Opens the Meitou web admin inside the container only, with a new password at each start in
  `data/.meitou/admin.secret`. The panel extension reaches it through Wings; no port to publish.

## Variables

| Variable | Default | |
|---|---|---|
| `VERSION` | `latest` | Meitou release, e.g. `0.39.0`. Reinstall to apply. |
| `PLAYER_MODE` | `clans` | `clans` or `coop`. |
| `MAX_PLAYERS` | `8` | `0` for no limit. |
| `PAUSE_WHEN_EMPTY` | `1` | Stop the clock when nobody is online. |
| `MOTD` | | Message shown on join. |
| `NAV_PREBAKE` | `towns` | `none` uses the least memory, `all` the most. |
| `KENSHI_PATH` | `/kenshi/steamapps/common/Kenshi` | Folder holding `data/gamedata.base`. |
| `ADMIN_PORT` | `27080` | Web admin port inside the container, `0` to turn it off. |
| `MODS_AUTO_UPDATE` | `1` | Update Workshop mods at start. |
| `LOG_CAP_MB` | `0` | Log size cap, `0` keeps the Meitou default (200 MiB). |
| `EXTRA_ARGS` | | Extra server flags, e.g. `--freeze-offline --boss-leash 0`. |

All flags are listed in the upstream
[launch options](https://github.com/VlcekM/MeitouClient/blob/master/docs/launch-options.md).
World settings can also go in `data/meitou.server.json`
([dedicated server docs](https://github.com/VlcekM/MeitouClient/blob/master/docs/dedicated-server.md)).

## Updating Meitou

Meitou releases often change the network protocol: players and server must run the same version.
Keep `VERSION=latest` (or set the new one) and reinstall the server.

## Building

`install.sh` embeds `start.sh`. After editing either, rebuild the egg:

```sh
sh build-egg.sh
```

## License

MIT
