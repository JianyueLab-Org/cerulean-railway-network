const test = require("node:test");
const assert = require("node:assert/strict");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const { validateTrain, describeTrain } = require("./validate-train.cjs");

function sample(mode) {
    const log = execFileSync("texlua", ["luas/tests/train_collector.lua", mode], {
        cwd: path.resolve(__dirname, ".."), encoding: "utf8"
    });
    return log.split(/\r?\n/).filter(line => line.startsWith("{")).map(line => JSON.parse(line));
}

const complete = sample("--jsonl");
const encode = rows => rows.map(row => JSON.stringify(row)).join("\r\n") + "\r\n";

test("repeated RVDs and last-car seats are valid; managers are not passenger doors", () => {
    const rows = structuredClone(complete);
    rows.splice(2, 0, { kind: "door", carIndex: 1, name: "DoorManager", class: "/Test/Manager.BP_Test_DoorManager_C" });
    rows.at(-1).counts.door++;
    const result = validateTrain(encode(rows));
    const report = describeTrain(result);
    assert.equal(result.manifest.seatCarIndex, 8);
    assert.equal(new Set(result.cars.map(car => car.definition)).size, 1);
    assert.equal(result.counts.door, 9);
    assert.equal(report.managerCandidates, 1);
    assert.equal(report.railVehicleDoorComponents, 8);
    assert.equal(report.passengerSideCandidates, 8);
    assert.deepEqual(report.reversedEstimates, [8]);
    assert.equal(report.joints[0].halfSumMinusMeasuredCmIfMetres, 0);
});

test("partial captures retain missing measurements and only count available metadata", () => {
    const result = validateTrain(encode(sample("--partial-jsonl")));
    assert.deepEqual(result.coverage, { carsWithDefinition: 3, carsWithView: 3, animatedComponents: 2 });
    assert.equal(result.issues.missingOriginDistance, 2);
    const { joints } = describeTrain(result);
    assert.equal(joints.filter(item => item.halfSumMinusMeasuredCmIfMetres === undefined).length, 2);
});

test("reject invalid rows and contradictions across otherwise valid rows", () => {
    const cases = [
        [rows => rows.pop(), /summary/],
        [rows => rows.splice(2, 0, rows[0]), /manifest/],
        [rows => rows[0].seatCarIndex++, /seatCarIndex/],
        [rows => rows[0].carCount++, /carCount/],
        [rows => rows[1].carIndex++, /carIndex/],
        [rows => rows[1].mount = "Other", /mount/],
        [rows => rows[1].previousOriginDistanceCm = 10, /首车/],
        [rows => rows.find(row => row.kind === "door").carIndex++, /door/],
        [rows => rows.find(row => row.kind === "skeletal").carIndex++, /skeletal/],
        [rows => rows[2].alpha = 0.5, /v1/],
        [rows => rows.at(-1).counts.door--, /counts.door/],
        [rows => rows.at(-1).carsWithDefinition--, /carsWithDefinition/],
        [rows => rows.at(-1).carsWithView--, /carsWithView/],
        [rows => rows.at(-1).animatedComponents--, /animatedComponents/]
    ];
    for (const [mutate, reason] of cases) {
        const rows = structuredClone(complete);
        mutate(rows);
        assert.throws(() => validateTrain(encode(rows)), reason);
    }
});