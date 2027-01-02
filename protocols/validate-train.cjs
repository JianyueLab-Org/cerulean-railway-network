const fs = require("node:fs");
const path = require("node:path");
const Ajv = require(require.resolve("ajv", { paths: [__dirname, path.join(__dirname, "../client/map")] }));
const validateRow = new Ajv({ strictRequired: false, strictNumbers: true }).compile(require("./train-capture-v1.schema.json"));

function validateTrain(text) {
    const lines = text.split(/\r?\n/);
    if (lines.at(-1) === "") lines.pop();
    const cars = [];
    const counts = { car: 0, door: 0, skeletal: 0 };
    const coverage = { carsWithDefinition: 0, carsWithView: 0, animatedComponents: 0 };
    let manifest, summary;
    for (const [index, line] of lines.entries()) {
        const fail = message => { throw new Error(`第 ${index + 1} 行：${message}`); };
        let row;
        try {
            row = JSON.parse(line);
        } catch {
            fail("无效 JSON");
        }
        if (!validateRow(row)) fail(`不符合列车 v1 格式 (${row?.kind ?? "缺少 kind"})`);
        if (index === 0) {
            if (row.kind !== "manifest") fail("首行必须为 manifest");
            if (row.seatCarIndex > row.carCount) fail("seatCarIndex 超出编组范围");
            manifest = row;
        } else if (index === lines.length - 1) {
            if (row.kind !== "summary") fail("缺少末行 summary");
            summary = row;
        } else if (row.kind === "car") {
            if (row.carIndex !== cars.length + 1) fail("carIndex 必须从 1 开始连续递增");
            if (row.carIndex === 1 && row.previousOriginDistanceCm !== undefined) fail("首车不应有前车间距");
            if (row.definition && row.definition.split("/")[1] !== row.mount) fail("mount 与 definition 不符");
            if (row.definition) coverage.carsWithDefinition++;
            if (row.viewClass) coverage.carsWithView++;
            cars.push({ ...row, door: [], skeletal: [] });
            counts.car++;
        } else {
            if (row.kind !== "door" && row.kind !== "skeletal") fail(`中间出现 ${row.kind}`);
            const car = cars.at(-1);
            if (row.carIndex !== car?.carIndex) fail(`${row.kind} 不属于当前车节`);
            car[row.kind].push(row);
            counts[row.kind]++;
            if (row.animClass) coverage.animatedComponents++;
        }
    }
    if (!manifest || !summary) throw new Error("缺少 manifest 或 summary");
    if (manifest.carCount !== cars.length) throw new Error(`carCount 不符，实读 ${cars.length}`);
    for (const [key, actual] of Object.entries(counts)) {
        if (summary.counts[key] !== actual) throw new Error(`counts.${key} 不符，实读 ${actual}`);
    }
    for (const [key, actual] of Object.entries(coverage)) {
        if (summary[key] !== actual) throw new Error(`${key} 不符，实读 ${actual}`);
    }
    return { manifest, cars, counts, coverage, issues: summary.issues, lines: lines.length };
}

function describeTrain({ cars }) {
    const doors = cars.flatMap(car => car.door);
    const typed = doors.filter(item => item.class === "/Script/TS2Prototype.RailVehicleDoorComponent");
    const managers = doors.filter(item => item.name === "DoorManager" && item.class.endsWith("_DoorManager_C"));
    const passengerSide = typed.filter(item => item.typeRaw === 1 && (item.sideRaw === 0 || item.sideRaw === 1));
    const joints = cars.slice(1).map((car, index) => {
        const previous = cars[index];
        const measured = car.previousOriginDistanceCm;
        const midpoint = (previous.couplerLengthRaw + car.couplerLengthRaw) * 50;
        return {
            carIndex: car.carIndex,
            measuredCm: measured,
            halfSumMinusMeasuredCmIfMetres: measured && Number.isFinite(midpoint) ? midpoint - measured : undefined
        };
    });
    return {
        railVehicleDoorComponents: typed.length,
        managerCandidates: managers.length,
        otherDoorRecords: doors.length - typed.length - managers.length,
        passengerSideCandidates: passengerSide.length,
        left: passengerSide.filter(item => item.sideRaw === 0).length,
        right: passengerSide.filter(item => item.sideRaw === 1).length,
        matchingViews: cars.filter(car => car.viewAsset && car.viewAsset === car.viewClass).length,
        reversedEstimates: cars.filter(car => car.reverseEstimated === true).map(car => car.carIndex),
        joints
    };
}

module.exports = { validateTrain, describeTrain };

if (require.main === module) {
    const files = process.argv.slice(2);
    if (!files.length) {
        console.error("用法：node protocols/validate-train.cjs <列车.jsonl> [...]");
        process.exitCode = 1;
    }
    for (const file of files) {
        try {
            if (!/\.jsonl$/i.test(file)) throw new Error("请指定已完成的 .jsonl 文件");
            const text = new TextDecoder("utf-8", { fatal: true }).decode(fs.readFileSync(file));
            const result = validateTrain(text);
            const { lines, counts, coverage, issues } = result;
            const { joints, ...observations } = describeTrain(result);
            const status = Object.keys(issues).length ? "PARTIAL" : "PASS";
            console.log(path.basename(file), status, { lines, counts, coverage, issues, observations });
            if (joints.length) console.table(joints);
        } catch (error) {
            console.error(`${file}: ${error.message}`);
            process.exitCode = 1;
        }
    }
}