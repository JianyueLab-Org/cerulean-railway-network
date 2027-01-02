import { select } from "d3-selection";
import { zoom, zoomIdentity } from "d3-zoom";
import { createIcons, PanelLeft, RailSymbol, FolderOpen, Layers, ListChecks, Search,
    LocateFixed, Scan, Plus, Minus, X, MapPin, Route } from "lucide";
import readRouteCapture from "./route.js";
import { bounds, drawPlot, drawOverview } from "./draw.js";

createIcons({ icons: { PanelLeft, RailSymbol, FolderOpen, Layers, ListChecks, Search,
    LocateFixed, Scan, Plus, Minus, X, MapPin, Route } });
const element = id => document.getElementById(id);
const plot = element("plot"), overview = element("overview");
const narrow = matchMedia("(max-width: 850px)");
const format = value => value.toLocaleString("en-US");
const short = id => id.slice(0, 8);
const metre = value => (value / 100).toFixed(1);
const tileName = tile => tile?.gridX === undefined ? "-" : `${tile.gridX}, ${tile.gridY}`;
const names = { track: "轨道", junction: "道岔与交叉", signal: "逻辑信号", labels: "信号编号", model: "信号实体",
    lever: "扳道器", grid: "瓦片网格", hidden: "地图隐藏项" };
const layers = { track: true, junction: true, signal: true, labels: true, model: false, lever: false, grid: false, hidden: false };
const locations = [
    { name: "亚琛", x: -7681500, y: -1323500 },
    { name: "迪伦", x: -4880000, y: -1704000 },
    { name: "科隆", x: -1563000, y: -3172000 }
];
const kolnRoute = "/KolnAachen/Map/KolnAachenMap";
let route, transform = zoomIdentity, overviewTransform, selection, drawing, frame, errorTimer;

function make(tag, text, className) {
    const item = document.createElement(tag);
    if (text !== undefined) item.textContent = text;
    if (className) item.className = className;
    return item;
}

function fields(entries) {
    const list = make("dl");
    for (const [name, value] of entries) {
        const line = make("div");
        line.append(make("dt", name), make("dd", value));
        list.append(line);
    }
    return list;
}

function indexRoute(data) {
    const { groups, tracks, ids, manifest } = data;
    const markers = [], items = [], trackIndex = new Map();
    for (const rail of tracks) {
        const position = { x: (rail.start.x + rail.end.x) / 2, y: (rail.start.y + rail.end.y) / 2 };
        const entry = { item: rail, kind: "track", label: short(rail.id), position };
        trackIndex.set(rail.id, entry);
    }
    for (const junction of groups.junction) {
        if (!junction.nodes) continue;
        const label = `${junction.class.replace(/^Network|Junction$/g, "")} · ${short(junction.id)}`;
        const nodes = junction.nodes.map(node => ({ kind: "junction", item: junction, label, position: node.position }));
        markers.push(...nodes);
        items.push(nodes[0]);
    }
    for (const signal of groups.signal) {
        if (!signal.position) continue;
        const label = signal.number || `未编号 · ${short(signal.id)}`;
        const entry = { kind: "signal", item: signal, label, position: signal.position };
        markers.push(entry);
        items.push(entry);
    }
    for (const model of groups.signalModel) {
        const item = ids.signal.get(model.signalId);
        if (item) markers.push({ kind: "model", item, label: item.number || short(item.id), position: model.position, model });
    }
    for (const lever of groups.lever) {
        const item = ids.junction.get(lever.junctionId);
        if (!item) continue;
        const entry = { kind: "lever", item, label: lever.actorName || short(item.id), position: lever.position, lever };
        markers.push(entry);
        items.push(entry);
    }
    const isKoln = manifest.routeId === kolnRoute;
    const corridor = data.components.largest.filter(rail => rail.shownOnMap !== false);
    const extent = bounds(corridor.length ? corridor : tracks);
    const places = isKoln ? locations.filter(place => tracks.some(rail =>
        Math.hypot(rail.start.x - place.x, rail.start.y - place.y) < 50000)) : [];
    return { ...data, markers, items, trackIndex, extent, places, isKoln, all: bounds(tracks) };
}

