import { createServer } from "node:https";
import { randomUUID, timingSafeEqual } from "node:crypto";
import { argon2id, hash, verify } from "argon2";
import { WebSocket, WebSocketServer } from "ws";
import { db, call, query, scene, secret } from "./db.ts";
import { checkConsist, incoming, login, type Message, type Player, type Pose } from "./messages.ts";

type Driver = {
    socket: WebSocket; user: string; epoch: string; role: string;
    player?: Player; received?: number;
};
type Train = { trainId: string; ownerUserId: string; spawnId: string; count: number;
    live?: Pose; epoch: string; seq: string; received: number };
const [room] = await query("SELECT room_id FROM rooms WHERE route_id=? AND status='open'", [scene]);
if (!room) throw Error("Run npm run seed before starting the CRN service");
const roomId = String(room.room_id);
const invite = Buffer.from(secret("invite").toString("utf8").trim());
if (invite.length < 20) throw Error("Invalid invitation configuration");
const drivers = new Map<string, Driver>();
const trains = new Map<string, Train>();
const port = Number(process.env.CRN_PORT ?? 28443);
const server = createServer({ pfx: secret("dev.pfx"), passphrase: "", minVersion: "TLSv1.2" }, (request, response) => {
    response.writeHead(request.url === "/health" ? 200 : 404, { "content-type": "application/json" });
    response.end(request.url === "/health" ? JSON.stringify({ protocol: 1, scene, connections: drivers.size }) : "{}");
});
const sockets = new WebSocketServer({ server, path: "/crn", maxPayload: 32768, perMessageDeflate: false });
const attempts = new Map<string, { since: number; count: number }>();
let hashing = 0;
let queue = Promise.resolve();
function serialize(action: () => Promise<void>) {
    const running = queue.then(action);
    queue = running.catch(() => {});
    return running;
}
function send(socket: WebSocket, message: object, transient = false) {
    if (socket.readyState !== WebSocket.OPEN) return;
    if (socket.bufferedAmount > 1024 * 1024) { socket.terminate(); return; }
    if (transient && socket.bufferedAmount > 128 * 1024) return;
    socket.send(JSON.stringify({ v: 1, roomId, ...message }));
}
function broadcast(message: object, except?: Driver, transient = false) {
    for (const peer of drivers.values()) if (peer !== except) send(peer.socket, message, transient);
}

async function authenticate(data: unknown, ip: string) {
    const record = attempts.get(ip);
    if (!record || Date.now() - record.since > 60000) attempts.set(ip, { since: Date.now(), count: 1 });
    else if (++record.count > 20) throw Error("RATE_LIMIT");
    if (hashing >= 3) throw Error("BUSY");
    const parsed = login.safeParse(data);
    if (!parsed.success || parsed.data.routeId !== scene) throw Error("CLIENT_OR_SCENE_MISMATCH");
    const auth = parsed.data;
    hashing++;
    try {
        if (auth.type === "auth.register") {
            const supplied = Buffer.from(auth.invite ?? "");
            if (supplied.length !== invite.length || !timingSafeEqual(invite, supplied)) throw Error("INVALID_INVITE");
            const phc = await hash(auth.password, { type: argon2id, memoryCost: 65536, timeCost: 3, parallelism: 1 });
            const connection = await db.getConnection();
            try {
                await connection.beginTransaction();
                await connection.execute("INSERT INTO users(email,password_hash) VALUES (?,?)", [auth.email, phc]);
                await connection.execute("INSERT INTO room_members(room_id,user_id) VALUES (?,LAST_INSERT_ID())", [roomId]);
                await connection.commit();
            } catch (error) {
                await connection.rollback();
                throw error;
            } finally { connection.release(); }
        }
        const [row] = await query("SELECT user_id,password_hash FROM users WHERE email=? AND disabled_at IS NULL", [auth.email]);
        if (!row || !(await verify(row.password_hash, auth.password))) throw Error("AUTH_FAILED");
        return String(row.user_id);
    } finally { hashing--; }
}

async function snapshot(driver: Driver) {
    const [metadata, devices, active] = await call("read_room_snapshot", roomId);
    const header = metadata![0]!;
    const list = active!.map(row => {
        const train = trains.get(row.owner_user_id);
        const latest = train?.trainId === row.train_id ? train : undefined;
        return { trainId: row.train_id, ownerUserId: row.owner_user_id, seatCarIndex: row.seat_car_index,
            formation: row.formation, claimedSeq: row.claimed_seq, poseEpoch: latest?.epoch ?? row.pose_epoch,
            poseSeq: latest?.seq ?? row.pose_seq, poseAt: latest?.live ? new Date(latest.received) : row.pose_at,
            poses: latest?.live?.poses ?? row.poses, speedMps: latest?.live?.speedMps ?? row.speed_mps,
            ...(driver.user === row.owner_user_id ? { spawnId: latest?.spawnId } : {}) };
    });
    send(driver.socket, { type: "room.snapshot", baseSeq: header.room_seq, routeId: scene, routeRevision: 1,
        vehicleCatalogRevision: 1, users: [...drivers.keys()], trains: list,
        devices: devices!.map(row => ({ kind: row.device_kind, deviceId: row.device_id, value: row.value_code, changedSeq: row.changed_seq })) });
    for (const peer of drivers.values()) if (peer !== driver && peer.player) {
        send(driver.socket, { ...peer.player, userId: peer.user, epoch: peer.epoch });
    }
}

