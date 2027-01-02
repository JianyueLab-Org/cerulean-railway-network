"use strict";

const Ajv = require("ajv");
const schema = require("../../protocols/route-capture-v1.schema.json");
const validate = new Ajv({ strict: false }).compile(schema);

function trackComponents(tracks, nodes) {
    const connections = new Map();
    for (const rail of tracks) {
        for (const endpoint of [rail.startNodeId, rail.endNodeId]) {
            if (!nodes.has(endpoint)) continue;
            if (!connections.has(endpoint)) connections.set(endpoint, []);
            connections.get(endpoint).push(rail);
        }
    }
    const visited = new Set();
    let largest = [], count = 0;
    for (const seed of tracks) {
        if (visited.has(seed)) continue;
        count++;
        const part = [seed];
        visited.add(seed);
        for (const rail of part) {
            for (const endpoint of [rail.startNodeId, rail.endNodeId]) {
                for (const adjacent of connections.get(endpoint) ?? []) {
                    if (visited.has(adjacent)) continue;
                    part.push(adjacent);
                    visited.add(adjacent);
                }
            }
        }
        if (part.length > largest.length) largest = part;
    }
    return { largest, count, unusedNodes: nodes.size - connections.size };
}

function readRouteCapture(text) {
    const lines = text.trim().split(/\r?\n/);
    const records = lines.map((line, index) => {
        try {
            return JSON.parse(line);
        } catch {
            throw new Error(`第 ${index + 1} 行不是有效的 JSON`);
        }
    });
    const manifest = records[0];
    const summary = records.at(-1);
    if (manifest?.kind !== "manifest" || manifest.format !== "crn.route.capture" || manifest.schemaVersion !== 1 ||
        manifest.coordinates !== "tsw-far-cm" || typeof manifest.routeId !== "string") {
        throw new Error("需要 CRN 线路采集 v1 文件");
    }
    if (summary?.kind !== "summary" || !summary.counts) throw new Error("采集不完整，缺少末行摘要");
    if (!validate(manifest) || !validate(summary)) throw new Error("采集清单或摘要不符合 v1 格式");

    const groups = { tile: [], node: [], ribbon: [], junction: [], signal: [], signalModel: [], lever: [] };
    const ids = { tile: new Map(), node: new Map(), ribbon: new Map(), junction: new Map(), signal: new Map() };
    for (let index = 1; index < records.length - 1; index++) {
        const item = records[index];
        const kind = item?.kind;
        if (!validate(item) || !Object.hasOwn(groups, kind)) throw new Error(`第 ${index + 1} 行不符合 v1 格式`);
        if (ids[kind]) {
            if (typeof item.id !== "string" || !item.id || ids[kind].has(item.id)) {
                throw new Error(`第 ${index + 1} 行 ${kind} 标识缺失或重复`);
            }
            ids[kind].set(item.id, item);
        }
        groups[kind].push(item);
    }
    for (const [kind, items] of Object.entries(groups)) {
        if (items.length !== summary.counts[kind]) throw new Error(`${kind} 数量与末行摘要不符`);
    }

    const missing = new Set();
    function lookup(kind, key) {
        const result = ids[kind].get(key);
        if (!result) missing.add(`${kind}:${key}`);
        return result;
    }
    function isPoint(point) {
        return Number.isFinite(point?.x) && Number.isFinite(point?.y);
    }

    for (const node of groups.node) {
        lookup("tile", node.tileId);
        if (!node.junctionId) continue;
        const junction = lookup("junction", node.junctionId);
        if (junction && isPoint(node.position)) (junction.nodes ??= []).push(node);
    }
    const audit = { portCount: 0, unverifiedPorts: 0, noPorts: [], unnamed: 0, repeated: 0, offsets: [] };
    for (const junction of groups.junction) {
        lookup("tile", junction.tileId);
        const ports = Object.values(junction.ports);
        if (!ports.length) audit.noPorts.push(junction);
        for (const port of ports) {
            audit.portCount++;
            const rail = lookup("ribbon", port.ribbonId);
            const endpoint = port.start ? rail?.startNodeId : rail?.endNodeId;
            if (port.start === undefined || ids.node.get(endpoint)?.junctionId !== junction.id) audit.unverifiedPorts++;
        }
    }
    const tracks = [];
    for (const rail of groups.ribbon) {
        lookup("tile", rail.tileId);
        lookup("node", rail.startNodeId);
        const end = lookup("node", rail.endNodeId)?.position;
        if (!isPoint(end) || !isPoint(rail.start) || !isPoint(rail.tangent) ||
            !Number.isFinite(rail.lengthCm) || rail.lengthCm <= 0) continue;
        rail.end = end;
        rail.control = {
            x: rail.start.x + rail.tangent.x * rail.lengthCm / 2,
            y: rail.start.y + rail.tangent.y * rail.lengthCm / 2
        };
        tracks.push(rail);
    }
    if (!tracks.length) throw new Error("没有可绘制的轨道，请检查采集结果");

    const numbers = new Set();
    for (const signal of groups.signal) {
        if (!signal.number) audit.unnamed++;
        else if (numbers.has(signal.number)) audit.repeated++;
        else numbers.add(signal.number);
        const rail = lookup("ribbon", signal.ribbonId);
        const fraction = signal.location;
        if (!rail?.control || !Number.isFinite(fraction) || fraction < 0 || fraction > 1) continue;
        const rest = 1 - fraction;
        const coordinate = axis => rest ** 2 * rail.start[axis] + 2 * rest * fraction * rail.control[axis]
            + fraction ** 2 * rail.end[axis];
        signal.position = { x: coordinate("x"), y: coordinate("y") };
    }
    for (const model of groups.signalModel) {
        const signal = lookup("signal", model.signalId);
        if (!signal) continue;
        (signal.models ??= []).push(model);
        if (signal.position) {
            const metres = Math.hypot(signal.position.x - model.position.x, signal.position.y - model.position.y) / 100;
            audit.offsets.push({ signal, metres });
        }
    }
    for (const lever of groups.lever) {
        const junction = lookup("junction", lever.junctionId);
        if (junction && isPoint(lever.position)) (junction.levers ??= []).push(lever);
    }
    audit.offsets.sort((left, right) => right.metres - left.metres);
    audit.lengthKm = tracks.reduce((total, rail) => total + rail.lengthCm, 0) / 100000;
    audit.unplaced = groups.signal.filter(item => !item.position).length + groups.junction.filter(item => !item.nodes).length;
    const components = trackComponents(tracks, ids.node);
    return { manifest, summary, groups, ids, missing, tracks, audit, components };
}

module.exports = readRouteCapture;