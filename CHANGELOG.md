# Changelog

## 0.4.0

New, and nothing changes for a game that doesn't use it:

- `room.map`: a big world that players build together, blocks, tiles or terrain, up to 4 MB. Each player has only the areas
  around them. For games with the setting `map`.

## 0.3.0

A new [license](README.md#license). The code is the same as in 0.2.0.

## 0.2.0

New, and nothing changes for a game that doesn't use it:

- Racing games: `join({"send_times": true})` and `smoothed(player, {"now": true})` draw the others where they are now.
- `room.start_in(ms)` and `room.until_start`: everyone starts at the same moment. `room.time` is the same on every device.
- `room.ping`: the round trip to the game server in milliseconds.
- `room.missed` says what a player missed in a dropout, and a dropped player's place can be kept (setting `holdSeatSeconds`).
- A player who is alone can move to a room farther away (setting `widenAfterSeconds`); the signal `moved` tells the game.

## 0.1.0

The first version: rooms with players, state, events, a host and room codes; reconnecting; smooth movement; a list of
open rooms; waiting in line for a full game; saved data, with codes that move a player to another device; leaderboards. For Godot 4.3 and newer, on desktop, in the
browser and on phones. The README says what was tested where.
