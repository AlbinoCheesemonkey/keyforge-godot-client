/**
 * keyteki <-> Godot bridge.
 *
 * Godot has no reliable Socket.IO client, so this small Node.js program sits
 * in the middle: it speaks Socket.IO on the keyteki side (using the same
 * socket.io-client library the real web client uses) and plain WebSocket +
 * JSON on the Godot side.
 *
 * One Godot WebSocket connection maps to one "session" here, which internally
 * manages up to two Socket.IO connections to keyteki: the lobby connection,
 * and (after a handoff) the game-node connection. keyteki splits these apart
 * because it can run several "game node" processes behind one lobby, so the
 * lobby only does matchmaking/routing and the match itself is simulated on
 * whichever node was assigned. See README.md for the fuller explanation.
 *
 * Wire format between Godot and the bridge (plain JSON text frames):
 *   Godot -> bridge:  { "target": "lobby" | "game", "event": "<name>", "args": [...] }
 *   Bridge -> Godot:  { "source": "lobby" | "game", "event": "<name>", "args": [...] }
 *   Bridge -> Godot:  { "source": "bridge", "event": "connected" | "disconnected" | "error", "args": [...] }
 *
 * The bridge does not interpret keyteki event names or payloads, with two
 * exceptions it must act on itself: "handoff" (opens the game-node
 * connection) and "gamestate" (see below). Everything else is forwarded
 * opaquely in both directions.
 *
 * Why "gamestate" is special: the game-node only sends a *complete* game
 * state once per connection - every send after that is a jsondiffpatch diff
 * against the previous state (see `sendGameState` in keyteki's
 * server/gamenode/gameserver.js). Godot has no jsondiffpatch-compatible
 * differ, so instead of forwarding those diffs opaquely, the bridge applies
 * them itself (using the same jsondiffpatch package and objectHash config
 * keyteki's own server and client use) and forwards Godot an always-complete
 * plain object on every update. This keeps Godot's side simple and correct
 * by construction, rather than porting a differ into GDScript.
 */

const { WebSocketServer } = require('ws');
const { io } = require('socket.io-client');
const jsondiffpatch = require('jsondiffpatch');

// Same objectHash as keyteki's server (gameserver.js) and client
// (socket-middleware.js) use - required so array-diffing matches cards up by
// uuid/name/id instead of by array index, which would break as soon as a
// card moved between piles.
const gameStatePatcher = jsondiffpatch.create({
    objectHash: (obj, index) => {
        return obj.uuid || obj.name || obj.id || obj._id || '$$index:' + index;
    }
});

const BRIDGE_PORT = process.env.BRIDGE_PORT ? Number(process.env.BRIDGE_PORT) : 9700;
const LOBBY_URL = process.env.LOBBY_URL || 'http://localhost:4000';

const wss = new WebSocketServer({ port: BRIDGE_PORT });

console.log(`[bridge] listening for Godot connections on ws://localhost:${BRIDGE_PORT}`);
console.log(`[bridge] will connect to keyteki lobby at ${LOBBY_URL}`);

let _nextSessionId = 1;

wss.on('connection', (godotSocket) => {
    console.log('[bridge] Godot connected');
    new BridgeSession(godotSocket, _nextSessionId++);
});

class BridgeSession {
    constructor(godotSocket, id) {
        this.id = id;
        this.godotSocket = godotSocket;
        this.lobbySocket = null;
        this.gameSocket = null;
        // The accumulated, always-complete game state for the current
        // game-node connection. Reset on every handoff (a new match) and on
        // "cleargamestate" (the match ending). See the file-level comment on
        // why this exists.
        this.gameRootState = null;

        godotSocket.on('message', (raw) => this.onGodotMessage(raw));
        godotSocket.on('close', () => this.onGodotClose());
        godotSocket.on('error', (err) => console.error('[bridge] Godot socket error:', err));
    }

    // ---- Godot -> keyteki -----------------------------------------------

    onGodotMessage(raw) {
        let message;
        try {
            message = JSON.parse(raw.toString());
        } catch {
            this.sendToGodot('bridge', 'error', ['Received non-JSON message']);
            return;
        }

        const { target, event, args = [] } = message;

        if (target === 'lobby') {
            this.ensureLobbyConnection();
            this.lobbySocket.emit(event, ...args);
        } else if (target === 'game') {
            if (!this.gameSocket) {
                this.sendToGodot('bridge', 'error', [
                    'No active game-node connection yet - wait for a handoff first'
                ]);
                return;
            }
            this.gameSocket.emit(event, ...args);
        } else {
            this.sendToGodot('bridge', 'error', [`Unknown target "${target}"`]);
        }
    }

    // ---- Lobby connection --------------------------------------------------

