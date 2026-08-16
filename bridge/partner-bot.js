/**
 * Headless partner for testing the Godot client - plays test1's seat so a
 * full game can be run WITHOUT opening a browser.
 *
 * Why this exists: until now, testing a live game meant a human sitting in a
 * browser tab as test1, clicking through setup prompts and then passing every
 * turn just so Godot (test0) could take its turn back. That made the single
 * most valuable test - "does a real match actually work end to end" - the most
 * annoying one to run, so it got run rarely. This does that side automatically.
 *
 * What it deliberately is NOT: an AI. It never plays cards, never attacks, and
 * makes no strategic choice at all. It answers whatever prompt it is given
 * with the simplest legal answer and hands the turn straight back, which is
 * exactly what you want when the thing under test is the OTHER player's client.
 *
 * HOW TO RUN (three terminals, no browser):
 *   1. cd godot-client/bridge && node bridge.js
 *   2. godot --path ~/dev/keyforge/godot-client scenes/LiveGame.tscn
 *   3. cd godot-client/bridge && node partner-bot.js
 *
 * Start it any time after Godot says "deck selected - join as test1"; it polls
 * the lobby until it finds a joinable game, so ordering between 2 and 3 does
 * not matter.
 *
 * Env: LOBBY_URL, BOT_USERNAME, BOT_PASSWORD, HOST_USERNAME.
 */

const { io } = require('socket.io-client');
const jsondiffpatch = require('jsondiffpatch');

const LOBBY_URL = process.env.LOBBY_URL || 'http://localhost:4000';
const USERNAME = process.env.BOT_USERNAME || 'test1';
const PASSWORD = process.env.BOT_PASSWORD || 'password';
// Whose game to join. Godot's LiveGame.gd creates the game as test0.
const HOST = process.env.HOST_USERNAME || 'test0';

// The game node sends a COMPLETE state only on the first send of a connection;
// everything after is a jsondiffpatch diff (sendGameState, gameserver.js:300).
// The bot has to reassemble those the same way bridge.js does - and with the
// same objectHash, or array diffing matches cards up by position instead of by
// uuid, which breaks the moment a card moves between piles.
const patcher = jsondiffpatch.create({
    objectHash: (obj, index) => obj.uuid || obj.name || obj.id || obj._id || '$$index:' + index
});

const log = (...a) => console.log('[partner]', ...a);

