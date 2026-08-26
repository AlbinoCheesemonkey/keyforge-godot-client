# KeyForge Godot Client

An experimental, work-in-progress KeyForge client built in **Godot 4**, talking to
[keyteki](https://github.com/keyteki/keyteki)'s unmodified rules engine as its backend.

The goal is a client with real animations and sound, without reimplementing any game
rules — keyteki stays the single source of truth for what is legal and what happens.

> **Status:** playable. The networking layer works end to end (lobby, game-node handoff,
> live game state), the board renders a live match, and cards can be clicked and dragged
> to play them. Animation and sound — the actual point of the project — are early.

## How it fits together

keyteki's server speaks [Socket.IO](https://socket.io/), which Godot has no reliable
client for. A small Node.js **bridge** sits in between and translates:

```
Godot  <--- plain WebSocket + JSON --->  bridge  <--- Socket.IO --->  keyteki
```

The bridge is deliberately a dumb pipe. It does not understand KeyForge rules or
keyteki event names, and forwards everything opaquely in both directions. The one
exception is keyteki's `handoff` event, which is an *instruction* ("reconnect over
there with this token") rather than data, and which the bridge has to act on itself.

keyteki uses two separate connections: a **lobby** connection for chat, the game list
and matchmaking, and a second **game-node** connection to whichever server process is
actually simulating your match. The switch between them is the handoff.

### Wire format

```
Godot  -> bridge:  { "target": "lobby" | "game",            "event": "<name>", "args": [...] }
bridge -> Godot:   { "source": "lobby" | "game" | "bridge", "event": "<name>", "args": [...] }
```

The `bridge` source is used for the bridge's own status messages (`lobby-connected`,
`game-connected`, `error`) which don't originate from keyteki.

## Running it

You need a local keyteki instance, Node.js, and Godot 4.

One command, from the parent directory:

```bash
./play.sh          # brings keyteki's containers up, then starts Godot
./play.sh --logs   # stream Godot's full output
./play.sh --down   # stop keyteki's containers
```

Godot does the rest itself: it restarts keyteki's lobby+node to clear stale games, starts
the bridge, and puts a headless bot on the opposing seat, killing whatever it started when
the window closes. Pressing **Play** in the editor does the same thing minus docker.

`L` toggles the game log, `Escape` closes popups.

### Without a server

`scenes/Board.tscn` runs standalone on **F6** against a saved gamestate fixture, which is how
most of the rendering was built. `tools/shots.sh <dir>` renders every fixture to a PNG at once,
so a visual change can be judged across all of them:

```bash
tools/shots.sh /tmp/before
# ...make a change...
tools/shots.sh /tmp/after
```

### Running the bridge by hand

Useful when the bridge itself is what is broken (turn off `autostart_services` on LiveGame):

```bash
cd bridge && npm install && npm start    # listens on ws://localhost:9700
```

Both addresses can be overridden: `BRIDGE_PORT=9700 LOBBY_URL=http://localhost:4000 npm start`

### Art, and where it comes from

Almost no art is committed here. Card faces, house sigils, counter tokens, board
backgrounds and fonts are all Ghost Galaxy/FFG property or keyteki's, and are read from a
local keyteki checkout at runtime — keyteki does the same, shipping no card images in git
(they arrive via its `npm run fetchdata`).

`scripts/paths.gd` is the single place that resolves all of it. It assumes the layout this
project already has:

```
keyforge/
  godot-client/     <- this repo
  keyteki/          <- the rules engine, and nearly all the art
  local-assets/     <- cardbacks and the table surface
```

so nothing needs configuring normally. Point it elsewhere with `KEYTEKI_ROOT` and
`KEYFORGE_LOCAL_ASSETS`, or override a single scene from the Inspector.

## Layout

| path | what it is |
| --- | --- |
| `bridge/bridge.js` | Node.js Socket.IO ↔ WebSocket bridge |
| `bridge/partner-bot.js` | Plays the opposing seat headlessly, so a live test needs no browser |
| `scripts/paths.gd` | Autoload resolving where the un-shipped art lives |
| `scripts/BridgeClient.gd` | Autoload that speaks to the bridge and re-emits events as signals |
| `scripts/LiveGame.gd`, `scenes/LiveGame.tscn` | Main scene: sets up and runs a real match |
| `scripts/board.gd`, `scenes/Board.tscn` | The play area |
| `scripts/board/` | The board split into its parts — table, zones, prompt, overlays, card pool |
| `scripts/card.gd`, `scenes/Card.tscn` | A single card |
| `scripts/my_hand.gd` | Dragging your own hand |
| `tools/shots.sh` | Renders every fixture to a PNG |

## Licence

Not affiliated with Ghost Galaxy or Fantasy Flight Games. KeyForge and all card
content are the property of their respective owners.
