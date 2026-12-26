// Single source of the app icon: one display list of polylines drives the PNG masters,
// both SVG assets and the two Swift renderers, so they cannot drift apart.
// Usage: clack run scripts/render-icon.cl                         regenerate every asset
//        clack run scripts/render-icon.cl -- OUTPUT.png [16|32|64|1024]
// Design space is 1024x1024, y down. Size classes: 2 = 128px and up, 1 = 17-64px, 0 = 16px.

struct Stop { at: f64, hex: u32, a: f64 }
// width 0 fills the closed path, otherwise it is stroked with round joins.
// radius > 0 is a radial paint centred on (x1,y1); otherwise linear from (x1,y1) to (x2,y2).
struct Layer { shape: usize, width: f64, x1: f64, y1: f64, x2: f64, y2: f64, radius: f64, stops: Vec<Stop> }
struct Icon { shapes: Vec<Vec<f64>>, layers: Vec<Layer>, open: Vec<usize> }

fn s(at: f64, hex: u32, a: f64) -> Stop { Stop { at: at, hex: hex, a: a } }
fn solid(shape: usize, width: f64, hex: u32, a: f64) -> Layer {
    Layer { shape: shape, width: width, x1: 0.0, y1: 0.0, x2: 0.0, y2: 1024.0, radius: 0.0, stops: vec![s(0.0, hex, a), s(1.0, hex, a)] }
}
fn linear(shape: usize, width: f64, x1: f64, y1: f64, x2: f64, y2: f64, stops: Vec<Stop>) -> Layer {
    Layer { shape: shape, width: width, x1: x1, y1: y1, x2: x2, y2: y2, radius: 0.0, stops: stops }
}
fn radial(shape: usize, x: f64, y: f64, radius: f64, stops: Vec<Stop>) -> Layer {
    Layer { shape: shape, width: 0.0, x1: x, y1: y, x2: x, y2: y, radius: radius, stops: stops }
}

fn tenth(v: f64) -> f64 { (v * 10.0).round() / 10.0 }

// n=5 superellipse tile, half-extent 412.
fn tile() -> Vec<f64> {
    let mut p: Vec<f64> = Vec::new();
    for i in 0..180 {
        let angle = i as f64 * std::f64::consts::PI / 90.0;
        let c = angle.cos();
        let n = angle.sin();
        p.push(tenth(512.0 + 412.0 * c.abs().powf(0.4) * if c < 0.0 { -1.0 } else { 1.0 }));
        p.push(tenth(512.0 + 412.0 * n.abs().powf(0.4) * if n < 0.0 { -1.0 } else { 1.0 }));
    }
    p
}

fn quad(p: &mut Vec<f64>, ax: f64, ay: f64, cx: f64, cy: f64, bx: f64, by: f64) {
    for i in 0..9 {
        let t = i as f64 / 8.0;
        let m = 1.0 - t;
        p.push(tenth(m * m * ax + 2.0 * m * t * cx + t * t * bx));
        p.push(tenth(m * m * ay + 2.0 * m * t * cy + t * t * by));
    }
}

// Machined corner bracket, concentric with the tile. corner 0..3 mirrors the top-left one.
fn bracket_core(corner: usize, w: f64, arm: f64) -> Vec<f64> {
    let o = 204.0 + w * 0.3;
    // Lit from above on every corner: bottom arms carry the sheen on their inner face.
    let oy = if corner >= 2 { 204.0 + w * 0.74 } else { o };
    let r = 82.0 - w * 0.3;
    let end = 204.0 + arm - 14.0;
    let mut p: Vec<f64> = vec![end, oy];
    quad(&mut p, o + r, oy, o, oy, o, oy + r);
    p.push(o);
    p.push(end);
    for i in 0..(p.len() / 2) {
        if corner == 1 || corner == 3 { p[2 * i] = 1024.0 - p[2 * i]; }
        if corner >= 2 { p[2 * i + 1] = 1024.0 - p[2 * i + 1]; }
    }
    p
}