async function main() {
    const token = await login();
    log(`logged in as ${USERNAME}`);
    const deckId = await firstDeckId(token);
    log(`using deck id ${deckId}`);

    const lobby = io(LOBBY_URL, { forceNew: true });
    let joinedGameId = null;
    // Last game list the lobby sent, so the join check can be re-run after
    // authentication rather than depending on another broadcast arriving.
    let lastGames = [];
    let deckSelected = false;
    let game = null;

    // Nothing may be sent to the lobby until authentication has actually been
    // processed. Every lobby handler starts from `socket.user` (onJoinGame
    // reads socket.user.username straight away, lobby.js:558), and until the
    // token has been verified that is undefined - so an early `joingame` is
    // dropped on the floor with no error of any kind, and the bot sits there
    // looking like it joined. LiveGame.gd waits a beat after authenticate for
    // exactly this reason.
    let authenticated = false;
    lobby.on('connect', () => {
        log('lobby connected, authenticating');
        lobby.emit('authenticate', token);
        setTimeout(() => {
            authenticated = true;
            // The lobby sends its full `games` list immediately on connect -
            // i.e. BEFORE this point - and then only broadcasts again when
            // something changes. So by the time we are allowed to act, the
            // one event that would have told us about the game has already
            // been and gone. Re-running the join check against the cached
            // list is what closes that gap; waiting for another broadcast
            // meant the bot sat idle forever against an already-created game.
            maybeJoin(lastGames);
        }, 1500);
    });

    // Joining can still be lost (a race with the host's own setup, a game not
    // yet broadcast), and there is no failure reply to react to - so retry
    // until the lobby confirms us with a gamestate.
    setInterval(() => {
        if (!authenticated || deckSelected || !joinedGameId) {
            return;
        }
        log(`still not confirmed in ${joinedGameId}, retrying joingame`);
        lobby.emit('joingame', joinedGameId, '');
    }, 3000);

    lobby.onAny((event, ...args) => {
        // The lobby announces games through several events with slightly
        // different shapes; normalising them here keeps the join logic to one
        // place. `games` is the full list sent on connect, `newgame` and
        // `updategame` are the incremental broadcasts.
        if (['games', 'newgame', 'updategame'].includes(event)) {
            const payload = args[0];
            const list = Array.isArray(payload) ? payload : [payload];
            lastGames = list.flat().filter(Boolean);
            maybeJoin(lastGames);
        }
        // The lobby's OWN gamestate (sendGameState, lobby.js:296) is the only
        // event that confirms we are actually in the game - it is addressed to
        // one player and carries the real player list. Selecting a deck off
        // the broadcast list instead raced the server: `joingame` is answered
        // with a gamestate, not an updategame, so a `selectdeck` fired from a
        // broadcast could arrive before the server had added us, and
        // game.selectDeck() then silently did nothing for a player it did not
        // have. NOTE this lobby `gamestate` is a completely different thing
        // from the game node's board `gamestate` handled further down.
        if (event === 'gamestate') {
            maybeSelectDeck(args[0]);
        }
        if (event === 'handoff') {
            connectToGameNode(args[0]);
        }
    });

    function maybeJoin(games) {
        if (joinedGameId || !authenticated) {
            return;
        }
        const target = games.find((g) => g && g.owner === HOST && !g.started);
        if (!target) {
            return;
        }
        joinedGameId = target.id;
        log(`joining game ${joinedGameId}`);
        lobby.emit('joingame', joinedGameId, '');
    }

    function maybeSelectDeck(summary) {
        if (deckSelected || !summary || !summary.players) {
            return;
        }
        if (!summary.players[USERNAME]) {
            return;
        }
        joinedGameId = summary.id;
        deckSelected = true;
        log(`in game ${joinedGameId}, selecting deck`);
        lobby.emit('selectdeck', joinedGameId, deckId, false);
    }

    function connectToGameNode(handoff) {
        if (!handoff) {
            return;
        }
        // Same URL assembly as bridge.js - the node may be on a different
        // host/port from the lobby, and its socket.io path is namespaced by
        // the node's name.
        const hostname = LOBBY_URL.replace(/^https?:\/\//, '').replace(/:\d+$/, '');
        let url =
            handoff.address && handoff.address !== 'undefined'
                ? `http://${handoff.address}`
                : `http://${hostname}`;
        if (handoff.port && ![80, 443].includes(handoff.port)) {
            url += `:${handoff.port}`;
        }
        log(`handoff -> game node ${url} (${handoff.name})`);

        game = io(url, {
            path: `/${handoff.name}/socket.io`,
            auth: { token: handoff.authToken },
            // Both players hand off to the identical node URL; without this
            // socket.io-client would reuse the other player's authenticated
            // connection. Same bug bridge.js hit in Step 8.
            forceNew: true
        });

        let root = null;
        let lastAnswered = '';

        game.on('connect', () => log('game node connected - playing test1'));
        game.onAny((event, ...args) => {
            if (event === 'cleargamestate') {
                root = null;
                return;
            }
            if (event !== 'gamestate') {
                return;
            }
            root = root ? patcher.patch(jsondiffpatch.clone(root), args[0]) : args[0];
            lastAnswered = respond(root, lastAnswered);
        });
    }

    /**
     * Answers whatever prompt test1 currently has, and returns the signature
     * of what it answered so the same prompt is not answered twice.
     *
     * The re-answer guard matters more than it looks: several gamestates can
     * arrive for one prompt (the server re-sends after its own internal
     * steps), and clicking the same button twice can advance the game a step
     * further than intended - which looks exactly like a bug in the client
     * under test.
     */
    function respond(state, lastAnswered) {
        const me = state?.players?.[USERNAME];
        if (!me || !Array.isArray(me.buttons) || me.buttons.length === 0) {
            return lastAnswered;
        }

        const title = typeof me.menuTitle === 'string' ? me.menuTitle : me.menuTitle?.text || '';
        const signature = `${me.promptTitle}|${title}|${me.buttons.map((b) => b.text).join(',')}`;
        if (signature === lastAnswered) {
            return lastAnswered;
        }

        // Prefer to hand the turn straight back. Anything that ends our turn
        // beats any other choice, because the point of this bot is to keep
        // giving the Godot client its turn, not to play well.
        const button =
            me.buttons.find((b) => /^(end turn|done|pass)$/i.test(String(b.text || ''))) ||
            me.buttons[0];

        log(`prompt "${me.promptTitle || title}" -> "${button.text}"`);
        // Identical shape to a real click: onGameMessage calls
        // game[command](username, ...args), and uiprompt.js defaults the
        // command to menuButton (gameserver.js:618, uiprompt.js:42).
        game.emit('game', button.command || 'menuButton', button.arg, button.uuid, button.method);
        return signature;
    }
}

async function login() {
    const res = await fetch(`${LOBBY_URL}/api/account/login`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ username: USERNAME, password: PASSWORD })
    });
    const body = await res.json();
    if (!body.token) {
        throw new Error(`login failed: ${JSON.stringify(body)}`);
    }
    return body.token;
}

async function firstDeckId(token) {
    const res = await fetch(`${LOBBY_URL}/api/decks?page=1&pageSize=10`, {
        headers: { Authorization: `Bearer ${token}` }
    });
    const body = await res.json();
    if (!body.decks || body.decks.length === 0) {
        throw new Error(`no decks found for ${USERNAME}`);
    }
    return body.decks[0].id;
}

main().catch((err) => {
    console.error('[partner] fatal:', err);
    process.exit(1);
});