async function notify(seq: string) {
    const [event] = await query("SELECT event_type,payload FROM room_events WHERE room_id=? AND room_seq=?", [roomId,seq]);
    broadcast({ type: "room.event", roomSeq: seq, eventType: event!.event_type, payload: event!.payload });
}

async function release(user: string, epoch: string, request: string, trainId: string, reason: string) {
    const result = (await call("release_train", roomId, user, epoch, request, trainId, reason))[0]![0]!;
    if (!Number(result.replayed)) {
        trains.delete(user);
        const driver = drivers.get(user);
        if (driver?.player?.cabTrainId === trainId) delete driver.player;
        await notify(result.room_seq);
    }
    return result;
}

async function processMessage(driver: Driver, message: Message) {
    const { user, epoch, role, socket } = driver;
    if (drivers.get(user) !== driver) return;
    if (message.type === "room.resync") return snapshot(driver);
    if (message.type === "room.catchup") {
        const [header, events] = await call("read_room_events", roomId, message.afterSeq);
        for (const row of events!) send(socket, { type: "room.event", roomSeq: row.room_seq, eventType: row.event_type, payload: row.payload });
        send(socket, { type: "room.watermark", throughSeq: header![0]!.through_seq });
        return;
    }
    if (role !== (message.type === "device.set" ? "dispatcher" : "driver")) throw Error("NOT_AUTHORIZED");
    const train = trains.get(user);
    if (message.type === "player.frame") {
        if (driver.player && BigInt(message.frameSeq) <= BigInt(driver.player.frameSeq)) return;
        if (message.activity === "driving" ? !train || train.trainId !== message.cabTrainId : !!message.cabTrainId) throw Error("BAD_CAB");
        driver.player = message;
        driver.received = Date.now();
        broadcast({ ...message, userId: user, epoch }, driver, true);
        return;
    }
    if (message.type === "train.frame") {
        if (train?.trainId !== message.trainId || !checkConsist(message, train.count)) throw Error("BAD_TRAIN");
        if (train.epoch === epoch && BigInt(message.poseSeq) <= BigInt(train.seq)) return;
        train.live = message;
        train.epoch = epoch;
        train.seq = message.poseSeq;
        train.received = Date.now();
        broadcast({ ...message, ownerUserId: user, poseEpoch: epoch, poseAt: new Date(train.received) }, driver, true);
        return;
    }
    const identity = [roomId, user, epoch, message.requestId];
    let result;
    if (message.type === "train.claim") {
        const count = message.formation.length;
        if (!checkConsist(message, count)) throw Error("BAD_FORMATION");
        result = (await call("claim_train", ...identity, message.spawnId, message.seatCarIndex, JSON.stringify(message.formation),
            message.poseSeq, JSON.stringify(message.poses), message.speedMps))[0]![0]!;
        if (!Number(result.replayed)) {
            trains.set(user, { trainId: result.train_id, spawnId: message.spawnId, ownerUserId: user, count, epoch,
                seq: message.poseSeq, received: Date.now() });
            await notify(result.room_seq);
        }
    } else if (message.type === "train.release") {
        result = await release(user,epoch,message.requestId,message.trainId,message.reason);
    } else {
        result = (await call("set_room_device", ...identity, message.kind, message.deviceId, message.expectedSeq, message.value))[0]![0]!;
        if (!Number(result.replayed)) await notify(result.room_seq);
    }
    send(socket, { type: "command.result", requestId: message.requestId, ok: true, roomSeq: result.room_seq,
        replayed: !!Number(result.replayed), trainId: result.train_id });
}

function expire(user: string, epoch: string) {
    const train = trains.get(user);
    if (!train) return;
    setTimeout(() => {
        serialize(async () => {
            if (drivers.has(user) || trains.get(user) !== train) return;
            await release(user, epoch, randomUUID(), train.trainId, "timeout");
        }).catch(() => console.error("CRN expiry failed"));
    }, 30000).unref();
}

