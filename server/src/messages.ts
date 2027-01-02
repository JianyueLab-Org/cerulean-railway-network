import { z } from "zod";
import { catalogRevision, formations } from "./config.ts";

const id = z.string().regex(/^[1-9][0-9]{0,18}$/);
const cursor = z.union([id, z.literal("0")]);
const uuid = z.uuidv4().refine(value => value === value.toLowerCase());
const coord = z.number().min(-1e9).max(1e9);
const degrees = z.number().min(-360).max(360);
const speedMps = z.number().min(-200).max(200);
const command = { requestId: uuid };
const frame = { poseSeq: id, speedMps, poses: z.array(z.tuple([coord,coord,coord,degrees,degrees,degrees])).min(1).max(32) };
const vehicle = z.strictObject({ vehicleId: z.int().positive(), reverse: z.boolean() });

export const login = z.strictObject({
    v: z.literal(1), type: z.enum(["auth.register", "auth.login"]),
    email: z.email().max(254).toLowerCase(), password: z.string().min(12).max(128),
    invite: z.string().max(64).optional(), routeId: z.string().max(255),
    routeRevision: z.literal(1), vehicleCatalogRevision: z.literal(catalogRevision)
});

export const incoming = z.discriminatedUnion("type", [
    z.strictObject({ type: z.literal("player.frame"), frameSeq: id, xCm: coord, yCm: coord, zCm: coord,
        yawDeg: degrees, speedMps, activity: z.enum(["walking","driving"]), cabTrainId: id.optional() }),
    z.strictObject({ type: z.literal("train.frame"), trainId: id, ...frame }),
    z.strictObject({ type: z.literal("train.claim"), ...command, ...frame, spawnId: uuid, seatCarIndex: z.int().positive(),
        formation: z.array(vehicle).min(1).max(32) }),
    z.strictObject({ type: z.literal("train.release"), ...command, trainId: id, reason: z.enum(["despawn","world_change"]) }),
    z.strictObject({ type: z.literal("device.set"), ...command, kind: z.enum(["signal","junction"]),
        deviceId: z.int().min(1).max(4294967295), expectedSeq: cursor, value: z.string().min(1).max(64) }),
    z.strictObject({ type: z.literal("room.catchup"), afterSeq: cursor }),
    z.strictObject({ type: z.literal("room.resync") })
]);
export type Message = z.infer<typeof incoming>;
export type Player = Extract<Message, { type: "player.frame" }>;
export type Pose = Extract<Message, { type: "train.frame" }>;
export type Claim = Extract<Message, { type: "train.claim" }>;

export function checkConsist(message: Claim | Pose, count: number) {
    if (message.poses.length !== count || ![4, 8, 11].includes(count)) return false;
    if (message.type === "train.claim") {
        if (message.seatCarIndex !== 1 && message.seatCarIndex !== count) return false;
        const known = [...formations.values()].some(cars => cars.length === count && message.formation.length === count &&
            cars.every((car, index) => car.vehicleId === message.formation[index]!.vehicleId &&
                car.reverse === message.formation[index]!.reverse));
        if (!known) return false;
    }
    return message.poses.every((current, index, poses) => {
        const previous = poses[index - 1];
        if (!previous) return true;
        const distance = Math.hypot(current[0] - previous[0], current[1] - previous[1], current[2] - previous[2]);
        return count === 4 ? distance > 1300 && distance < 1850 : distance > 2200 && distance < 2800;
    });
}