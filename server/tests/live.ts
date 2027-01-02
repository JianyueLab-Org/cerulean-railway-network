import assert from "node:assert/strict";
import { randomUUID, X509Certificate } from "node:crypto";
import { readFileSync } from "node:fs";
import { once } from "node:events";
import { setTimeout as delay } from "node:timers/promises";
import { WebSocket } from "ws";
import { db, local, scene, query } from "../src/db.ts";

const ca = new X509Certificate(readFileSync(new URL("server.cer", local))).toString();
const invite = readFileSync(new URL("invite", local), "utf8");
const sockets: WebSocket[] = [];
const address = "wss://127.0.0.1:28443/crn";
const pose = Array.from({length:8}, (_,index) => [-7681500 - 2483*index,-1323500,18812,index===7?180:0,0,0]);
const formation = pose.map((_,index) => ({vehicleId:40601+index, reverse:index===7}));
const identity = () => ({ email:`crn-${randomUUID()}@example.invalid`, password: randomUUID() });

async function connect(account: ReturnType<typeof identity>, register=true) {
    const socket = new WebSocket(address, { ca });
    sockets.push(socket);
    const inbox: Record<string,any>[] = [];
    socket.on("message", raw => { inbox.push(JSON.parse(raw.toString())); socket.emit("received"); });
    async function take(type: string) {
        const deadline = AbortSignal.timeout(5000);
        while (!inbox.some(item => item.type === type)) {
            const error = inbox.find(item => item.ok === false);
            if (error) throw Error(error.code);
            await once(socket, "received", { signal: deadline });
        }
        return inbox.splice(inbox.findIndex(item => item.type === type), 1)[0]!;
    }
    await once(socket, "open");
    socket.send(JSON.stringify({ v:1, type:register?"auth.register":"auth.login", ...account,
        ...(register?{invite}:{}), routeId:scene, routeRevision:1,vehicleCatalogRevision:1 }));
    const joined = await take("room.joined");
    const snapshot = await take("room.snapshot");
    assert.equal(snapshot.devices.length,1353);
    function send(message: object) { socket.send(JSON.stringify({v:1,roomId:joined.roomId,...message})); }
    return {joined,snapshot,send,take,socket};
}

try {
    const account = identity();
    const owner = await connect(account);
    const watcher = await connect(identity());
    const player = {type:"player.frame",frameSeq:"1",activity:"walking",xCm:100,yCm:200,zCm:20,yawDeg:0,speedMps:1};
    owner.send(player);
    assert.equal((await watcher.take("player.frame")).userId,owner.joined.userId);
    const claim = {type:"train.claim",spawnId:randomUUID(),requestId:randomUUID(),seatCarIndex:1,poseSeq:"1",poses:pose,speedMps:0,formation};
    owner.send(claim);
    const event = await watcher.take("room.event");
    assert.equal(event.eventType,"train.claimed");
    const trainId = event.payload.trainId;
    assert.equal((await owner.take("command.result")).trainId,trainId);
    owner.send(claim);
    assert.equal((await owner.take("command.result")).replayed,true);
    const update = {type:"train.frame",trainId,poseSeq:"2",poses:pose,speedMps:1};
    watcher.send(update);
    assert.equal((await watcher.take("command.result")).code,"BAD_TRAIN");
    owner.send(update);
    assert.equal((await watcher.take("train.frame")).poseSeq,"2");
    owner.send({...player,frameSeq:"2",activity:"driving",cabTrainId:trainId});
    assert.equal((await watcher.take("player.frame")).cabTrainId,trainId);
    owner.send({...player,frameSeq:"3"});
    assert.equal((await watcher.take("player.frame")).activity,"walking");
    watcher.send({type:"room.resync"});
    assert.equal((await watcher.take("room.snapshot")).trains.find(item=>item.trainId===trainId).poseSeq,"2");
    const flush = setInterval(() => owner.send({...player,frameSeq:String(Date.now())}),300);
    try { await delay(5300); } finally { clearInterval(flush); }
    const [row] = await query("SELECT COUNT(*) AS saved FROM positions WHERE user_id=? AND room_id=?",[owner.joined.userId,owner.joined.roomId]);
    assert.ok(Number(row!.saved)>0);
    const reconnected = await connect(account,false);
    assert.equal(reconnected.snapshot.trains.find(item=>item.trainId===trainId).spawnId,claim.spawnId);
    reconnected.send({type:"train.release",requestId:randomUUID(),trainId,reason:"despawn"});
    assert.equal((await watcher.take("room.event")).eventType,"train.released");
    watcher.send({type:"room.catchup",afterSeq:event.roomSeq});
    assert.equal((await watcher.take("room.event")).eventType,"train.released");
    console.log("PASS WSS: TLS, Argon2, 1353 devices, two users, player and train, ownership, checkpoint, reconnect, release, catchup");
} finally {
    for(const socket of sockets) socket.terminate();
    await db.end();
}