fn bracket(corner: usize, w: f64, arm: f64) -> Vec<f64> {
    let o = 204.0;
    let r = 82.0;
    let e = 6.0;
    let end = o + arm;
    let mut p: Vec<f64> = Vec::new();
    quad(&mut p, o, o + r, o, o, o + r, o);
    quad(&mut p, end - e, o, end, o, end, o + e);
    quad(&mut p, end, o + w - e, end, o + w, end - e, o + w);
    quad(&mut p, o + r, o + w, o + w, o + w, o + w, o + r);
    quad(&mut p, o + w, end - e, o + w, end, o + w - e, end);
    quad(&mut p, o + e, end, o, end, o, end - e);
    for i in 0..(p.len() / 2) {
        if corner == 1 || corner == 3 { p[2 * i] = 1024.0 - p[2 * i]; }
        if corner >= 2 { p[2 * i + 1] = 1024.0 - p[2 * i + 1]; }
    }
    p
}

// Pointer coordinates: u runs from the tip down an axis 30 degrees off vertical, v is to its right.
// Stem sides and crease are parallel to that axis, so the crease splits the tail exactly in half.
fn pointer(tx: f64, ty: f64, k: f64, uv: &Vec<f64>) -> Vec<f64> {
    let mut p: Vec<f64> = Vec::new();
    for i in 0..(uv.len() / 2) {
        let u = uv[2 * i] * k;
        let v = uv[2 * i + 1] * k;
        p.push(tenth(tx + u * 0.5 + v * 0.8660254));
        p.push(tenth(ty + u * 0.8660254 - v * 0.5));
    }
    p
}

// Micro-fillet on every vertex: trim both edges by 6 units and bridge them with a quadratic.
fn soften(p: &Vec<f64>) -> Vec<f64> {
    let n = p.len() / 2;
    let mut out: Vec<f64> = Vec::new();
    for i in 0..n {
        let h = (i + n - 1) % n;
        let j = (i + 1) % n;
        let x = p[2 * i];
        let y = p[2 * i + 1];
        let back = (p[2 * h] - x).hypot(p[2 * h + 1] - y);
        let next = (p[2 * j] - x).hypot(p[2 * j + 1] - y);
        let a = (6.0 / back).min(0.4);
        let b = (6.0 / next).min(0.4);
        quad(&mut out, x + (p[2 * h] - x) * a, y + (p[2 * h + 1] - y) * a, x, y, x + (p[2 * j] - x) * b, y + (p[2 * j + 1] - y) * b);
    }
    out
}

