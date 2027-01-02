import { createServer } from "node:https";
import { randomUUID, timingSafeEqual } from "node:crypto";
import { argon2id, hash, verify } from "argon2";
import { WebSocket, WebSocketServer } from "ws";
import { call, db, query, secret } from "./db.ts";
import { catalogRevision, scenes } from "./config.ts";
import { checkConsist, incoming, login, type Message, type Player, type Pose } from "./messages.ts";

type Driver = {
    socket: WebSocket; user: string; epoch: string; role: string; room: Room;
    player?: Player; received?: number;
};
type Train = { trainId: string; ownerUserId: string; spawnId: string; count: number;
    live?: Pose; epoch: string; seq: string; received: number };
type Room = {
    id: string; scene: string; drivers: Map<string, Driver>; trains: Map<string, Train>; queue: Promise<void>;
};
const rooms = new Map<string, Room>();
for (const row of await query(`SELECT room_id,route_id,revision,vehicle_catalog_revision
    FROM rooms JOIN route_versions USING (route_version_id,route_id) WHERE status='open'`)) {
    if (!scenes.has(row.route_id)) continue;
    if (row.revision !== 1 || row.vehicle_catalog_revision !== catalogRevision) throw Error("Run seed: catalog mismatch");
    rooms.set(row.route_id, { id: String(row.room_id), scene: row.route_id, drivers: new Map(), trains: new Map(),
        queue: Promise.resolve() });
}
if (!rooms.size) throw Error("Run npm run seed before starting the CRN service");
const invite = Buffer.from(secret("invite").toString("utf8").trim());
if (invite.length < 20) throw Error("Invalid invitation configuration");
const port = Number(process.env.CRN_PORT ?? 28443);
const server = createServer({ pfx: secret("dev.pfx"), passphrase: "", minVersion: "TLSv1.2" }, (request, response) => {
    response.writeHead(request.url === "/health" ? 200 : 404, { "content-type": "application/json" });
    const routes = [...rooms.values()].map(room => ({ routeId: room.scene, connections: room.drivers.size }));
    response.end(request.url === "/health" ? JSON.stringify({ protocol: 1, vehicleCatalogRevision: catalogRevision,
        scenes: routes, connections: routes.reduce((total, route) => total + route.connections, 0) }) : "{}");
});
const sockets = new WebSocketServer({ server, path: "/crn", maxPayload: 32768, perMessageDeflate: false });
const attempts = new Map<string, { since: number; count: number }>();
let hashing = 0;
function serialize(room: Room, action: () => Promise<void>) {
    const running = room.queue.then(action);
    room.queue = running.catch(() => {});
    return running;
}
function send(driver: Driver, message: object, transient = false) {
    const { socket, room } = driver;
    if (socket.readyState !== WebSocket.OPEN) return;
    if (socket.bufferedAmount > 1024 * 1024) { socket.terminate(); return; }
    if (transient && socket.bufferedAmount > 128 * 1024) return;
    socket.send(JSON.stringify({ ...message, v: 1, roomId: room.id }));
}
function broadcast(room: Room, message: object, except?: Driver, transient = false) {
    for (const peer of room.drivers.values()) if (peer !== except) send(peer, message, transient);
}

async function authenticate(data: unknown, ip: string) {
    const record = attempts.get(ip);
    if (!record || Date.now() - record.since > 60000) attempts.set(ip, { since: Date.now(), count: 1 });
    else if (++record.count > 20) throw Error("RATE_LIMIT");
    if (hashing >= 3) throw Error("BUSY");
    const parsed = login.safeParse(data);
    if (!parsed.success) throw Error("CLIENT_OR_SCENE_MISMATCH");
    const auth = parsed.data;
    const room = rooms.get(auth.routeId);
    if (!room) throw Error("CLIENT_OR_SCENE_MISMATCH");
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
                await connection.query(`INSERT INTO room_members(room_id,user_id)
                    SELECT room_id,LAST_INSERT_ID() FROM rooms WHERE route_id IN (?) AND status='open'`, [[...rooms.keys()]]);
                await connection.commit();
            } catch (error) {
                await connection.rollback();
                throw error;
            } finally { connection.release(); }
        }
        const [row] = await query("SELECT user_id,password_hash FROM users WHERE email=? AND disabled_at IS NULL", [auth.email]);
        if (!row || !(await verify(row.password_hash, auth.password))) throw Error("AUTH_FAILED");
        return { user: String(row.user_id), room };
    } finally { hashing--; }
}

