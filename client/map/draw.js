const palette = getComputedStyle(document.documentElement);
const color = name => palette.getPropertyValue(`--${name}`).trim();
const colors = Object.fromEntries(["track", "signal", "junction", "model", "lever", "accent"].map(key => [key, color(key)]));

export function bounds(rails) {
    let left = Infinity, right = -Infinity, top = Infinity, bottom = -Infinity;
    for (const rail of rails) {
        for (const point of [rail.start, rail.control, rail.end]) {
            left = Math.min(left, point.x);
            right = Math.max(right, point.x);
            top = Math.min(top, point.y);
            bottom = Math.max(bottom, point.y);
        }
    }
    return { x: (left + right) / 2, y: (top + bottom) / 2, width: right - left, height: bottom - top };
}

function contextFor(canvas) {
    const ratio = Math.min(3, window.devicePixelRatio || 1);
    const width = canvas.clientWidth, height = canvas.clientHeight;
    if (canvas.width !== Math.round(width * ratio) || canvas.height !== Math.round(height * ratio)) {
        canvas.width = Math.round(width * ratio);
        canvas.height = Math.round(height * ratio);
    }
    const context = canvas.getContext("2d");
    context.setTransform(ratio, 0, 0, ratio, 0, 0);
    context.clearRect(0, 0, width, height);
    context.lineCap = "round";
    context.lineJoin = "round";
    return context;
}

function trace(path, rail, transform) {
    path.moveTo(transform.applyX(rail.start.x), transform.applyY(rail.start.y));
    path.quadraticCurveTo(transform.applyX(rail.control.x), transform.applyY(rail.control.y),
        transform.applyX(rail.end.x), transform.applyY(rail.end.y));
}

export function drawOverview(canvas, route, transform, viewport) {
    const context = contextFor(canvas);
    const line = new Path2D();
    for (const rail of route.tracks) {
        if (rail.shownOnMap !== false) trace(line, rail, transform);
    }
    context.lineWidth = 1.65;
    context.strokeStyle = colors.track;
    context.stroke(line);
    const width = Math.max(11, viewport.width * transform.k);
    const height = Math.max(11, viewport.height * transform.k);
    const left = transform.applyX(viewport.x) - width / 2;
    const top = transform.applyY(viewport.y) - height / 2;
    context.fillStyle = "#007d7228";
    context.strokeStyle = colors.accent;
    context.fillRect(left, top, width, height);
    context.strokeRect(left, top, width, height);
}

function grid(context, transform, route, showTiles) {
    const width = context.canvas.clientWidth, height = context.canvas.clientHeight;
    const spacing = 2 ** Math.ceil(Math.log2(22 / transform.k)) * transform.k;
    context.fillStyle = "#38626122";
    for (let left = transform.x % spacing; left < width; left += spacing) {
        for (let top = transform.y % spacing; top < height; top += spacing) {
            context.fillRect(Math.round(left), Math.round(top), 1, 1);
        }
    }
    if (!showTiles) return;
    const size = transform.k * 100000;
    context.strokeStyle = "#21897788";
    context.setLineDash([5, 5]);
    context.fillStyle = "#548379";
    context.font = "650 12px Manrope, sans-serif";
    context.textBaseline = "top";
    for (const tile of route.groups.tile) {
        if (tile.gridX === undefined || tile.gridY === undefined) continue;
        const left = transform.applyX((tile.gridX - 0.5) * 100000);
        const top = transform.applyY((tile.gridY - 0.5) * 100000);
        context.strokeRect(left, top, size, size);
        if (size > 100) context.fillText(`${tile.gridX}, ${tile.gridY}`, left + 8, top + 7);
    }
    context.setLineDash([]);
}

function symbol(context, point, kind, active) {
    const size = active ? 7 : 5;
    const { x, y } = point;
    if (active) {
        context.beginPath();
        context.arc(x, y, 11, 0, Math.PI * 2);
        context.strokeStyle = colors.accent;
        context.lineWidth = 2;
        context.stroke();
    }
    context.beginPath();
    if (kind === "signal") {
        context.arc(x, y, size, 0, Math.PI * 2);
    } else if (kind === "junction") {
        context.moveTo(x, y - size - 1);
        context.lineTo(x + size + 1, y);
        context.lineTo(x, y + size + 1);
        context.lineTo(x - size - 1, y);
    } else if (kind === "model") {
        context.moveTo(x, y - size - 1);
        context.lineTo(x + size + 1, y + size);
        context.lineTo(x - size - 1, y + size);
    } else {
        context.rect(x - size, y - size, size * 2, size * 2);
    }
    context.closePath();
    context.strokeStyle = "white";
    context.lineWidth = 2.5;
    context.stroke();
    context.fillStyle = colors[kind];
    context.fill();
    if (kind === "signal" || kind === "lever") {
        context.beginPath();
        if (kind === "signal") context.arc(x, y, size - 2.5, 0, Math.PI * 2);
        else context.rect(x - 3, y - 3, 6, 6);
        context.fillStyle = "white";
        context.fill();
    }
}

function overlaps(first, second) {
    return first.left < second.right + 3 && first.right > second.left - 3 &&
        first.top < second.bottom + 3 && first.bottom > second.top - 3;
}