fn icon(class: i64) -> Icon {
    let k = if class == 0 { 1.38 } else if class == 1 { 1.04 } else { 0.98 };
    let tx = if class == 0 { 328.0 } else if class == 1 { 366.0 } else { 374.0 };
    let ty = if class == 0 { 246.0 } else if class == 1 { 308.0 } else { 315.0 };
    let notch = if class == 0 { 236.0 } else { 300.0 };
    let half = if class == 0 { 44.0 } else if class == 1 { 44.0 } else { 39.0 };
    let cursor = pointer(tx, ty, k, &vec![0.0, 0.0, 354.0, 150.0, notch, half, 438.0, half, 438.0, -half, notch, -half, 354.0, -150.0]);
    let facet = pointer(tx, ty, k, &vec![0.0, 0.0, 354.0, 150.0, notch, half, 438.0, half, 438.0, 0.0]);
    let edge = pointer(tx, ty, k, &vec![351.0, -147.0, 9.0, 0.0, 351.0, 147.0]);
    let crease = pointer(tx, ty, k, &vec![6.0, 0.0, 418.0, 0.0]);
    let mut shapes: Vec<Vec<f64>> = vec![tile(), soften(&cursor), soften(&facet), edge, crease];
    let mut layers: Vec<Layer> = Vec::new();
    let mut open: Vec<usize> = vec![3, 4];
    layers.push(linear(0, 0.0, 512.0, 100.0, 512.0, 924.0, vec![s(0.0, 0x170D0F, 1.0), s(1.0, 0x0D090B, 1.0)]));
    layers.push(radial(0, 512.0, 512.0, 430.0, vec![s(0.0, 0xFF2A12, 0.32), s(0.4, 0xE8220F, 0.23), s(0.7, 0xC8170A, 0.11), s(1.0, 0xB81208, 0.0)]));
    let rim = if class == 2 { 4.0 } else { 7.0 };
    layers.push(linear(0, rim, 512.0, 100.0, 512.0, 924.0, vec![s(0.0, 0xFF4524, 0.5), s(0.5, 0x9A1A0C, 0.34), s(1.0, 0x7A1208, 0.14)]));

    if class > 0 {
        let w = if class == 1 { 56.0 } else { 40.0 };
        let arm = if class == 1 { 168.0 } else { 160.0 };
        for corner in 0..4 {
            let id = shapes.len();
            shapes.push(bracket(corner, w, arm));
            if class == 2 {
                for g in 0..5 { layers.push(solid(id, 52.0 - 10.0 * g as f64, 0xFF2A12, 0.018 + 0.008 * g as f64)); }
            }
            layers.push(linear(id, 0.0, 204.0, 204.0, 620.0, 820.0, vec![s(0.0, 0xFF3A22, 1.0), s(0.5, 0xE02418, 1.0), s(1.0, 0xB5170D, 1.0)]));
            if class == 2 {
                // Lit core inside each tube, brighter on the top pair.
                let core = shapes.len();
                open.push(core);
                shapes.push(bracket_core(corner, w, arm));
                let a = if corner < 2 { 0.31 } else { 0.15 };
                let cx = if corner == 1 || corner == 3 { 820.0 - 24.0 } else { 204.0 + 24.0 };
                let cy = if corner >= 2 { 820.0 - 24.0 } else { 204.0 + 24.0 };
                for soft in vec![(16.0, 0.3), (10.0, 0.45), (5.0, 0.6)].iter() {
                    layers.push(Layer { shape: core, width: soft.0, x1: cx, y1: cy, x2: cx, y2: cy, radius: arm - 26.0, stops: vec![s(0.0, 0xFF8A6C, a * soft.1 * 1.4), s(0.6, 0xFF8A6C, a * soft.1), s(1.0, 0xFF8A6C, 0.0)] });
                }
            }
        }
    }

    // Phosphor bloom: stacked translucent strokes, identical in every renderer.
    let steps = if class == 2 { 14 } else { 7 };
    let reach = if class == 2 { 112.0 } else if class == 1 { 62.0 } else { 26.0 };
    for i in 0..steps {
        let t = i as f64 / steps as f64;
        layers.push(solid(1, tenth(reach * (1.0 - t) + 6.0), 0xFF2A12, if class == 2 { 0.012 + 0.048 * t * t } else if class == 1 { 0.022 + 0.07 * t * t } else { 0.012 + 0.04 * t * t }));
    }
    layers.push(linear(1, 0.0, tx, ty, tx + 200.0, ty + 400.0, vec![s(0.0, 0xFF7854, 1.0), s(0.3, 0xFF3A1C, 1.0), s(0.65, 0xF82A15, 1.0), s(1.0, if class == 2 { 0xC8180E } else { 0xE62010 }, 1.0)]));
    let shade = if class == 2 { vec![s(0.0, 0xFF3A1E, 1.0), s(0.45, 0xD82110, 1.0), s(1.0, 0x9E1109, 1.0)] } else if class == 1 { vec![s(0.0, 0xFF3A1E, 1.0), s(0.5, 0xF62C16, 1.0), s(1.0, 0xE42412, 1.0)] } else { vec![s(0.0, 0xFF3D1F, 1.0), s(1.0, 0xF02916, 1.0)] };
    layers.push(linear(2, 0.0, tx, ty, tx + 250.0, ty + 380.0, shade));
    if class == 2 {
        layers.push(linear(3, 6.0, tx, ty, tx + 260.0, ty + 330.0, vec![s(0.0, 0xFFA578, 1.0), s(0.5, 0xFF7048, 0.7), s(1.0, 0xFF3B1A, 0.0)]));
        layers.push(linear(4, 4.0, tx, ty, tx + 215.0, ty + 372.0, vec![s(0.0, 0xFFB090, 0.9), s(0.5, 0xFF8464, 0.5), s(1.0, 0xFF5438, 0.0)]));
    }
    if class == 2 {
        // Crisp outer edge on the shaded wing.
        layers.push(linear(3, 3.0, tx, ty, tx + 300.0, ty + 220.0, vec![s(0.0, 0xFF7056, 0.6), s(1.0, 0xFF7056, 0.4)]));
    }
    layers.push(radial(1, tx, ty, 110.0, vec![s(0.0, 0xFFC09C, 0.75), s(0.35, 0xFF9C72, 0.4), s(1.0, 0xFF7854, 0.0)]));
    Icon { shapes: shapes, layers: layers, open: open }
}

fn class_for(size: i64) -> i64 { if size <= 16 { 0 } else if size <= 64 { 1 } else { 2 } }

fn hex6(v: u32) -> String { format!("#{:06X}", v) }

