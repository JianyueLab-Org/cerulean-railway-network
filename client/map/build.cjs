const fs = require("node:fs");
const path = require("node:path");
const esbuild = require("esbuild");
const readRouteCapture = require("./route.js");

const input = process.argv[2];
if (input && !/\.jsonl$/i.test(input)) throw new Error("请选择已完成的 JSONL 文件");
const text = input ? fs.readFileSync(input, "utf8") : "";
if (input) {
    const { manifest, tracks, missing, audit } = readRouteCapture(text);
    console.log(manifest.routeId, { tracks: tracks.length, missing: missing.size,
        ports: audit.portCount, unverified: audit.unverifiedPorts, unplaced: audit.unplaced });
}
const name = input ? path.basename(input, ".jsonl").replace(/^crn-route-/, "") : "viewer";
const output = path.resolve(__dirname, "../../datas", `crn-map-${name}.html`);
const read = file => fs.readFileSync(path.join(__dirname, file), "utf8");
const font = fs.readFileSync(require.resolve("@fontsource-variable/manrope/files/manrope-latin-wght-normal.woff2"));
const app = esbuild.buildSync({
    entryPoints: [path.join(__dirname, "map.js")], bundle: true, write: false,
    minify: true, target: "es2022", legalComments: "eof", platform: "browser"
}).outputFiles[0].text;
const contents = {
    style: read("map.css").replace("{{font}}", font.toString("base64")),
    sample: JSON.stringify(text).replaceAll("<", "\\u003c"),
    app: app.replace(/<\/script/gi, "<\\/script"),
    license: read("node_modules/@fontsource-variable/manrope/LICENSE").replaceAll("<", "&lt;")
};
const html = read("map.html").replace(/{{(\w+)}}/g, (_, key) => contents[key]);
fs.mkdirSync(path.dirname(output), { recursive: true });
fs.writeFileSync(output, html);
console.log(output);