async function snapshot(driver: Driver) {
    const { id, scene, drivers, trains } = driver.room;
    const [metadata, devices, active] = await call("read_room_snapshot", id);
    const header = metadata![0]!;
    if (header.route_id !== scene || header.route_revision !== 1 || header.vehicle_catalog_revision !== catalogRevision) {
        throw Error("CLIENT_OR_SCENE_MISMATCH");
    }
    const list = active!.map(row => {
        const train = trains.get(row.owner_user_id);
        const latest = train?.trainId === row.train_id ? train : undefined;
        return { trainId: row.train_id, ownerUserId: row.owner_user_id, seatCarIndex: row.seat_car_index,
            formation: row.formation, claimedSeq: row.claimed_seq, poseEpoch: latest?.epoch ?? row.pose_epoch,
            poseSeq: latest?.seq ?? row.pose_seq, poseAt: latest?.live ? new Date(latest.received) : row.pose_at,
            poses: latest?.live?.poses ?? row.poses, speedMps: latest?.live?.speedMps ?? row.speed_mps,
            ...(driver.user === row.owner_user_id ? { spawnId: latest?.spawnId } : {}) };
    });
    send(driver, { type: "room.snapshot", baseSeq: header.room_seq, routeId: scene, routeRevision: header.route_revision,
        vehicleCatalogRevision: catalogRevision, users: [...drivers.keys()], trains: list,
        devices: devices!.map(row => ({ kind: row.device_kind, deviceId: row.device_id, value: row.value_code, changedSeq: row.changed_seq })) });
    for (const peer of drivers.values()) if (peer !== driver && peer.player) {
        send(driver, { ...peer.player, userId: peer.user, epoch: peer.epoch });
    }
}

async function notify(room: Room, seq: string) {
    const [event] = await query("SELECT event_type,payload FROM room_events WHERE room_id=? AND room_seq=?", [room.id,seq]);
    broadcast(room, { type: "room.event", roomSeq: seq, eventType: event!.event_type, payload: event!.payload });
}

async function release(room: Room, user: string, epoch: string, request: string, trainId: string, reason: string) {
    const result = (await call("release_train", room.id, user, epoch, request, trainId, reason))[0]![0]!;
    if (!Number(result.replayed)) {
        room.trains.delete(user);
        const driver = room.drivers.get(user);
        if (driver?.player?.cabTrainId === trainId) delete driver.player;
        await notify(room, result.room_seq);
    }
    return result;
}

async function processMessage(driver: Driver, message: Message) {
    const { user, epoch, role, room } = driver;
    const { id: roomId, drivers, trains } = room;
    if (drivers.get(user) !== driver) return;
    if (message.type === "room.resync") return snapshot(driver);
    if (message.type === "room.catchup") {
        const [header, events] = await call("read_room_events", roomId, message.afterSeq);
        for (const row of events!) send(driver, { type: "room.event", roomSeq: row.room_seq, eventType: row.event_type, payload: row.payload });
        send(driver, { type: "room.watermark", throughSeq: header![0]!.through_seq });
        return;
    }
    if (role !== (message.type === "device.set" ? "dispatcher" : "driver")) throw Error("NOT_AUTHORIZED");
    const train = trains.get(user);
    if (message.type === "player.frame") {
        if (driver.player && BigInt(message.frameSeq) <= BigInt(driver.player.frameSeq)) return;
        if (message.activity === "driving" ? !train || train.trainId !== message.cabTrainId : !!message.cabTrainId) throw Error("BAD_CAB");
        driver.player = message;
        driver.received = Date.now();
        broadcast(room, { ...message, userId: user, epoch }, driver, true);
        return;
    }
    if (message.type === "train.frame") {
        if (train?.trainId !== message.trainId || !checkConsist(message, train.count)) throw Error("BAD_TRAIN");
        if (train.epoch === epoch && BigInt(message.poseSeq) <= BigInt(train.seq)) return;
        train.live = message;
        train.epoch = epoch;
        train.seq = message.poseSeq;
        train.received = Date.now();
        broadcast(room, { ...message, ownerUserId: user, poseEpoch: epoch, poseAt: new Date(train.received) }, driver, true);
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
            await notify(room, result.room_seq);
        }
    } else if (message.type === "train.release") {
        result = await release(room,user,epoch,message.requestId,message.trainId,message.reason);
    } else {
        result = (await call("set_room_device", ...identity, message.kind, message.deviceId, message.expectedSeq, message.value))[0]![0]!;
        if (!Number(result.replayed)) await notify(room, result.room_seq);
    }
    send(driver, { type: "command.result", requestId: message.requestId, ok: true, roomSeq: result.room_seq,
        replayed: !!Number(result.replayed), trainId: result.train_id });
}

