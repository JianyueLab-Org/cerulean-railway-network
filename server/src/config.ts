import { readFileSync } from "node:fs";

export const deployed = process.env.CRN_DOCKER === "1";
export const catalogRevision = 2;
export const catalogFile = deployed ? "/app/playtest-v2.tsv" : new URL("../../protocols/playtest-v2.tsv", import.meta.url);
export const scenes = new Map<string, { name: string; signal: number; junction: number }>();
export const formations = new Map<string, { vehicleId: number; reverse: boolean }[]>();
for (const line of readFileSync(catalogFile, "utf8").trimEnd().split(/\r?\n/)) {
	const [kind, key, value, flag, last, ...extra] = line.split("\t");
	if (kind === "view") continue;
	if (!key || !value || !flag || !last || extra.length) throw Error("Invalid catalog row");
	if (kind === "route" && !scenes.has(key) && Number(flag) > 0 && Number(last) > 0) {
		scenes.set(key, { name: value, junction: Number(flag), signal: Number(last) });
	} else if (kind === "car" && /^[01]$/.test(flag) && /^\d+$/.test(value)) {
		const cars = formations.get(key) ?? [];
		cars.push({ vehicleId: Number(value), reverse: flag === "1" });
		formations.set(key, cars);
	} else throw Error("Invalid catalog entry");
}