function labels(context, points, reserved, selected) {
    context.font = '750 12px Manrope, "Microsoft YaHei UI", sans-serif';
    context.textBaseline = "middle";
    const hits = [];
    const used = points.map(({ x, y }) => ({ left: x - 5, right: x + 5, top: y - 5, bottom: y + 5 }));
    used.push(...reserved);
    const signals = points.filter(point => point.entry.kind === "signal" && point.entry.item.number);
    signals.sort((first, second) => Number(second.entry === selected) - Number(first.entry === selected));
    for (const point of signals) {
        const { x, y, entry } = point;
        const text = entry.item.number;
        const width = context.measureText(text).width + 13;
        for (const [dx, dy] of [[0,-25], [0,25], [width/2+12,-18], [width/2+12,18], [-width/2-12,-18], [-width/2-12,18], [0,-45], [0,45]]) {
            const box = { left: x + dx - width/2, right: x + dx + width/2, top: y + dy - 10, bottom: y + dy + 10, entry };
            if (box.left < 6 || box.right > context.canvas.clientWidth - 6 || box.top < 6 ||
                box.bottom > context.canvas.clientHeight - 6 || used.some(other => overlaps(box, other))) continue;
            context.strokeStyle = "#5485a4";
            context.lineWidth = 1;
            context.beginPath();
            context.moveTo(x, y);
            context.lineTo(x + dx, y + dy);
            context.stroke();
            context.beginPath();
            context.roundRect(box.left, box.top, width, 20, 4);
            context.fillStyle = entry === selected ? colors.signal : "#fffffffa";
            context.fill();
            context.strokeStyle = "#b6cedc";
            context.stroke();
            context.fillStyle = entry === selected ? "white" : "#005da1";
            context.fillText(text, box.left + 6.5, y + dy + 0.5);
            used.push(box);
            hits.push(box);
            break;
        }
    }
    return hits;
}

export function drawPlot(canvas, route, transform, layers, selected, reserved) {
    const context = contextFor(canvas);
    const width = canvas.clientWidth, height = canvas.clientHeight;
    grid(context, transform, route, layers.grid);
    const paths = [], points = [], usedCells = new Set();
    const regular = new Path2D(), hidden = new Path2D();
    const detail = transform.k >= 0.0017;
    const weight = Math.min(3.5, 1.25 + transform.k * 44);
    const left = transform.invertX(-8), top = transform.invertY(-8);
    const right = transform.invertX(width + 8), bottom = transform.invertY(height + 8);
    const highlight = new Set();
    if (selected?.item.ribbonId) highlight.add(selected.item.ribbonId);
    for (const port of Object.values(selected?.item.ports ?? {})) highlight.add(port.ribbonId);
    if (layers.track) {
        for (const rail of route.tracks) {
            if (!layers.hidden && rail.shownOnMap === false) continue;
            const { start, control, end } = rail;
            if (Math.max(start.x, control.x, end.x) < left || Math.min(start.x, control.x, end.x) > right ||
                Math.max(start.y, control.y, end.y) < top || Math.min(start.y, control.y, end.y) > bottom) continue;
            const path = new Path2D();
            trace(path, rail, transform);
            (rail.shownOnMap === false ? hidden : regular).addPath(path);
            paths.push({ rail, path });
        }
        context.strokeStyle = "#8b9e9f";
        context.setLineDash([4, 4]);
        context.lineWidth = weight;
        context.stroke(hidden);
        context.setLineDash([]);
        context.lineWidth = weight + 2.5;
        context.strokeStyle = "#fff";
        context.stroke(regular);
        context.lineWidth = weight;
        context.strokeStyle = colors.track;
        context.stroke(regular);
        if (selected) {
            context.strokeStyle = colors.accent;
            context.lineWidth = weight + 2;
            for (const { rail, path } of paths) {
                if (selected.item === rail || highlight.has(rail.id)) context.stroke(path);
            }
        }
    }
    for (const entry of route.markers) {
        if (!layers[entry.kind] || (entry.item.hidden && !layers.hidden)) continue;
        const position = entry.position;
        if (position.x < left || position.x > right || position.y < top || position.y > bottom) continue;
        const x = transform.applyX(position.x), y = transform.applyY(position.y);
        const cell = `${entry.kind}:${Math.floor(x / 11)}:${Math.floor(y / 11)}`;
        if (!detail && entry !== selected && usedCells.has(cell)) continue;
        usedCells.add(cell);
        points.push({ x, y, entry });
    }
    const boxes = layers.labels && transform.k >= 0.004 ? labels(context, points, reserved, selected) : [];
    for (const point of points) {
        if (point.entry === selected) continue;
        if (detail) symbol(context, point, point.entry.kind, false);
        else {
            context.fillStyle = colors[point.entry.kind];
            context.fillRect(point.x - 1.8, point.y - 1.8, 3.6, 3.6);
        }
    }
    for (const point of points) {
        if (point.entry === selected) symbol(context, point, point.entry.kind, true);
    }

    function pick(x, y, includeTrack, tolerance) {
        const label = boxes.find(box => x >= box.left && x <= box.right && y >= box.top && y <= box.bottom);
        if (label) return label.entry;
        let match, best = tolerance;
        for (const point of points) {
            const distance = Math.hypot(x - point.x, y - point.y);
            if (distance <= best) {
                match = point.entry;
                best = distance;
            }
        }
        if (match || !includeTrack) return match;
        context.save();
        context.resetTransform();
        context.lineWidth = tolerance;
        const hit = paths.find(({ path }) => context.isPointInStroke(path, x, y));
        context.restore();
        return hit && route.trackIndex.get(hit.rail.id);
    }
    return { pick, rails: paths.length, markers: points.length };
}