function expire(room: Room, user: string, epoch: string) {
    const train = room.trains.get(user);
    if (!train) return;
    setTimeout(() => {
        serialize(room, async () => {
            if (room.drivers.has(user) || room.trains.get(user) !== train) return;
            await release(room, user, epoch, randomUUID(), train.trainId, "timeout");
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
        void serialize(old.room, async () => {
            if (old.room.drivers.get(old.user) !== old) return;
            old.room.drivers.delete(old.user);
            broadcast(old.room, { type: "player.left", userId: old.user });
            expire(old.room, old.user, old.epoch);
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
                const { user, room } = await authenticate(raw, request.socket.remoteAddress ?? "unknown");
                await serialize(room, async () => {
                    if (socket.readyState !== WebSocket.OPEN) return;
                    const result = (await call("join_room", room.id, user, room.scene, 1, catalogRevision))[0]![0]!;
                    room.drivers.get(user)?.socket.close(4001, "replaced");
                    driver = { user, room, epoch: String(result.session_epoch), role: result.member_role, socket };
                    if (socket.readyState !== WebSocket.OPEN) {
                        expire(room, user, driver.epoch);
                        return;
                    }
                    room.drivers.set(user, driver);
                    send(driver, { type: "room.joined", routeId: room.scene, userId: user, role: driver.role, epoch: driver.epoch });
                    await snapshot(driver);
                    broadcast(room, { type: "player.joined", userId: user }, driver);
                });
                return;
            }
                    if (raw?.v !== 1 || raw.roomId !== driver.room.id) throw Error("BAD_MESSAGE");
            delete raw.v;
            delete raw.roomId;
            const parsed = incoming.safeParse(raw);
            if (!parsed.success) throw Error("BAD_MESSAGE");
            if ("requestId" in parsed.data) requestId = parsed.data.requestId;
            const peer = driver;
            await serialize(peer.room, () => processMessage(peer, parsed.data));
        } catch (error) {
            const failure = { type: "command.result", ok: false, requestId, code: errorCode(error) };
            if (driver) send(driver, failure);
            else if (socket.readyState === WebSocket.OPEN) socket.send(JSON.stringify({ v: 1, roomId: "0", ...failure }));
            if (!driver || authenticating) socket.close(1008);
        } finally {
            pending--;
            authenticating = false;
        }
    });
});

for (const room of rooms.values()) {
    for (const row of await query(`SELECT train_id,owner_user_id,spawn_id,pose_epoch,pose_seq,session_epoch,JSON_LENGTH(formation) cars
        FROM trains JOIN room_members ON room_members.room_id=trains.room_id AND user_id=owner_user_id
        WHERE trains.room_id=? AND released_at IS NULL`, [room.id])) {
        room.trains.set(row.owner_user_id, { trainId: row.train_id, ownerUserId: row.owner_user_id, spawnId: row.spawn_id,
            epoch: row.pose_epoch, seq: row.pose_seq, count: Number(row.cars), received: 0 });
        expire(room, row.owner_user_id, row.session_epoch);
    }
}
function checkpoint(room: Room, now: number) {
    const samples = [...room.drivers.values()].filter(driver => driver.player && now - driver.received! < 5000).map(driver => {
        const train = room.trains.get(driver.user);
        return { ...driver.player, userId: driver.user, epoch: driver.epoch,
            train: train?.epoch === driver.epoch && now - train.received < 5000 ? train.live : undefined };
    });
    if (samples.length) call("save_position_batch", room.id, new Date(now), JSON.stringify(samples))
        .catch(error => console.error("CRN checkpoint failed", errorCode(error)));
}
setInterval(() => {
    const now = Date.now();
    for (const [ip, record] of attempts) if (now - record.since > 60000) attempts.delete(ip);
    for (const room of rooms.values()) checkpoint(room, now);
}, 5000).unref();
server.listen(port, process.env.CRN_HOST ?? "127.0.0.1", () => console.log(`CRN ready: WSS /crn port=${port} scenes=${rooms.size}`));