fn path_d(p: &Vec<f64>, closed: bool) -> String {
    let mut d = String::new();
    for i in 0..(p.len() / 2) {
        d.push_str(&format!("{}{} {}", if i == 0 { "M" } else { "L" }, p[2 * i], p[2 * i + 1]));
    }
    if closed { d.push_str("Z"); }
    d
}

// Icon.open lists the stroke-only shapes.
fn svg(ic: &Icon) -> String {
    let mut defs = String::new();
    let mut body = String::new();
    for i in 0..ic.layers.len() {
        let l = &ic.layers[i];
        let flat = l.radius == 0.0 && l.stops.len() == 2 && l.stops[0].hex == l.stops[1].hex && l.stops[0].a == l.stops[1].a;
        let mut paint = format!("url(#p{})", i);
        let mut alpha = 1.0;
        if flat {
            paint = hex6(l.stops[0].hex);
            alpha = l.stops[0].a;
        } else {
            let mut stops = String::new();
            for st in l.stops.iter() {
                stops.push_str(&format!("<stop offset=\"{}\" stop-color=\"{}\" stop-opacity=\"{}\"/>", st.at, hex6(st.hex), st.a));
            }
            if l.radius > 0.0 {
                defs.push_str(&format!("    <radialGradient id=\"p{}\" cx=\"{}\" cy=\"{}\" r=\"{}\" gradientUnits=\"userSpaceOnUse\">{}</radialGradient>\n", i, l.x1, l.y1, l.radius, stops));
            } else {
                defs.push_str(&format!("    <linearGradient id=\"p{}\" x1=\"{}\" y1=\"{}\" x2=\"{}\" y2=\"{}\" gradientUnits=\"userSpaceOnUse\">{}</linearGradient>\n", i, l.x1, l.y1, l.x2, l.y2, stops));
            }
        }
        let d = path_d(&ic.shapes[l.shape], !ic.open.contains(&l.shape));
        if l.width == 0.0 {
            body.push_str(&format!("  <path d=\"{}\" fill=\"{}\" fill-opacity=\"{}\"/>\n", d, paint, alpha));
        } else {
            body.push_str(&format!("  <path d=\"{}\" fill=\"none\" stroke=\"{}\" stroke-opacity=\"{}\" stroke-width=\"{}\" stroke-linejoin=\"round\" stroke-linecap=\"round\"/>\n", d, paint, alpha, l.width));
        }
    }
    format!("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"256\" height=\"256\" viewBox=\"0 0 1024 1024\" role=\"img\" aria-label=\"UltraTerm Computer Use\">\n  <defs>\n{}  </defs>\n{}</svg>\n", defs, body)
}

