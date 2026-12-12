# Docker status for the Omarchy bar

A bar widget for the [Omarchy](https://omarchy.org) shell that shows your Docker containers.

![Logo only](screenshots/bar-logo.png) ![With status](screenshots/bar-status.png)

- **On the bar:** the Docker logo. Turn on *Show status in bar* and it adds three numbers: running (green line), restarting (amber) and failing (red). Failing means dead, unhealthy, or exited with a non-zero code.
- **Card:** click the logo or press the hotkey to list every container with its state. Click a container, or select it and press Enter, to follow its logs in a terminal.
- **Right click:** opens lazydocker.

## Install

```bash
omarchy plugin add https://github.com/KRQQN/omarchy-docker-status.git --enable
```

## Hotkey

Add this to `~/.config/hypr/bindings.lua` to open the card from the keyboard:

```lua
o.bind("SUPER + ALT + D", "Docker containers", { panel = "krqqn.docker-status" })
```

In the card:

| Key | Action |
| --- | --- |
| `j` / `k` or `↓` / `↑` | Move through containers |
| `Enter` | Follow the selected container's logs |
| `s` | Toggle the status numbers on the bar |
| `Esc` | Close |

## Remove

```bash
omarchy plugin remove krqqn.docker-status
```

If you added the hotkey, delete its line from `~/.config/hypr/bindings.lua`.

## Requirements

- The `docker` CLI, usable by your own user (your user in the `docker` group).
- `lazydocker` for the right click. Omarchy ships it.

## What it runs

- `docker ps -a --last 100` when the card opens and when a container changes. It is stopped if it hasn't finished within 10 seconds.
- `docker events`, filtered to container lifecycle and health changes, only while the bar shows the numbers. With the numbers off, nothing runs in the background.
- `docker logs -f <name>` in a terminal when you open a container's logs. Names are checked against Docker's naming rules and shell-quoted first.

It makes no network requests. Container names and statuses are drawn as plain text.

## Notes

- On a vertical bar (left or right), the numbers stay hidden because they don't fit; hover the logo to read them.
- The green comes from your theme's `green` color and follows theme switches.

## License

MIT, see [LICENSE](LICENSE).
