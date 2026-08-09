# KeyForge Godot Client

An experimental, work-in-progress KeyForge client built in **Godot 4**, talking to
[keyteki](https://github.com/keyteki/keyteki)'s unmodified rules engine as its backend.

The goal is a client with real animations and sound, without reimplementing any game
rules — keyteki stays the single source of truth for what is legal and what happens.

> **Status:** early. The networking layer works end to end (lobby, game-node handoff,
> live game state). On-screen rendering is still being built.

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

**1. Start keyteki** — follow its own setup docs. By default the lobby listens on
`http://localhost:4000`.

**2. Start the bridge:**

```bash
cd bridge
npm install
npm start          # listens on ws://localhost:9700
```

Both addresses can be overridden: `BRIDGE_PORT=9700 LOBBY_URL=http://localhost:4000 npm start`

**3. Open the Godot project** in `godot-client/` and run it.

### Card art

Card images are **not** included in this repository — they are Ghost Galaxy/FFG
property, and keyteki doesn't ship them in git either (they arrive via keyteki's
`npm run fetchdata`).

The `Card` scene reads them from a local keyteki checkout at runtime. Point its
`card_art_dir` property at your own copy:

```
<your-keyteki-checkout>/public/img/cards/
```

## Layout

| path | what it is |
| --- | --- |
| `bridge/` | Node.js Socket.IO ↔ WebSocket bridge |
| `scripts/BridgeClient.gd` | Godot autoload that speaks to the bridge and re-emits events as signals |
| `scripts/card.gd`, `scenes/Card.tscn` | A single card |
| `scripts/board.gd`, `scenes/Board.tscn` | The play area |
| `scenes/Main.tscn` | End-to-end connectivity test scene |

## Licence

Not affiliated with Ghost Galaxy or Fantasy Flight Games. KeyForge and all card
content are the property of their respective owners.