// Swift source for `drawIcon(pixels:)`, shared verbatim by the iconset script and the app.
fn swift_source() -> String {
    let mut out = String::from("// Generated by scripts/render-icon.cl; edit the display list there.\n");
    out.push_str("private struct IconLayer {\n    let shape: Int\n    let width: CGFloat\n    let from: CGPoint\n    let to: CGPoint\n    let radius: CGFloat\n    let stops: [(CGFloat, UInt32, CGFloat)]\n}\n\n");
    for class in 0..3 {
        let ic = icon(class);
        out.push_str(&format!("private let iconOpen{}: Set<Int> = [{}]\n\n", class, ic.open.iter().map(|v| format!("{}", v)).collect::<Vec<String>>().join(", ")));
        out.push_str(&format!("private let iconShapes{}: [[CGFloat]] = [\n", class));
        for p in ic.shapes.iter() {
            let nums: Vec<String> = p.iter().map(|v| format!("{}", v)).collect();
            out.push_str(&format!("    [{}],\n", nums.join(", ")));
        }
        out.push_str(&format!("]\n\nprivate let iconLayers{}: [IconLayer] = [\n", class));
        for l in ic.layers.iter() {
            let stops: Vec<String> = l.stops.iter().map(|st| format!("({}, 0x{:06X}, {})", st.at, st.hex, st.a)).collect();
            out.push_str(&format!("    IconLayer(shape: {}, width: {}, from: CGPoint(x: {}, y: {}), to: CGPoint(x: {}, y: {}), radius: {}, stops: [{}]),\n", l.shape, l.width, l.x1, l.y1, l.x2, l.y2, l.radius, stops.join(", ")));
        }
        out.push_str("]\n\n");
    }
    out.push_str(r#"/// Draws the icon into the current graphics context, covering 0..<pixels.
private func drawIcon(pixels: CGFloat) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let shapes = pixels <= 16 ? iconShapes0 : (pixels <= 64 ? iconShapes1 : iconShapes2)
    let layers = pixels <= 16 ? iconLayers0 : (pixels <= 64 ? iconLayers1 : iconLayers2)
    let open = pixels <= 16 ? iconOpen0 : (pixels <= 64 ? iconOpen1 : iconOpen2)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    context.saveGState()
    context.translateBy(x: 0, y: pixels)
    context.scaleBy(x: pixels / 1024, y: -pixels / 1024)
    context.setLineJoin(.round)
    context.setLineCap(.round)

    for layer in layers {
        let points = shapes[layer.shape]
        let path = CGMutablePath()
        path.addLines(between: stride(from: 0, to: points.count, by: 2).map { CGPoint(x: points[$0], y: points[$0 + 1]) })
        if !open.contains(layer.shape) { path.closeSubpath() }

        let colors = layer.stops.map { stop in
            CGColor(
                colorSpace: space,
                components: [
                    CGFloat((stop.1 >> 16) & 0xFF) / 255,
                    CGFloat((stop.1 >> 8) & 0xFF) / 255,
                    CGFloat(stop.1 & 0xFF) / 255,
                    stop.2,
                ]
            )!
        }
        let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: layer.stops.map(\.0))!

        context.saveGState()
        context.addPath(path)
        if layer.width > 0 {
            context.setLineWidth(layer.width)
            context.replacePathWithStrokedPath()
        }
        context.clip()
        if layer.radius > 0 {
            context.drawRadialGradient(gradient, startCenter: layer.from, startRadius: 0, endCenter: layer.from, endRadius: layer.radius, options: [.drawsAfterEndLocation])
        } else {
            context.drawLinearGradient(gradient, start: layer.from, end: layer.to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        context.restoreGState()
    }
    context.restoreGState()
}
"#);
    out
}

// Replaces the text between the ICON-BEGIN and ICON-END lines.
fn splice(path: &str, code: &str) {
    let text = std::fs::read_to_string(path).expect("read Swift file");
    let begin = "// ICON-BEGIN\n";
    let end = "// ICON-END\n";
    let a = text.find(begin).expect("ICON-BEGIN marker missing") + begin.len();
    let b = text.find(end).expect("ICON-END marker missing");
    let next = format!("{}{}{}", &text[..a], code, &text[b..]);
    std::fs::write(path, next).expect("write Swift file");
}

// Distance from (x,y) to the polyline, negated inside when `fill` is set.
fn poly(x: f64, y: f64, p: &Vec<f64>, closed: bool, fill: bool) -> f64 {
    let n = p.len() / 2;
    let mut d = 1.0e18;
    let mut inside = false;
    let mut j = if closed { n - 1 } else { 0 };
    let first: usize = if closed { 0 } else { 1 };
    for i in first..n {
        let ax = p[2 * j];
        let ay = p[2 * j + 1];
        let bx = p[2 * i];
        let by = p[2 * i + 1];
        let px = x - ax;
        let py = y - ay;
        let vx = bx - ax;
        let vy = by - ay;
        let len = vx * vx + vy * vy;
        let mut h = 0.0;
        if len > 0.0 { h = (px * vx + py * vy) / len; }
        if h < 0.0 { h = 0.0; }
        if h > 1.0 { h = 1.0; }
        let ex = px - vx * h;
        let ey = py - vy * h;
        let e = ex * ex + ey * ey;
        if e < d { d = e; }
        if (ay > y) != (by > y) && x < ax + (y - ay) / (by - ay) * (bx - ax) { inside = !inside; }
        j = i;
    }
    if fill && inside { -d.sqrt() } else { d.sqrt() }
}

// Supersampled render; samples are blended source-over in sRGB like the vector renderers.
fn render(size: i64) -> Vec<u8> {
    let ic = icon(class_for(size));
    let samples: i64 = if size >= 512 { 2 } else { 4 };
    let n = size * samples;
    let cell = 1024.0 / n as f64;
    let total = (n * n) as usize;
    let mut buf: Vec<f64> = vec![0.0; total * 4];
    for li in 0..ic.layers.len() {
        let l = &ic.layers[li];
        let p = &ic.shapes[l.shape];
        let closed = !ic.open.contains(&l.shape);
        let half = l.width / 2.0;
        let mut x0 = 1024.0;
        let mut y0 = 1024.0;
        let mut x1 = 0.0;
        let mut y1 = 0.0;
        for i in 0..(p.len() / 2) {
            if p[2 * i] < x0 { x0 = p[2 * i]; }
            if p[2 * i] > x1 { x1 = p[2 * i]; }
            if p[2 * i + 1] < y0 { y0 = p[2 * i + 1]; }
            if p[2 * i + 1] > y1 { y1 = p[2 * i + 1]; }
        }
        let cx0 = (((x0 - half) / cell).floor() as i64).max(0);
        let cy0 = (((y0 - half) / cell).floor() as i64).max(0);
        let cx1 = (((x1 + half) / cell).ceil() as i64).min(n - 1);
        let cy1 = (((y1 + half) / cell).ceil() as i64).min(n - 1);
        for py in cy0..(cy1 + 1) {
            let y = (py as f64 + 0.5) * cell;
            for px in cx0..(cx1 + 1) {
                let x = (px as f64 + 0.5) * cell;
                let d = if l.width == 0.0 { poly(x, y, p, closed, true) } else { poly(x, y, p, closed, false) - half };
                if d > 0.0 { continue; }
                let mut t = 0.0;
                if l.radius > 0.0 {
                    t = (x - l.x1).hypot(y - l.y1) / l.radius;
                } else {
                    let vx = l.x2 - l.x1;
                    let vy = l.y2 - l.y1;
                    t = ((x - l.x1) * vx + (y - l.y1) * vy) / (vx * vx + vy * vy);
                }
                let mut k: usize = 1;
                while k + 1 < l.stops.len() && t > l.stops[k].at { k += 1; }
                let a = &l.stops[k - 1];
                let b = &l.stops[k];
                let mut u = (t - a.at) / (b.at - a.at);
                if u < 0.0 { u = 0.0; }
                if u > 1.0 { u = 1.0; }
                let al = a.a + (b.a - a.a) * u;
                let ar = ((a.hex >> 16) & 255) as f64;
                let ag = ((a.hex >> 8) & 255) as f64;
                let ab = (a.hex & 255) as f64;
                let r = ar + (((b.hex >> 16) & 255) as f64 - ar) * u;
                let g = ag + (((b.hex >> 8) & 255) as f64 - ag) * u;
                let bl = ab + ((b.hex & 255) as f64 - ab) * u;
                // Premultiplied source-over.
                let at = ((py * n + px) * 4) as usize;
                buf[at] = r * al + buf[at] * (1.0 - al);
                buf[at + 1] = g * al + buf[at + 1] * (1.0 - al);
                buf[at + 2] = bl * al + buf[at + 2] * (1.0 - al);
                buf[at + 3] = al + buf[at + 3] * (1.0 - al);
            }
        }
    }
    let mut raw: Vec<u8> = Vec::new();
    for y in 0..size {
        raw.push(0);
        for x in 0..size {
            let mut r = 0.0;
            let mut g = 0.0;
            let mut b = 0.0;
            let mut a = 0.0;
            for j in 0..samples {
                for i in 0..samples {
                    let at = (((y * samples + j) * n + x * samples + i) * 4) as usize;
                    r += buf[at];
                    g += buf[at + 1];
                    b += buf[at + 2];
                    a += buf[at + 3];
                }
            }
            let k = if a > 0.0 { 1.0 / a } else { 0.0 };
            raw.push((r * k + 0.5) as u8);
            raw.push((g * k + 0.5) as u8);
            raw.push((b * k + 0.5) as u8);
            raw.push((a / (samples * samples) as f64 * 255.0 + 0.5) as u8);
        }
    }
    raw
}

fn be32(out: &mut Vec<u8>, v: u32) {
    out.push((v >> 24) as u8);
    out.push((v >> 16) as u8);
    out.push((v >> 8) as u8);
    out.push(v as u8);
}

fn crc32(table: &Vec<u32>, data: &Vec<u8>, from: usize) -> u32 {
    let mut c: u32 = 0xFFFFFFFF;
    for i in from..data.len() { c = table[((c ^ data[i] as u32) & 0xFF) as usize] ^ (c >> 8); }
    c ^ 0xFFFFFFFF
}

fn chunk(png: &mut Vec<u8>, table: &Vec<u32>, tag: &str, data: &Vec<u8>) {
    be32(png, data.len() as u32);
    let from = png.len();
    for b in tag.bytes() { png.push(b); }
    for i in 0..data.len() { png.push(data[i]); }
    let c = crc32(table, png, from);
    be32(png, c);
}

// zlib stream of stored (uncompressed) deflate blocks.
fn zlib_stored(raw: &Vec<u8>) -> Vec<u8> {
    let mut z: Vec<u8> = vec![0x78, 0x01];
    let mut at: usize = 0;
    while at < raw.len() {
        let len: usize = if raw.len() - at > 65535 { 65535 } else { raw.len() - at };
        z.push(if at + len == raw.len() { 1 } else { 0 });
        z.push((len & 0xFF) as u8);
        z.push((len >> 8) as u8);
        z.push(((65535 - len) & 0xFF) as u8);
        z.push(((65535 - len) >> 8) as u8);
        for i in at..(at + len) { z.push(raw[i]); }
        at += len;
    }
    let mut a: u32 = 1;
    let mut b: u32 = 0;
    for i in 0..raw.len() {
        a = (a + raw[i] as u32) % 65521;
        b = (b + a) % 65521;
    }
    be32(&mut z, (b << 16) | a);
    z
}

fn read_be32(d: &Vec<u8>, at: usize) -> u32 {
    ((d[at] as u32) << 24) | ((d[at + 1] as u32) << 16) | ((d[at + 2] as u32) << 8) | (d[at + 3] as u32)
}

fn write_png(path: &str, size: i64) {
    let raw = render(size);
    let mut table: Vec<u32> = Vec::new();
    for n in 0..256 {
        let mut c = n as u32;
        for _ in 0..8 { c = if c & 1 == 1 { 0xEDB88320 ^ (c >> 1) } else { c >> 1 }; }
        table.push(c);
    }

    let mut ihdr: Vec<u8> = Vec::new();
    be32(&mut ihdr, size as u32);
    be32(&mut ihdr, size as u32);
    for b in vec![8u8, 6, 0, 0, 0] { ihdr.push(b); }
    let mut png: Vec<u8> = vec![0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    chunk(&mut png, &table, "IHDR", &ihdr);
    chunk(&mut png, &table, "IDAT", &zlib_stored(&raw));
    chunk(&mut png, &table, "IEND", &Vec::new());
    std::fs::write(path, &png).expect("write icon PNG");

    // sips recompresses the stored stream in place.
    let out = std::process::Command::new("sips").args(["-s", "format", "png", path, "--out", path]).output().expect("run sips");
    if !out.status.success() {
        eprintln!("render-icon: sips failed: {}", String::from_utf8_lossy(&out.stderr));
        std::process::exit(1);
    }

    // Verify what landed on disk: signature, size, 8-bit RGBA.
    let d = std::fs::read(path).expect("read icon PNG back");
    let ok = d.len() > 33 && read_be32(&d, 0) == 0x89504E47 && read_be32(&d, 16) == size as u32 && read_be32(&d, 20) == size as u32 && d[24] == 8 && d[25] == 6;
    if !ok {
        eprintln!("render-icon: {} is not a {}x{} 8-bit RGBA PNG", path, size, size);
        std::process::exit(1);
    }
    println!("{}: {}x{} RGBA, {} bytes", path, size, size, d.len());
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let last = args.len() - 1;
    if args[last] == "16" || args[last] == "32" || args[last] == "64" || args[last] == "1024" {
        let size: i64 = args[last].parse().expect("size");
        write_png(&args[last - 1], size);
        return;
    }
    if args.len() > 1 && args[last].ends_with(".png") {
        write_png(&args[last], 1024);
        return;
    }
    write_png("assets/app-icons/ultraterm-computer-use-1024.png", 1024);
    let assets = "plugins/ultraterm-computer-use/assets/ultraterm-computer-use";
    std::fs::write(&format!("{}.svg", assets), svg(&icon(2))).expect("write SVG");
    std::fs::write(&format!("{}-small.svg", assets), svg(&icon(1))).expect("write small SVG");
    let code = swift_source();
    splice("scripts/render-ultraterm-computer-use-icon.swift", &code);
    splice("apps/UltraTermComputerUse/Sources/UltraTermComputerUse/PermissionOnboardingApp.swift", &code);
    println!("wrote SVG assets and Swift renderers");
}
