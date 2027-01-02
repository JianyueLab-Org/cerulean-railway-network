import { readFileSync, mkdirSync, writeFileSync } from "node:fs";
import { deployed, scene } from "./config.ts";
import { z } from "zod";

const release = new URL("../release/", import.meta.url);
const exportOnly = process.argv[2] === "--export";
const kinds = ["junction", "signal"] as const;
const device = z.tuple([z.string().regex(/^[0-9A-F]{32}$/), z.string().max(128).nullable()]);
const catalogue = z.strictObject({ routeId: z.literal(scene), revision: z.literal(1),
    junction: z.array(device).length(666), signal: z.array(device).length(687) });

function extract() {
    const input = process.argv[exportOnly ? 3 : 2] ?? new URL("../../datas/crn-route-20270101T172654Z-001.jsonl", import.meta.url);
    const rows = readFileSync(input, "utf8").trim().split(/\r?\n/).map(line => JSON.parse(line));
    if (rows[0].format !== "crn.route.capture" || rows[0].schemaVersion !== 1 || rows[0].routeId !== scene ||
        rows.at(-1).kind !== "summary") throw Error("Wrong scene or capture format");
    const result: Record<string, unknown> = { routeId: scene, revision: 1 };
    for (const kind of kinds) {
        const list = rows.filter(row => row.kind === kind).sort((first, second) => first.id < second.id ? -1 : 1);
        if (list.length !== rows.at(-1).counts[kind]) throw Error("Incomplete scene");
        result[kind] = list.map(row => [row.id, row.number || null]);
    }
    return result;
}

const data = catalogue.parse(deployed ? JSON.parse(readFileSync("/app/scene.json", "utf8")) : extract());
const devices = kinds.flatMap(kind => data[kind].map(([guid, number], index) => {
    if (index && data[kind][index-1]![0] >= guid) throw Error("Unsorted or repeated device GUID");
    return [kind, index + 1, guid, number];
}));
if (exportOnly) {
    mkdirSync(release, { recursive: true });
    writeFileSync(new URL("scene.json", release), JSON.stringify(data));
    console.log(`Exported ${devices.length} devices`);
    process.exit(0);
}
const { db, query, call } = await import("./db.ts");
const connection = await db.getConnection();
try {
    await connection.beginTransaction();
    await connection.query("INSERT INTO route_versions(route_id,revision) VALUES (?,1) ON DUPLICATE KEY UPDATE revision=1", [scene]);
    const [versions] = await connection.query<import("mysql2").RowDataPacket[]>(
        "SELECT route_version_id FROM route_versions WHERE route_id=? AND revision=1 FOR UPDATE", [scene]);
    const version = versions[0]!.route_version_id;
    const [catalog] = await connection.query<import("mysql2").RowDataPacket[]>(
        "SELECT device_kind,device_id,source_guid FROM route_devices WHERE route_version_id=?", [version]);
    if (catalog.length) {
        const byKey = new Map(catalog.map(row => [`${row.device_kind}:${row.device_id}`, row.source_guid]));
        if (catalog.length !== devices.length || devices.some(([kind, id, guid]) => byKey.get(`${kind}:${id}`) !== guid)) {
            throw Error("Existing revision differs from this capture");
        }
    } else {
        await connection.query("INSERT INTO route_devices(route_version_id,device_kind,device_id,source_guid,display_number) VALUES ?",
            [devices.map(device => [version, ...device])]);
    }
    await connection.query(`INSERT INTO rooms(route_id,route_version_id,vehicle_catalog_revision,name)
        VALUES (?,?,1,'Koln - Aachen') ON DUPLICATE KEY UPDATE room_id=room_id`, [scene, version]);
    await connection.commit();
    const [room] = await query("SELECT room_id,status,route_version_id FROM rooms WHERE route_id=?", [scene]);
    if (!room || room.route_version_id !== version) throw Error("Scene missing or already uses a different revision");
    if (room.status === "preparing") await call("open_room", room.room_id);
    const [header, states] = await call("read_room_snapshot", room.room_id);
    if (states?.length !== devices.length) throw Error("Device count mismatch");
    console.log("CRN scene ready", header?.[0], { devices: states.length });
} catch (error) {
    await connection.rollback();
    throw error;
} finally {
    connection.release();
    await db.end();
}