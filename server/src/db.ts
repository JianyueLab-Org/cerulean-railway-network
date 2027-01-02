import { readFileSync } from "node:fs";
import mysql, { type RowDataPacket } from "mysql2/promise";
import { deployed } from "./config.ts";

export { scene } from "./config.ts";
export const local = new URL("../.local/", import.meta.url);
export function secret(name: string) {
    return readFileSync(deployed ? `/run/secrets/${name}` : new URL(name, local));
}
export const db = mysql.createPool({
    host: deployed ? "db" : "127.0.0.1", port: deployed ? 3306 : 33306, user: "crn", database: "crn_dev",
    password: secret("db-user").toString("utf8").trim(),
    ssl: { ca: secret("mysql-ca.pem"), rejectUnauthorized: true, verifyIdentity: false },
    supportBigNumbers: true, bigNumberStrings: true, timezone: "Z", connectionLimit: 6
});

export async function query(sql: string, values: unknown[] = []) {
    const [rows] = await db.query<RowDataPacket[]>(sql, values);
    return rows;
}

export async function call(name: string, ...values: unknown[]) {
    const rows = await query(`CALL ${name}(${values.map(() => "?").join(",")})`, values);
    return rows as unknown as RowDataPacket[][];
}