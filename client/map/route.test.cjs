const test = require("node:test");
const assert = require("node:assert/strict");
const readRouteCapture = require("./route.js");

const id = digit => digit.repeat(32);
const tileId = "test-tile";
const start = { x: -1000, y: 200 };
const sample = [
    { kind: "manifest", format: "crn.route.capture", schemaVersion: 1, coordinates: "tsw-far-cm", scope: "loaded",
        world: "/Test/Map.Map", routeId: "/Test/Map", capturedAtUtc: "2027-01-01T00:00:00Z" },
    { kind: "tile", id: tileId, worldLocation: start },
    { kind: "node", id: id("1"), tileId, position: start, junctionId: id("4") },
    { kind: "node", id: id("2"), tileId, position: { x: 0, y: 500 } },
    { kind: "ribbon", id: id("3"), tileId, startNodeId: id("1"), endNodeId: id("2"),
        start, tangent: { x: 1, y: 0 }, lengthCm: 1000 },
    { kind: "junction", id: id("4"), class: "Test", tileId, ports: { test: { ribbonId: id("3"), start: true } } },
    { kind: "signal", id: id("5"), ribbonId: id("3"), number: "P1", class: "Test", direction: 1, location: 0.2 },
    { kind: "signal", id: id("6"), ribbonId: id("3"), number: "P1", class: "Test", direction: 0, location: 0.2 },
    { kind: "signalModel", signalId: id("5"), class: "Model", position: { x: -800, y: 412 } },
    { kind: "summary", counts: { tile: 1, node: 2, ribbon: 1, junction: 1, signal: 2, signalModel: 1, lever: 0 },
        duplicateIds: {}, issues: {}, unresolved: { node: 0, ribbon: 0, junction: 0, signal: 0 } }
];
const encode = rows => rows.map(row => JSON.stringify(row)).join("\r\n");

test("curved track, same number and opposite directions use a single fraction convention", () => {
    const route = readRouteCapture(encode(sample));
    assert.equal(route.missing.size, 0);
    assert.equal(route.audit.unverifiedPorts, 0);
    assert.equal(route.audit.repeated, 1);
    assert.equal(route.groups.junction[0].nodes.length, 1);
    for (const signal of route.groups.signal) {
        assert.ok(Math.abs(signal.position.x + 800) < 1e-6 && Math.abs(signal.position.y - 212) < 1e-6);
    }
    assert.ok(Math.abs(route.audit.offsets[0].metres - 2) < 1e-6);
});

test("bad ports and missing references are counted independently of the supplied summary", () => {
    const rows = structuredClone(sample);
    rows[5].ports.test.start = false;
    rows[7].ribbonId = id("9");
    const route = readRouteCapture(encode(rows));
    assert.equal(route.audit.unverifiedPorts, 1);
    assert.equal(route.missing.size, 1);
    assert.equal(route.audit.unplaced, 1);
    assert.equal(route.groups.signal[1].position, undefined);
});

test("the overview follows shared endpoints without dropping disconnected tracks", () => {
    const rows = structuredClone(sample);
    const counts = rows.at(-1).counts;
    counts.node += 4;
    counts.ribbon += 2;
    rows.splice(1, 0,
        ...["7", "8", "9", "A"].map(digit => ({ kind: "node", tileId, id: id(digit), position: start })),
        { ...sample[4], id: id("B"), startNodeId: id("8"), endNodeId: id("9"), start: { x: 9000000, y: 4000000 } },
        { ...sample[4], id: id("C"), startNodeId: id("7") });
    const route = readRouteCapture(encode(rows));
    assert.equal(route.tracks.length, 3);
    assert.equal(route.components.count, 2);
    assert.equal(route.components.unusedNodes, 1);
    assert.deepEqual(route.components.largest.map(rail => rail.id).sort(), [id("3"), id("C")]);
});

test("refuse truncated, malformed, duplicate, mismatched and unsupported captures", () => {
    assert.throws(() => readRouteCapture(encode(sample.slice(0, -1))), /摘要/);
    assert.throws(() => readRouteCapture(encode(sample.with(2, { ...sample[2], id: id("0") }))), /第 3 行/);
    assert.throws(() => readRouteCapture(encode(sample.with(7, sample[6]))), /重复/);
    assert.throws(() => readRouteCapture(encode(sample.toSpliced(7, 1))), /数量/);
    assert.throws(() => readRouteCapture(encode(sample.with(0, { ...sample[0], schemaVersion: 2 }))), /v1/);
});