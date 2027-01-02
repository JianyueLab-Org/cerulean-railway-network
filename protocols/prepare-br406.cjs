const fs = require("node:fs");
const path = require("node:path");
const { validateTrain } = require("./validate-train.cjs");

function prepareBR406(text) {
    const { cars, issues } = validateTrain(text);
    if (cars.length !== 8 || Object.keys(issues).length) throw new Error("需要完整的八节 BR406 单组采集");
    const lines = ["crn.br406.preview.v1"];
    const definitions = new Set();
    for (const car of cars) {
        const fail = reason => { throw new Error(`第 ${car.carIndex} 节：${reason}`); };
        const unit = car.definition?.match(/^\/KAH_DB_ICE3M\/Data\/RailVehicleDefinition\/(RVD_KAH_DB_ICE3M_[A-Za-z0-9_-]+)\.\1$/);
        if (!unit || definitions.has(car.definition)) fail("缺少或重复的 ICE 3M 定义");
        definitions.add(car.definition);
        const view = unit[1].replace(/^RVD_/, "RVV_");
        if (car.viewClass !== `/KAH_DB_ICE3M/View/${view}.${view}_C` || car.viewAsset !== car.viewClass) {
            fail("车辆定义与视图不匹配");
        }
        const distance = car.carIndex === 1 ? 0 : car.previousOriginDistanceCm;
        if (car.carIndex > 1 && !(distance >= 2000 && distance <= 3000)) fail("原点间距缺失或异常");
        if (typeof car.reverseEstimated !== "boolean") fail("缺少安装方向");
        const end = car.carIndex === 1 || car.carIndex === cars.length;
        const slots = ["SK_RailVehicle", "SK_Interior"];
        if (end) slots.push("SK_Cab", "SK_Coupler");
        if (car.skeletal.length !== slots.length) fail("骨骼组件数量异常");
        const meshes = slots.map(name => {
            const mesh = car.skeletal.find(part => part.name === name)?.mesh;
            if (!/^\/KAH_DB_ICE3M\/View\/Models\/(?:[A-Za-z0-9_-]+\/)*(SK_[A-Za-z0-9_-]+)\.\1$/.test(mesh)) {
                fail(`${name} 缺失或不属于本机 ICE 3M 模型目录`);
            }
            return mesh;
        });
        lines.push([car.carIndex, distance, Number(car.reverseEstimated), car.definition, car.viewClass, ...meshes].join("\t"));
    }
    return lines.join("\n") + "\n";
}

module.exports = prepareBR406;

if (require.main === module) {
    const input = process.argv[2];
    if (!input || !/\.jsonl$/i.test(input)) throw new Error("用法：node protocols/prepare-br406.cjs <完整列车.jsonl>");
    const data = prepareBR406(new TextDecoder("utf-8", { fatal: true }).decode(fs.readFileSync(input)));
    const output = path.join(path.dirname(input), "crn-br406-preview-v1.tsv");
    if (!fs.existsSync(output)) fs.writeFileSync(output, data, { flag: "wx" });
    if (fs.readFileSync(output, "utf8") !== data) throw new Error(`已有不同的映射表，未覆盖：${output}`);
    console.log(output);
}