    ensureLobbyConnection() {
        if (this.lobbySocket) {
            return;
        }

        this.lobbySocket = io(LOBBY_URL, {
            reconnection: true,
            reconnectionDelay: 1000,
            reconnectionDelayMax: 5000,
            // Without this, socket.io-client reuses a cached Manager+socket
            // for any other connection to the same URL/path/namespace - which
            // happens constantly here, since every BridgeSession connects to
            // the same lobby URL. Without forceNew, a second Godot session
            // would silently piggyback on the first session's already-open
            // socket (and its auth) instead of getting its own.
            forceNew: true
        });

        this.lobbySocket.onAny((event, ...args) => {
            this.sendToGodot('lobby', event, args);

            // This is the one keyteki event the bridge has to understand, since
            // it is what triggers opening the second (game-node) connection.
            if (event === 'handoff') {
                this.handleHandoff(args[0]);
            }
        });

        this.lobbySocket.on('connect', () => this.sendToGodot('bridge', 'lobby-connected', []));
        this.lobbySocket.on('disconnect', (reason) =>
            this.sendToGodot('bridge', 'lobby-disconnected', [reason])
        );
        this.lobbySocket.on('connect_error', (err) =>
            this.sendToGodot('bridge', 'error', [`Lobby connect error: ${err.message}`])
        );
    }

    // ---- Game-node connection, opened after a handoff -----------------------

    handleHandoff(handoff) {
        if (!handoff) {
            return;
        }

        if (this.gameSocket) {
            this.gameSocket.disconnect();
            this.gameSocket = null;
        }
        this.gameRootState = null;

        const standardPorts = [80, 443];
        const lobbyHostname = LOBBY_URL.replace(/^https?:\/\//, '').replace(/:\d+$/, '');
        let url =
            handoff.address && handoff.address !== 'undefined'
                ? `http://${handoff.address}`
                : `http://${lobbyHostname}`;

        if (handoff.port && !standardPorts.includes(handoff.port)) {
            url += `:${handoff.port}`;
        }

        console.log(`[bridge:${this.id}] handoff received, connecting to game node at ${url} (${handoff.name})`);

        this.gameSocket = io(url, {
            path: `/${handoff.name}/socket.io`,
            reconnection: true,
            reconnectionDelay: 1000,
            reconnectionDelayMax: 5000,
            reconnectionAttempts: 5,
            auth: { token: handoff.authToken },
            // See the comment on the lobby connection above: every player in
            // the same match hands off to the identical node URL/path, so
            // without forceNew the second player's session would silently
            // reuse the first player's already-authenticated connection.
            forceNew: true
        });

        this.gameSocket.onAny((event, ...args) => {
            if (event === 'gamestate') {
                this.handleGameState(args[0]);
                return;
            }
            if (event === 'cleargamestate') {
                this.gameRootState = null;
            }
            this.sendToGodot('game', event, args);
        });

        this.gameSocket.on('connect', () => this.sendToGodot('bridge', 'game-connected', []));
        this.gameSocket.on('disconnect', (reason) =>
            this.sendToGodot('bridge', 'game-disconnected', [reason])
        );
        this.gameSocket.on('connect_error', (err) => {
            console.log(`[bridge:${this.id}] game node connect error: ${err.message}`);
            this.sendToGodot('bridge', 'error', [`Game node connect error: ${err.message}`]);
            // Mirrors the stock client: tell the lobby the handoff failed.
            if (this.lobbySocket) {
                this.lobbySocket.emit('connectfailed');
            }
        });
    }

    // ---- gamestate diff -> always-complete state -----------------------------

    handleGameState(payload) {
        if (this.gameRootState) {
            // patch() mutates its first argument in place, so clone before
            // patching rather than mutating the previous state we already
            // sent to Godot.
            this.gameRootState = gameStatePatcher.patch(jsondiffpatch.clone(this.gameRootState), payload);
        } else {
            // First gamestate on this connection is already complete (mirrors
            // sendGameState in gameserver.js: it only diffs when it has a
            // previous copy for that player).
            this.gameRootState = payload;
        }

        this.sendToGodot('game', 'gamestate', [this.gameRootState]);
    }

    // ---- keyteki -> Godot ----------------------------------------------------

    sendToGodot(source, event, args) {
        if (this.godotSocket.readyState !== this.godotSocket.OPEN) {
            return;
        }
        this.godotSocket.send(JSON.stringify({ source, event, args }));
    }

    // ---- cleanup --------------------------------------------------------

    onGodotClose() {
        console.log('[bridge] Godot disconnected, tearing down keyteki connections');
        this.lobbySocket?.disconnect();
        this.gameSocket?.disconnect();
    }
}
