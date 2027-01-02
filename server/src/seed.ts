import { copyFileSync, readFileSync, mkdirSync, writeFileSync } from "node:fs";
import { deployed, scenes, catalogFile, catalogRevision } from "./config.ts";
import { z } from "zod";

const release = new URL("../release/", import.meta.url);
const exportOnly = process.argv[2] === "--export";
const kinds = ["junction", "signal"] as const;
const device = z.tuple([z.string().regex(/^[0-9A-F]{32}$/), z.string().max(128).nullable()]);
const catalogue = z.strictObject({ routeId: z.string(), revision: z.literal(1),
    junction: z.array(device), signal: z.array(device) });

function extract(input: string | URL) {
    const rows = readFileSync(input, "utf8").trim().split(/\r?\n/).map(line => JSON.parse(line));
    const scene = rows[0].routeId;
    if (rows[0].format !== "crn.route.capture" || rows[0].schemaVersion !== 1 || !scenes.has(scene) ||
        rows.at(-1).kind !== "summary") throw Error("Wrong scene or capture format");
    const result: Record<string, unknown> = { routeId: scene, revision: 1 };
    for (const kind of kinds) {
        const list = rows.filter(row => row.kind === kind).sort((first, second) => first.id < second.id ? -1 : 1);
        if (list.length !== rows.at(-1).counts[kind]) throw Error("Incomplete scene");
        result[kind] = list.map(row => [row.id, row.number || null]);
    }
    return result;
}

const args = process.argv.slice(exportOnly ? 3 : 2).filter(value => value !== "--enrol-existing");
const inputs = args.length ? args : ["20270101T172654Z", "20270102T081104Z"].map(stamp =>
    new URL(`../../datas/crn-route-${stamp}-001.jsonl`, import.meta.url));
const routes = z.array(catalogue).length(scenes.size).parse(deployed
    ? JSON.parse(readFileSync("/app/scene.json", "utf8")) : inputs.map(extract));
const seen = new Set<string>();
const jobs = routes.map(data => {
    const scene = data.routeId;
    const spec = scenes.get(scene);
    if (!spec || seen.has(scene)) throw Error(`Unknown or duplicate scene: ${scene}`);
    seen.add(scene);
    const devices = kinds.flatMap(kind => {
        if (data[kind].length !== spec[kind]) throw Error(`Wrong ${kind} count for ${scene}`);
        return data[kind].map(([guid, number], index) => {
            if (/^0+$/.test(guid) || (index && data[kind][index-1]![0] >= guid)) throw Error("Invalid device GUID order");
            return [kind, index + 1, guid, number];
        });
    });
    return { scene, name: spec.name, devices };
});
if (exportOnly) {
    mkdirSync(release, { recursive: true });
    writeFileSync(new URL("scene.json", release), JSON.stringify(routes));
    copyFileSync(catalogFile, new URL("playtest-v2.tsv", release));
    for (const job of jobs) console.log(`Exported ${job.name}: ${job.devices.length} devices`);
    process.exit(0);
}
const { db, call } = await import("./db.ts");
const connection = await db.getConnection();
async function seed({ scene, name, devices }: typeof jobs[number]) {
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
        VALUES (?,?,?,?) ON DUPLICATE KEY UPDATE room_id=room_id`, [scene, version, catalogRevision, name]);
    const [existing] = await connection.query<import("mysql2").RowDataPacket[]>(
        "SELECT room_id,status,route_version_id,vehicle_catalog_revision FROM rooms WHERE route_id=? FOR UPDATE", [scene]);
    const room = existing[0];
    if (!room || room.route_version_id !== version || ![1,catalogRevision].includes(room.vehicle_catalog_revision)) {
        throw Error("Scene missing or revision incompatible");
    }
    if (room.vehicle_catalog_revision !== catalogRevision) {
        await connection.query("UPDATE rooms SET vehicle_catalog_revision=? WHERE room_id=?", [catalogRevision,room.room_id]);
    }
    if (room.status === "preparing" || process.argv.includes("--enrol-existing")) {
        await connection.query(`INSERT INTO room_members(room_id,user_id,member_role)
            SELECT DISTINCT ?, members.user_id, 'driver'
            FROM room_members members JOIN users USING (user_id) JOIN rooms USING (room_id)
            LEFT JOIN room_members existing ON existing.room_id=? AND existing.user_id=members.user_id
            WHERE rooms.status='open' AND rooms.route_id IN (?) AND users.disabled_at IS NULL
                AND members.member_role='driver' AND existing.user_id IS NULL`,
            [room.room_id, room.room_id, [...scenes.keys()]]);
    }
    await connection.commit();
    if (room.status === "preparing") await call("open_room", room.room_id);
    const [header, states] = await call("read_room_snapshot", room.room_id);
    if (states?.length !== devices.length) throw Error("Device count mismatch");
    console.log("CRN scene ready", header?.[0], { devices: states.length });
}
try {
    for (const job of jobs) await seed(job);
} catch (error) {
    await connection.rollback();
    throw error;
} finally {
    connection.release();
    await db.end();
}