const interaction = zoom().scaleExtent([0.000002, 0.35]).clickDistance(4).on("zoom", event => {
    transform = event.transform;
    element("hover").hidden = true;
    redraw();
});
const map = select(plot).call(interaction);

function centered(canvas, center, scale) {
    return zoomIdentity.translate(canvas.clientWidth / 2, canvas.clientHeight / 2).scale(scale).translate(-center.x, -center.y);
}

function fitScale(canvas, area, margin) {
    const width = Math.max(30, canvas.clientWidth - margin * 2);
    const height = Math.max(30, canvas.clientHeight - margin * 2);
    return Math.min(0.15, width / Math.max(1, area.width), height / Math.max(1, area.height));
}

function focusAt(position, scale) {
    map.call(interaction.transform, centered(plot, position, Math.min(0.35, Math.max(0.000002, scale))));
}

function regionAt(center) {
    return route.places.find(place => Math.hypot(place.x - center.x, place.y - center.y) < 140000);
}

function redraw() {
    if (!route || frame) return;
    frame = requestAnimationFrame(() => {
        frame = null;
        const rect = plot.getBoundingClientRect();
        const reserved = [document.querySelector(".lookup"), element("tools"), element("inspector"), element("scale")]
            .filter(item => !item.hidden).map(item => {
                const bounds = item.getBoundingClientRect();
                return { left: bounds.left - rect.left, right: bounds.right - rect.left,
                    top: bounds.top - rect.top, bottom: bounds.bottom - rect.top };
            });
        drawing = drawPlot(plot, route, transform, layers, selection, reserved);
        const center = { x: transform.invertX(rect.width / 2), y: transform.invertY(rect.height / 2) };
        const place = regionAt(center);
        element("region").textContent = place ? place.name : `瓦片 ${Math.round(center.x / 100000)}, ${Math.round(center.y / 100000)}`;
        element("visible").textContent = `视口内 ${format(drawing.rails)} 段轨道 · ${format(drawing.markers)} 个标记`;
        for (const button of element("places").children) button.setAttribute("aria-pressed", button.textContent === place?.name);
        if (overview.clientWidth) {
            overviewTransform = centered(overview, route.extent, fitScale(overview, route.extent, 10));
            drawOverview(overview, route, overviewTransform, { ...center, width: rect.width / transform.k, height: rect.height / transform.k });
        }
        coordinates(center.x, center.y);
        const target = 100 / (transform.k * 100);
        const unit = 10 ** Math.floor(Math.log10(target));
        const length = [5, 2, 1].find(step => step * unit <= target) * unit;
        element("scale").firstElementChild.textContent = length >= 1000 ? `${length / 1000} km` : `${length} m`;
        element("scale").lastElementChild.style.width = `${length * 100 * transform.k}px`;
        element("plus").disabled = transform.k >= 0.35;
        element("minus").disabled = transform.k <= 0.000002;
    });
}

function coordinates(x, y) {
    element("coords").textContent = `X ${metre(x)} m   ·   Y ${metre(y)} m`;
}

function panel(show) {
    element("panel").hidden = !show;
    element("panel-toggle").setAttribute("aria-expanded", show);
    redraw();
}
panel(!narrow.matches);
narrow.onchange = () => panel(!narrow.matches);
element("panel-toggle").onclick = () => panel(element("panel").hidden);
for (const button of document.querySelectorAll("[data-view]")) {
    button.onclick = () => {
        for (const tab of document.querySelectorAll("[data-view]")) {
            tab.setAttribute("aria-pressed", tab === button);
            element(tab.dataset.view).hidden = tab !== button;
        }
        redraw();
    };
}
let previousWidth = 0, previousHeight = 0;
new ResizeObserver(() => {
    if (route && previousWidth && previousHeight) {
        focusAt({ x: transform.invertX(previousWidth / 2), y: transform.invertY(previousHeight / 2) }, transform.k);
    }
    previousWidth = plot.clientWidth;
    previousHeight = plot.clientHeight;
    redraw();
}).observe(plot);
new ResizeObserver(redraw).observe(overview);

