import assert from "node:assert/strict";
import { randomUUID, X509Certificate } from "node:crypto";
import { readFileSync } from "node:fs";
import { once } from "node:events";
import { setTimeout as delay } from "node:timers/promises";
import { WebSocket } from "ws";
import { db, local, query } from "../src/db.ts";
import { catalogRevision, formations, scenes } from "../src/config.ts";

const ca = new X509Certificate(readFileSync(new URL("server.cer", local))).toString();
const invite = readFileSync(new URL("invite", local), "utf8");
const sockets: WebSocket[] = [];
const address = "wss://127.0.0.1:28443/crn";
const pose = Array.from({length:8}, (_,index) => [-7681500 - 2483*index,-1323500,18812,index===7?180:0,0,0]);
const formation = pose.map((_,index) => ({vehicleId:40601+index, reverse:index===7}));
const identity = () => ({ email:`crn-${randomUUID()}@example.invalid`, password: randomUUID() });

const original = "/KolnAachen/Map/KolnAachenMap";
const newScene = "/NurnbergWurzburg/Map/NuernbergWuerzburgMap";
async function connect(account: ReturnType<typeof identity>, register=true, scene=original) {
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
        ...(register?{invite}:{}), routeId:scene, routeRevision:1,vehicleCatalogRevision:catalogRevision }));
    const joined = await take("room.joined");
    const snapshot = await take("room.snapshot");
    assert.equal(joined.routeId, scene);
    assert.equal(snapshot.routeId, scene);
    assert.equal(snapshot.roomId, joined.roomId);
    assert.equal(snapshot.vehicleCatalogRevision, catalogRevision);
    const spec = scenes.get(scene)!;
    assert.equal(snapshot.devices.length,spec.signal + spec.junction);
    function send(message: object) { socket.send(JSON.stringify({v:1,roomId:joined.roomId,...message})); }
    return {joined,snapshot,send,take,socket,inbox};
}

try {
    const account = identity();
    const owner = await connect(account);
    const watcher = await connect(identity());
    const other = await connect(account,false,newScene);
    assert.equal(other.joined.userId,owner.joined.userId);
    assert.notEqual(other.joined.roomId,owner.joined.roomId);
    assert(!other.snapshot.users.includes(watcher.joined.userId));
    const observer = await connect(identity(),true,newScene);
    other.send({ type:"room.resync", roomId:owner.joined.roomId });
    assert.equal((await other.take("command.result")).code,"BAD_MESSAGE");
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
    for (const series of ["440", "401"]) {
        const consist = formations.get(series)!;
        const poses = consist.map((car,index) => [10000 + index * (series === "440" ? 1640 : 2640),0,0,car.reverse?180:0,0,0]);
        other.send({...claim, formation:consist, poses, requestId:randomUUID(), spawnId:randomUUID(), seatCarIndex:consist.length});
        const claimed = await observer.take("room.event");
        const actual = await other.take("command.result");
        assert(actual.ok);
        assert.equal(claimed.roomId,other.joined.roomId);
        assert.deepEqual(claimed.payload.formation,consist);
        assert.notEqual(actual.trainId,trainId);
        other.send({...update, trainId: actual.trainId, poses});
        assert.equal((await observer.take("train.frame")).trainId,actual.trainId);
        other.send({ type:"train.release",requestId:randomUUID(),trainId:actual.trainId,reason:"despawn" });
        assert((await other.take("command.result")).ok);
        assert.equal((await observer.take("room.event")).eventType,"train.released");
    }
    const flush = setInterval(() => {
        owner.send({...player,frameSeq:String(Date.now())});
        other.send({...player,frameSeq:String(Date.now()),xCm:2000});
    },300);
    try { await delay(5300); } finally { clearInterval(flush); }
    const [row] = await query("SELECT COUNT(*) AS saved FROM positions WHERE user_id=? AND room_id=?",[owner.joined.userId,owner.joined.roomId]);
    assert.ok(Number(row!.saved)>0);
    const [otherRow] = await query("SELECT COUNT(*) AS saved FROM positions WHERE user_id=? AND room_id=? AND x_cm=2000",[other.joined.userId,other.joined.roomId]);
    assert.ok(Number(otherRow!.saved)>0);
    assert(!watcher.inbox.some(message => message.type === "player.frame" && message.xCm !== 100));
    assert(!observer.inbox.some(message => message.type === "player.frame" && message.xCm !== 2000));
    assert(!observer.inbox.some(message => message.type === "room.event" || message.type === "train.frame"));
    assert(!watcher.inbox.some(message => message.type === "room.event" || message.type === "train.frame"));
    const reconnected = await connect(account,false);
    assert.equal(reconnected.snapshot.trains.find(item=>item.trainId===trainId).spawnId,claim.spawnId);
    reconnected.send({type:"train.release",requestId:randomUUID(),trainId,reason:"despawn"});
    assert.equal((await watcher.take("room.event")).eventType,"train.released");
    watcher.send({type:"room.catchup",afterSeq:event.roomSeq});
    assert.equal((await watcher.take("room.event")).eventType,"train.released");
    console.log("PASS WSS: two isolated rooms, shared account, 1353 / 2834 devices, BR406 / BR440 / BR401, checkpoints, reconnect, release, catchup");
} finally {
    for(const socket of sockets) socket.terminate();
    await db.end();
}