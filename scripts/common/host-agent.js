// Runs on a game machine whose master is on another machine. The master cannot
// start programs here, so this keeps one connection open to it (TLS, with this
// machine's key) and starts the rrolf server the master asks for. Nothing is
// opened on this machine.
//
// Settings (.env in the folder it runs in): MASTER_ADDR, MASTER_PORT,
// MASTER_CA, MASTER_TLS_NAME, SERVER_SECRET (a write key), RESTART_ONE (path of
// restart-one.sh), WS_MODULE (the folder of the "ws" package).

"use strict";

const fs = require("fs");
const { execFile } = require("child_process");

try {
    for (const line of fs.readFileSync(".env", "utf8").split("\n")) {
        const i = line.indexOf("=");
        if (i <= 0 || line.startsWith("#")) continue;
        const key = line.slice(0, i).trim();
        if (process.env[key] === undefined) process.env[key] = line.slice(i + 1).trim().replace(/^"|"$/g, "");
    }
} catch (e) {}

const WebSocket = require(process.env.WS_MODULE || "ws");

// only these are ever started, whatever is asked
const SERVERS = new Set(["rrolf-hc", "rrolf-pvp", "rrolf-garden", "rrolf-minigames"]);
const running = new Set();
let wait = 1000;

function connect() {
    const ws = new WebSocket(`wss://${process.env.MASTER_ADDR}:${process.env.MASTER_PORT || 443}/ws`, "g", {
        headers: { "x-server-secret": process.env.SERVER_SECRET },
        // (a master with a certificate of its own: its authority and name. At api-game.<domain> neither)
        ca: process.env.MASTER_CA ? fs.readFileSync(process.env.MASTER_CA) : undefined,
        servername: process.env.MASTER_TLS_NAME || process.env.MASTER_ADDR,
        maxPayload: 1024 * 1024,
        handshakeTimeout: 10000,
    });
    // the master pings every 30 s: silence for longer means the connection is gone
    let alive;
    const heard = () => {
        clearTimeout(alive);
        alive = setTimeout(() => ws.terminate(), 100000);
    };
    ws.on("open", () => {
        console.log("connected to the master");
        wait = 1000;
        heard();
        ws.send(Buffer.from([102]));
    });
    ws.on("ping", heard);
    ws.on("message", (data) => {
        heard();
        // 45 (success), opcode 6, name\0
        if (data.length < 3 || data[0] !== 45 || data[1] !== 6) return;
        const name = data.toString("latin1", 2).split("\0")[0];
        if (!SERVERS.has(name) || running.has(name)) return;
        running.add(name);
        console.log("starting " + name);
        execFile(process.env.RESTART_ONE, [name], { timeout: 60000 }, (err, stdout, stderr) => {
            running.delete(name);
            if (err) console.log(`starting ${name} failed: ${(stderr || err.message).trim().split("\n").pop()}`);
        });
    });
    ws.on("error", (e) => console.log("master: " + e.message));
    ws.on("close", () => {
        clearTimeout(alive);
        setTimeout(connect, wait);
        wait = Math.min(wait * 2, 30000);
    });
}

connect();
for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => process.exit(0));