function swatch(kind) {
    const mark = make("span", kind === "labels" ? "Aa" : "", `swatch ${kind}`);
    mark.style.setProperty("--color", `var(--${kind}, var(--muted))`);
    mark.setAttribute("aria-hidden", "true");
    return mark;
}

function showLayers() {
    const { groups } = route;
    const counts = { track: groups.ribbon.length, signal: groups.signal.length, junction: groups.junction.length,
        model: groups.signalModel.length, lever: groups.lever.length, grid: groups.tile.length,
        hidden: groups.ribbon.filter(item => item.shownOnMap === false).length + groups.signal.filter(item => item.hidden).length };
    const controls = element("switches");
    controls.replaceChildren();
    for (const [kind, name] of Object.entries(names)) {
        const label = make("label", undefined, "layer");
        const toggle = make("input");
        toggle.type = "checkbox";
        toggle.checked = layers[kind];
        toggle.setAttribute("aria-label", name);
        toggle.onchange = () => {
            layers[kind] = toggle.checked;
            if (selection && (!layers[selection.kind] || (!layers.hidden && (selection.item.hidden || selection.item.shownOnMap === false)))) inspect(null);
            redraw();
        };
        label.append(swatch(kind), make("span", name), make("small", counts[kind] === undefined ? "" : format(counts[kind])), toggle);
        controls.append(label);
    }
}

function result(entry, trail) {
    const button = make("button", undefined, "result");
    button.append(swatch(entry.kind), make("span", entry.label), make("small", trail));
    button.onclick = () => {
        if (!entry.position) return;
        layers[entry.kind] = true;
        if (entry.item.hidden || entry.item.shownOnMap === false) layers.hidden = true;
        showLayers();
        if (narrow.matches) panel(false);
        clearSearch();
        focusAt(entry.position, Math.max(transform.k, 0.023));
        inspect(entry);
    };
    return button;
}

function showAudit() {
    const { audit, missing, tracks, groups, items } = route;
    const target = element("audit");
    target.replaceChildren();
    function section(title, entries) {
        const block = make("section");
        block.append(make("h2", title), fields(entries));
        target.append(block);
        return block;
    }
    section("文件与关联", [["记录格式", "v1 · 通过"], ["重复标识", 0], ["缺少引用", missing.size],
        ["可绘制轨段", `${format(tracks.length)} / ${format(groups.ribbon.length)}`], ["未定位设备", audit.unplaced],
        ["端点匹配", `${format(audit.portCount - audit.unverifiedPorts)} / ${format(audit.portCount)}`]]);
    section("可绘轨段连通性", [["连通分量", route.components.count], ["最大分量轨段数", format(route.components.largest.length)],
        ["未连接节点", route.components.unusedNodes]]);
    const byClass = new Map();
    for (const item of audit.noPorts) byClass.set(item.class, (byClass.get(item.class) || 0) + 1);
    section(`无端口定义 · ${audit.noPorts.length}`, [...byClass].map(([name, count]) => [name.replace(/^Network|Junction$/g, ""), count]));
    const deltas = audit.offsets;
    const mid = Math.floor(deltas.length / 2);
    const median = deltas.length ? (deltas[mid].metres + deltas[Math.floor((deltas.length - 1) / 2)].metres) / 2 : null;
    const differences = deltas.filter(item => item.metres > 1);
    const errors = section("信号与实体", [["空编号", audit.unnamed], ["同号额外记录", audit.repeated], ["实体对照数", deltas.length],
        ["平面偏差中位数", median === null ? "-" : `${median.toFixed(3)} m`], ["偏差超过 1 m", differences.length]]);
    for (const { signal, metres } of differences) {
        const entry = items.find(candidate => candidate.item === signal);
        const button = result(entry, `${metres.toFixed(2)} m`);
        button.addEventListener("click", () => { layers.model = true; showLayers(); redraw(); });
        errors.append(button);
    }
    section("采集器诊断", Object.entries(route.summary.issues));
}