const publicCodes = new Set(["RATE_LIMIT","BUSY","CLIENT_OR_SCENE_MISMATCH","INVALID_INVITE","AUTH_FAILED","NOT_AUTHORIZED",
    "BAD_CAB","BAD_TRAIN","BAD_FORMATION","STALE_DEVICE","DEVICE_NOT_FOUND","REQUEST_ID_REUSED","SNAPSHOT_REQUIRED",
    "TRAIN_ALREADY_OWNED","SPAWN_ALREADY_USED","TRAIN_NOT_OWNED","BAD_MESSAGE"]);
function errorCode(error: unknown) {
    if (error instanceof Error && publicCodes.has(error.message)) return error.message;
    const code = (error as { code?: string })?.code;
    if (code === "ER_DUP_ENTRY") return "ALREADY_REGISTERED";
    if (code === "ER_NO_REFERENCED_ROW_2") return "VALUE_NOT_ALLOWED";
    console.error("CRN request failed", code ?? "internal error");
    return "SERVER_ERROR";
}

sockets.on("connection", (socket, request) => {
    let driver: Driver | undefined, authenticating = false, pending = 0, budget = 60;
    let lastPong = Date.now();
    const heartbeat = setInterval(() => {
        budget = 140;
        if (Date.now() - lastPong > 15000 || (!driver && Date.now() - started > 15000)) socket.terminate();
        else socket.ping();
    }, 5000);
    const started = Date.now();
    socket.on("pong", () => { lastPong = Date.now(); });
    socket.on("error", () => socket.terminate());
    socket.on("close", () => {
        clearInterval(heartbeat);
        const old = driver;
        if (!old) return;
        void serialize(async () => {
            if (drivers.get(old.user) !== old) return;
            drivers.delete(old.user);
            broadcast({ type: "player.left", userId: old.user });
            expire(old.user, old.epoch);
        });
    });
    socket.on("message", async (bytes, binary) => {
        if (binary || --budget < 0 || pending >= 16 || authenticating) return socket.close(1008);
        let requestId: string | undefined;
        pending++;
        try {
            let raw;
            try { raw = JSON.parse(bytes.toString()); } catch { throw Error("BAD_MESSAGE"); }
            if (!driver) {
                authenticating = true;
                const user = await authenticate(raw, request.socket.remoteAddress ?? "unknown");
                await serialize(async () => {
                    if (socket.readyState !== WebSocket.OPEN) return;
                    const result = (await call("join_room", roomId, user, scene, 1, 1))[0]![0]!;
                    drivers.get(user)?.socket.close(4001, "replaced");
                    driver = { user, epoch: String(result.session_epoch), role: result.member_role, socket };
                    drivers.set(user, driver);
                    send(socket, { type: "room.joined", userId: user, role: driver.role, epoch: driver.epoch });
                    await snapshot(driver);
                    broadcast({ type: "player.joined", userId: user }, driver);
                });
                return;
            }
                    if (raw?.v !== 1 || raw.roomId !== roomId) throw Error("BAD_MESSAGE");
            delete raw.v;
            delete raw.roomId;
            const parsed = incoming.safeParse(raw);
            if (!parsed.success) throw Error("BAD_MESSAGE");
            if ("requestId" in parsed.data) requestId = parsed.data.requestId;
            const peer = driver;
            await serialize(() => processMessage(peer, parsed.data));
        } catch (error) {
            send(socket, { type: "command.result", ok: false, requestId, code: errorCode(error) });
            if (!driver || authenticating) socket.close(1008);
        } finally {
            pending--;
            authenticating = false;
        }
    });
});

for (const row of await query(`SELECT train_id,owner_user_id,spawn_id,pose_epoch,pose_seq,session_epoch,JSON_LENGTH(formation) cars
    FROM trains JOIN room_members ON room_members.room_id=trains.room_id AND user_id=owner_user_id
    WHERE trains.room_id=? AND released_at IS NULL`, [roomId])) {
    trains.set(row.owner_user_id, { trainId: row.train_id, ownerUserId: row.owner_user_id, spawnId: row.spawn_id,
        epoch: row.pose_epoch, seq: row.pose_seq, count: Number(row.cars), received: 0 });
    expire(row.owner_user_id, row.session_epoch);
}
setInterval(() => {
    const now = Date.now();
    for (const [ip, record] of attempts) if (now - record.since > 60000) attempts.delete(ip);
    const samples = [...drivers.values()].filter(driver => driver.player && now - driver.received! < 5000).map(driver => {
        const train = trains.get(driver.user);
        return { ...driver.player, userId: driver.user, epoch: driver.epoch,
            train: train?.epoch === driver.epoch && now - train.received < 5000 ? train.live : undefined };
    });
    if (samples.length) call("save_position_batch", roomId, new Date(now), JSON.stringify(samples))
        .catch(error => console.error("CRN checkpoint failed", errorCode(error)));
}, 5000).unref();
server.listen(port, process.env.CRN_HOST ?? "127.0.0.1", () => console.log(`CRN ready: WSS /crn port=${port} room=${roomId}`));