function inspect(entry) {
    selection = entry;
    element("inspector").hidden = !entry;
    redraw();
    if (!entry) return;
    const { item, position, label, kind } = entry;
    const entries = [["类型", names[kind]]];
    if (item.kind === "signal") {
        entries.push(["信号编号", item.number || "未编号"], ["所属轨段", short(item.ribbonId)],
            ["沿轨比例", item.location.toFixed(5)], ["方向原值", item.bidirectional ? "双向" : item.direction ?? "-"],
            ["进路数", item.routeCount ?? "-"], ["实体数", item.models?.length || 0]);
        const delta = route.audit.offsets.find(row => row.signal === item);
        if (delta) entries.push(["平面偏差", `${delta.metres.toFixed(3)} m`]);
    } else if (item.kind === "junction") {
        entries.push(["关联节点", item.nodes?.length || 0], ["连接端口", Object.keys(item.ports).length || "未采集"],
            ["扳道器", item.levers?.length || 0]);
        if (entry.lever) entries.push(["档位数", entry.lever.stateCount ?? "-"]);
    } else {
        entries.push(["轨段长度", `${metre(item.lengthCm)} m`], ["起点", short(item.startNodeId)], ["终点", short(item.endNodeId)]);
    }
    if (item.tileId) entries.push(["所属瓦片", tileName(route.ids.tile.get(item.tileId))]);
    if (kind !== "track") entries.push(["位置 (m)", `${metre(position.x)}, ${metre(position.y)}`]);
    entries.push(["ID", item.id]);
    element("detail").replaceChildren(make("h2", label), fields(entries));
}

const query = element("query"), results = element("results");
function clearSearch() {
    results.hidden = true;
    query.value = "";
}
function search() {
    const term = query.value.trim().toLowerCase();
    results.replaceChildren();
    results.hidden = !route || !term;
    if (results.hidden) return;
    const matches = route.items.filter(entry => entry.label.toLowerCase().includes(term) || entry.item.id.toLowerCase().includes(term));
    for (const entry of route.trackIndex.values()) {
        if (term.length >= 4 && entry.item.id.toLowerCase().includes(term)) matches.push(entry);
    }
    matches.sort((left, right) => Number(right.label.toLowerCase() === term) - Number(left.label.toLowerCase() === term));
    if (!matches.length) results.append(make("div", "未找到匹配设备"));
    for (const entry of matches.slice(0, 80)) results.append(result(entry, short(entry.item.id)));
}
query.oninput = query.onfocus = search;
query.onkeydown = event => {
    if (event.key === "Enter") results.querySelector("button")?.click();
};
document.addEventListener("keydown", event => {
    if (event.key !== "Escape") return;
    if (!results.hidden) clearSearch();
    else if (narrow.matches && !element("panel").hidden) panel(false);
    else inspect(null);
});
document.addEventListener("pointerdown", event => {
    if (!event.target.closest(".lookup")) results.hidden = true;
    if (narrow.matches && event.target.closest("#surface")) panel(false);
});
element("dismiss").onclick = () => inspect(null);
plot.onclick = event => {
    if (!drawing) return;
    inspect(drawing.pick(event.offsetX, event.offsetY, true, narrow.matches ? 15 : 9));
};
plot.onpointermove = event => {
    if (!drawing || event.buttons || event.pointerType !== "mouse") return;
    const x = event.offsetX, y = event.offsetY;
    coordinates(transform.invertX(x), transform.invertY(y));
    const entry = drawing.pick(x, y, false, 8);
    const hover = element("hover");
    hover.hidden = !entry;
    plot.style.cursor = entry ? "pointer" : "";
    if (!entry) return;
    hover.textContent = `${names[entry.kind]} · ${entry.label}`;
    hover.style.left = `${Math.min(plot.clientWidth - hover.offsetWidth - 6, x + 12)}px`;
    hover.style.top = `${Math.max(5, y - hover.offsetHeight - 12)}px`;
};
plot.onpointerleave = () => { element("hover").hidden = true; };
overview.onclick = event => {
    if (!route || !overviewTransform) return;
    const position = { x: overviewTransform.invertX(event.offsetX), y: overviewTransform.invertY(event.offsetY) };
    let nearest = null, distance = Infinity;
    for (const rail of route.tracks) {
        if (rail.shownOnMap === false) continue;
        const separation = Math.hypot(position.x - rail.start.x, position.y - rail.start.y);
        if (separation < distance) { distance = separation; nearest = rail.start; }
    }
    if (nearest) goTo(nearest);
};

function goTo(position) {
    if (narrow.matches) panel(false);
    inspect(null);
    focusAt(position, Math.max(0.007, Math.min(plot.clientWidth / 83000, plot.clientHeight / 46500)));
}
function home() {
    if (!route) return;
    if (route.places.length) goTo(route.places[0]);
    else {
        inspect(null);
        focusAt(route.extent, fitScale(plot, route.extent, 54));
    }
}
element("home").onclick = home;
element("corridor").onclick = () => {
    if (!route) return;
    inspect(null);
    focusAt(route.extent, fitScale(plot, route.extent, 56));
};
element("fit").onclick = () => {
    if (!route) return;
    inspect(null);
    focusAt(route.all, fitScale(plot, route.all, 56));
};
element("plus").onclick = () => map.call(interaction.scaleBy, 1.65);
element("minus").onclick = () => map.call(interaction.scaleBy, 1 / 1.65);

function load(text) {
    route = indexRoute(readRouteCapture(text));
    const { groups, audit, manifest } = route;
    layers.track = true;
    layers.hidden = route.tracks.every(rail => rail.shownOnMap === false);
    const title = route.isKoln ? "Köln – Aachen" : manifest.routeId.split("/").at(-1);
    element("title").textContent = title;
    document.title = `${title} · CRN 线路地图`;
    element("length").textContent = audit.lengthKm.toFixed(2);
    element("tile-count").textContent = groups.tile.length;
    element("capture").replaceChildren(...fields([["采集时间 UTC", manifest.capturedAtUtc.slice(0, 19).replace("T", " ")],
        ["轨道节点", format(groups.node.length)], ["来源", manifest.routeId]]).children);
    const places = element("places");
    places.replaceChildren();
    for (const place of route.places) {
        const button = make("button", place.name);
        button.onclick = () => goTo(place);
        places.append(button);
    }
    showLayers();
    showAudit();
    element("empty").hidden = element("error").hidden = true;
    clearSearch();
    home();
}

function reportError(error) {
    const box = element("error");
    box.hidden = false;
    box.textContent = error.message;
    clearTimeout(errorTimer);
    errorTimer = setTimeout(() => { box.hidden = true; }, 7000);
}
const file = element("file");
element("open").onclick = element("load").onclick = () => file.click();
file.onchange = async () => {
    const selected = file.files[0];
    if (!selected) return;
    try {
        if (/\.part$/i.test(selected.name)) throw new Error("不能打开未完成的 .part 文件");
        load(await selected.text());
    } catch (error) {
        reportError(error);
    } finally {
        file.value = "";
    }
};
const sample = JSON.parse(element("sample").textContent);
if (sample) {
    try { load(sample); } catch (error) { reportError(error); }
}