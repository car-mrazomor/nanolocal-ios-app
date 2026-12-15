import SwiftUI

/// The world, offline (Natural Earth, public domain): countries and their states or provinces as shapes, cities,
/// and regions (mountain ranges, deserts, seas…) as points. The `map` tool finds a place and the chat shows it.
final class WorldMap: @unchecked Sendable {
    static let shared = WorldMap()

    static let schema = ToolSchema.make("map", "Show a place on a map in the chat (offline): country, state, city, mountains, desert, sea. Returns facts about it.",
        [("place", "string", "English name"), ("country", "string", "if names clash")], required: ["place"])

    enum Kind: String { case country, state, city, region }

    struct Place: Identifiable {
        let kind: Kind
        let index: Int
        let name: String
        let names: [String]
        let country: String         // a state's or city's country ("" for a country)
        let lon: Double, lat: Double
        let bbox: [Double]?         // minLon, minLat, maxLon, maxLat (maxLon may pass 180)
        let shape: Int?
        let pop: Int
        let detail: String          // continent/subregion, region type, state
        let capital: Int            // cities: 2 a country's capital, 1 a state's
        var id: String { kind.rawValue + "\(index)" }
    }

    struct Shape {
        var rings: [[SIMD2<Float>]]   // lon, lat
        var bbox: (Float, Float, Float, Float)
    }

    private let lock = NSLock()
    private var loaded = false
    private(set) var countries: [Place] = []
    private(set) var states: [Place] = []
    private(set) var cities: [Place] = []
    private(set) var regions: [Place] = []
    private(set) var shapes: [Shape] = []
    private var capitals: [String: String] = [:]
    private var index: [String: [Place]] = [:]

    /// Reads the data the first time (a moment, off the main thread when it can be).
    func load() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard let dir = Bundle.main.url(forResource: "Map", withExtension: nil),
              let data = try? Data(contentsOf: dir.appendingPathComponent("places.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]] else { return }
        func list(_ key: String, _ kind: Kind) -> [Place] {
            (json[key] ?? []).enumerated().map { i, o in
                let detail: String
                switch kind {
                case .country: detail = [o["s"] as? String, o["c"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
                case .state: detail = o["t"] as? String ?? ""
                case .city: detail = o["r"] as? String ?? ""
                case .region: detail = [Self.kindName(o["k"] as? String ?? ""), o["r"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                }
                return Place(kind: kind, index: i, name: o["n"] as? String ?? "", names: o["a"] as? [String] ?? [],
                             country: o["cc"] as? String ?? "", lon: (o["x"] as? NSNumber)?.doubleValue ?? 0, lat: (o["y"] as? NSNumber)?.doubleValue ?? 0,
                             bbox: Self.normal((o["b"] as? [NSNumber])?.map(\.doubleValue)), shape: o["sh"] as? Int, pop: (o["p"] as? NSNumber)?.intValue ?? 0,
                             detail: detail, capital: o["cap"] as? Int ?? 0)
            }
        }
        countries = list("countries", .country)
        states = list("states", .state)
        cities = list("cities", .city)
        regions = list("regions", .region)
        for o in json["countries"] ?? [] { if let n = o["n"] as? String, let c = o["cap"] as? String { capitals[n] = c } }
        for p in countries + states + cities + regions {
            for n in [p.name] + p.names { index[Self.norm(n), default: []].append(p) }
        }
        shapes = Self.readShapes(dir.appendingPathComponent("shapes.bin"))
    }

    /// Natural Earth's feature class, in words.
    static func kindName(_ k: String) -> String {
        let named = ["range/mtn": "mountain range", "pen/cape": "peninsula", "geoarea": "region", "island group": "islands"]
        return named[k.lowercased()] ?? k.lowercased().replacingOccurrences(of: "_", with: " ")
    }

    /// A box with its west edge in -180…180 (its east edge may pass 180, for a place across it).
    static func normal(_ b: [Double]?) -> [Double]? {
        guard var b, b.count == 4 else { return nil }
        while b[0] >= 180 { b[0] -= 360; b[2] -= 360 }
        while b[0] < -180 { b[0] += 360; b[2] += 360 }
        return b
    }

    private static func readShapes(_ url: URL) -> [Shape] {
        guard let d = try? Data(contentsOf: url), d.count > 8, d.prefix(4) == Data("NLMP".utf8) else { return [] }
        var out: [Shape] = []
        d.withUnsafeBytes { raw in
            var o = 4
            func u32() -> Int { defer { o += 4 }; return Int(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian) }
            func u16() -> Int { defer { o += 2 }; return Int(raw.loadUnaligned(fromByteOffset: o, as: UInt16.self).littleEndian) }
            func i16() -> Float { defer { o += 2 }; return Float(raw.loadUnaligned(fromByteOffset: o, as: Int16.self).littleEndian) / 100 }
            let n = u32()
            out.reserveCapacity(n)
            for _ in 0..<n {
                let rc = u16()
                var rings: [[SIMD2<Float>]] = []
                var b: (Float, Float, Float, Float) = (999, 999, -999, -999)
                for _ in 0..<rc {
                    let pc = u32()
                    var r: [SIMD2<Float>] = []
                    r.reserveCapacity(pc)
                    for _ in 0..<pc {
                        let x = i16(), y = i16()
                        r.append(SIMD2(x, y))
                        b = (min(b.0, x), min(b.1, y), max(b.2, x), max(b.3, y))
                    }
                    rings.append(r)
                }
                out.append(Shape(rings: rings, bbox: b))
            }
        }
        return out
    }

    /// Lower case, no accents, no punctuation: "Côte d'Ivoire" → "cote divoire".
    static func norm(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted.subtracting(.whitespaces))
            .joined().components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The place most likely meant: a country before a state before a city (the biggest of the same name) before a
    /// region; then names that start with the words given.
    func find(_ query: String, country: String? = nil) -> Place? {
        load()
        var q = Self.norm(query)
        for prefix in ["the ", "where is ", "map of "] where q.hasPrefix(prefix) { q = String(q.dropFirst(prefix.count)) }
        // "Paris, France"
        var inCountry = country.map(Self.norm)
        if inCountry == nil, let comma = query.lastIndex(of: ",") {
            let tail = Self.norm(String(query[query.index(after: comma)...]))
            if !tail.isEmpty, findCountry(tail) != nil { inCountry = tail; q = Self.norm(String(query[..<comma])) }
        }
        guard !q.isEmpty else { return nil }
        let wanted = inCountry.flatMap { findCountry($0)?.name }
        func rank(_ list: [Place]) -> Place? {
            let fitting = wanted.map { w in list.filter { $0.kind == .country ? $0.name == w : $0.country == w } } ?? list
            guard !fitting.isEmpty else { return nil }
            if wanted == nil, let c = fitting.filter({ $0.kind == .country }).max(by: { $0.pop < $1.pop }) { return c }
            // a capital or a big city before a state of the same name ("New York", "São Paulo")
            let cities = fitting.filter { $0.kind == .city }
            if let big = cities.max(by: { ($0.capital == 2 ? 1 : 0, $0.pop) < ($1.capital == 2 ? 1 : 0, $1.pop) }),
               big.capital == 2 || big.pop >= 1_000_000 { return big }
            for k in [Kind.state, .city, .region, .country] {
                if let first = fitting.filter({ $0.kind == k }).max(by: { $0.pop < $1.pop }) { return first }
            }
            return nil
        }
        if let exact = index[q] {
            // its own name before another name ("Sahara": the desert, not Western Sahara)
            // (not a town's: "Holland" is the Netherlands)
            if let p = rank(exact.filter { $0.kind != .city && Self.norm($0.name) == q }) ?? rank(exact) { return p }
        }
        // the words given, at the start of a name
        let starts = index.filter { $0.key.hasPrefix(q + " ") || $0.key.hasPrefix(q) && q.count >= 4 }.flatMap(\.value)
        if let p = rank(starts) { return p }
        // all the words, anywhere in a name
        let words = q.split(separator: " ").map(String.init)
        let has = index.filter { k, _ in words.allSatisfy { k.contains($0) } }.flatMap(\.value)
        return rank(has)
    }

    private func findCountry(_ q: String) -> Place? { index[q]?.first { $0.kind == .country } }

    func country(named n: String) -> Place? { load(); return countries.first { $0.name == n } }

    /// What the model is told about a place.
    func facts(_ p: Place) -> String {
        func where_(_ lat: Double, _ lon: Double) -> String {
            String(format: "%.1f°%@ %.1f°%@", abs(lat), lat >= 0 ? "N" : "S", abs(lon), lon >= 0 ? "E" : "W")
        }
        func people(_ n: Int) -> String {
            n >= 1_000_000_000 ? String(format: "%.2f billion", Double(n) / 1e9)
                : n >= 1_000_000 ? String(format: "%.1f million", Double(n) / 1e6)
                : n >= 1000 ? "\(n / 1000) thousand" : "\(n)"
        }
        switch p.kind {
        case .country:
            var t = "\(p.name): a country in \(p.detail.isEmpty ? "the world" : p.detail)"
            if let c = capitals[p.name] { t += ". Capital: \(c)" }
            if p.pop > 0 { t += ". Population about \(people(p.pop))" }
            let near = neighbours(p).prefix(8)
            if !near.isEmpty { t += ". Next to: " + near.joined(separator: ", ") }
            return t + ". Centre \(where_(p.lat, p.lon))."
        case .state:
            var t = "\(p.name): a \(p.detail.isEmpty ? "region" : p.detail.lowercased()) of \(p.country)"
            if let cap = cities.first(where: { $0.capital >= 1 && $0.country == p.country && $0.detail == p.name }) { t += ". Capital: \(cap.name)" }
            return t + ". Centre \(where_(p.lat, p.lon))."
        case .city:
            var t = "\(p.name): a city in \(p.country)" + (p.detail.isEmpty || p.detail == p.name ? "" : " (\(p.detail))")
            if p.capital == 2 { t += ", the capital of \(p.country)" }
            if p.pop > 0 { t += ". Population about \(people(p.pop))" }
            return t + ". At \(where_(p.lat, p.lon))."
        case .region:
            let parts = p.detail.components(separatedBy: " · ")
            let kind = parts.first.flatMap { $0.isEmpty ? nil : $0 } ?? "region"
            let article = kind.hasSuffix("s") ? "" : ("aeiou".contains(kind.prefix(1)) ? "an " : "a ")
            return "\(p.name): \(article)\(kind)" + (parts.count > 1 && !parts[1].isEmpty ? " in \(parts[1])" : "") + ". At \(where_(p.lat, p.lon))."
        }
    }

    /// Countries whose shapes come close to this one's (by their outlines' boxes, then their points).
    func neighbours(_ p: Place) -> [String] {
        guard let si = p.shape, si < shapes.count else { return [] }
        let a = shapes[si]
        let pts = a.rings.flatMap { $0 }
        return countries.compactMap { c -> (String, Int)? in
            guard c.index != p.index, let ci = c.shape, ci < shapes.count else { return nil }
            let b = shapes[ci].bbox
            guard b.0 <= a.bbox.2 + 0.3, b.2 >= a.bbox.0 - 0.3, b.1 <= a.bbox.3 + 0.3, b.3 >= a.bbox.1 - 0.3 else { return nil }
            let other = shapes[ci].rings.flatMap { $0 }
            let step = max(1, other.count / 400), mine = max(1, pts.count / 400)
            for i in stride(from: 0, to: other.count, by: step) {
                for j in stride(from: 0, to: pts.count, by: mine) where abs(other[i].x - pts[j].x) < 0.35 && abs(other[i].y - pts[j].y) < 0.35 {
                    return (c.name, c.pop)
                }
            }
            return nil
        }
        .sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// The place asked for (a small model may call it query, name or location).
    static func placeArg(_ a: [String: Any]) -> String? {
        ((a["place"] ?? a["query"] ?? a["name"] ?? a["location"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func run(_ a: [String: Any]) -> (String, String) {
        let place = Self.placeArg(a) ?? ""
        guard !place.isEmpty else { return ("Error", "Error: say which place") }
        guard let p = find(place, country: (a["country"] as? String).flatMap { $0.isEmpty ? nil : $0 }) else {
            return ("Not found", "No place called \(place) in the offline map (it has countries, states and provinces, about 7,000 cities, and mountain ranges, deserts and seas). Try its English name, or a bigger place near it.")
        }
        return (p.name, facts(p) + " The map is shown to the user in the chat.")
    }
}

// MARK: - Drawing

/// The part of the world a map shows: its centre and how many degrees of longitude fit across.
struct MapView: Equatable {
    var lon: Double
    var lat: Double
    var span: Double

    /// Around a place: its whole outline, or a city with what's around it.
    static func around(_ p: WorldMap.Place) -> MapView {
        if let b = p.bbox, b.count == 4 {
            let w = b[2] - b[0], h = b[3] - b[1]
            let span = max(w * 1.6, h * 1.6 * 1.5, p.kind == .country ? 9 : 5)
            var lon = (b[0] + b[2]) / 2
            if lon > 180 { lon -= 360 }
            return MapView(lon: lon, lat: (b[1] + b[3]) / 2, span: min(span, 360))
        }
        return MapView(lon: p.lon, lat: p.lat, span: p.kind == .city ? 9 : 22)
    }
}

/// The map: the land, the borders, the place in red (its outline, or a pin), and the names of countries where
/// they fit.
struct WorldCanvas: View {
    @Environment(ThemeStore.self) private var theme
    let place: WorldMap.Place
    var view: MapView
    var labels = true

    var body: some View {
        let p = theme.palette
        let map = WorldMap.shared
        Canvas { ctx, size in
            let k = size.width / view.span                       // points a degree, across
            let latScale = k / max(cos(view.lat * .pi / 180), 0.35)
            let minLon = view.lon - Double(size.width / 2 / k), maxLon = view.lon + Double(size.width / 2 / k)
            let minLat = view.lat - Double(size.height / 2 / latScale), maxLat = view.lat + Double(size.height / 2 / latScale)
            func pt(_ lon: Float, _ lat: Float, _ shift: Double) -> CGPoint {
                CGPoint(x: size.width / 2 + (Double(lon) + shift - view.lon) * k, y: size.height / 2 - (Double(lat) - view.lat) * latScale)
            }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(p.bg.color))
            let shifts = [-360.0, 0, 360].filter { s in minLon < 180 + s && maxLon > -180 + s }
            func path(_ shape: WorldMap.Shape, _ s: Double) -> Path? {
                let b = shape.bbox
                guard Double(b.2) + s >= minLon, Double(b.0) + s <= maxLon, Double(b.3) >= minLat, Double(b.1) <= maxLat else { return nil }
                var path = Path()
                for r in shape.rings where r.count > 2 {
                    path.move(to: pt(r[0].x, r[0].y, s))
                    for v in r.dropFirst() { path.addLine(to: pt(v.x, v.y, s)) }
                    path.closeSubpath()
                }
                return path
            }
            // the land, and the borders
            for c in map.countries {
                guard let si = c.shape, si < map.shapes.count else { continue }
                for s in shifts {
                    guard let path = path(map.shapes[si], s) else { continue }
                    ctx.fill(path, with: .color(p.fg.mix(p.bg, 0.12).color))
                    ctx.stroke(path, with: .color(p.fg.alpha(0.22).color), lineWidth: 0.6)
                }
            }
            // a state's or a city's neighbouring states, faintly
            if place.kind == .state || place.kind == .city, view.span < 60 {
                for st in map.states where st.country == place.country && st.index != place.index {
                    guard let si = st.shape, si < map.shapes.count else { continue }
                    for s in shifts {
                        guard let path = path(map.shapes[si], s) else { continue }
                        ctx.stroke(path, with: .color(p.fg.alpha(0.12).color), lineWidth: 0.5)
                    }
                }
            }
            // the place
            if let si = place.shape, si < map.shapes.count {
                for s in shifts {
                    guard let path = path(map.shapes[si], s) else { continue }
                    ctx.fill(path, with: .color(p.red.alpha(0.35).color))
                    ctx.stroke(path, with: .color(p.red.color), lineWidth: 1.4)
                }
            }
            // names of the countries in view, where they fit
            if labels {
                for c in map.countries where c.index != place.index || place.kind != .country {
                    guard let b = c.bbox, b.count == 4 else { continue }
                    let w = (b[2] - b[0]) * k
                    let at = pt(Float(c.lon), Float(c.lat), [-360.0, 0, 360].min { abs(c.lon + $0 - view.lon) < abs(c.lon + $1 - view.lon) } ?? 0)
                    guard at.x > 20, at.x < size.width - 20, at.y > 10, at.y < size.height - 10 else { continue }
                    let text = Text(c.name).font(.system(size: 9.5, weight: .medium)).foregroundColor(p.fg.alpha(0.45).color)
                    let r = ctx.resolve(text)
                    guard r.measure(in: size).width < w * 0.9 else { continue }
                    ctx.draw(r, at: at)
                }
            }
            // the pin, and the place's name
            let near = [-360.0, 0, 360].min { abs(place.lon + $0 - view.lon) < abs(place.lon + $1 - view.lon) } ?? 0
            let at = pt(Float(place.lon), Float(place.lat), near)
            if place.shape == nil {
                let pin = CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12)
                ctx.fill(Path(ellipseIn: pin.insetBy(dx: -5, dy: -5)), with: .color(p.red.alpha(0.2).color))
                ctx.fill(Path(ellipseIn: pin), with: .color(p.red.color))
                ctx.stroke(Path(ellipseIn: pin), with: .color(.white), lineWidth: 2)
            }
            let name = ctx.resolve(Text(place.name).font(.system(size: 12, weight: .bold)).foregroundColor(p.fg.color))
            let ns = name.measure(in: size)
            let y = place.shape == nil ? at.y - 18 : at.y
            let box = CGRect(x: at.x - ns.width / 2 - 5, y: y - ns.height / 2 - 2, width: ns.width + 10, height: ns.height + 4)
            ctx.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(p.bg.alpha(0.85).color))
            ctx.draw(name, at: CGPoint(x: at.x, y: y))
        }
    }
}

/// Under a map step: the place on a map, and what it is; tapped, the map full screen.
struct MapCard: View {
    @Environment(ThemeStore.self) private var theme
    let place: WorldMap.Place
    let maxWidth: CGFloat
    @State private var full = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 0) {
            WorldCanvas(place: place, view: .around(place))
                .frame(height: 190)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.fg.alpha(0.7).color).padding(6)
                        .background(p.bg.alpha(0.8).color, in: RoundedRectangle(cornerRadius: 6, style: .continuous)).padding(6)
                }
            HStack(spacing: 6) {
                Icon("globe", size: 12, color: p.red.color)
                Text(place.name).font(theme.ui(12.5, .semibold)).foregroundStyle(p.fg.color)
                Text(subtitle).font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.border.color))
        .contentShape(Rectangle())
        .onTapGesture { full = true }
        .frame(maxWidth: min(maxWidth, 480), alignment: .leading)
        .padding(.leading, 16).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fullScreenCover(isPresented: $full) { MapFullScreen(place: place, subtitle: subtitle) { full = false } }
        .accessibilityLabel("Map of \(place.name)")
    }

    private var subtitle: String {
        switch place.kind {
        case .country: return place.detail
        case .state: return [place.detail, place.country].filter { !$0.isEmpty }.joined(separator: " · ")
        case .city: return place.country
        case .region: return place.detail
        }
    }
}

/// The map full screen: pinch to zoom, drag to move, double tap to zoom in.
struct MapFullScreen: View {
    @Environment(ThemeStore.self) private var theme
    let place: WorldMap.Place
    let subtitle: String
    let close: () -> Void
    @State private var view: MapView
    @State private var base: MapView

    init(place: WorldMap.Place, subtitle: String, close: @escaping () -> Void) {
        self.place = place
        self.subtitle = subtitle
        self.close = close
        let v = MapView.around(place)
        _view = State(initialValue: v)
        _base = State(initialValue: v)
    }

    var body: some View {
        let p = theme.palette
        ZStack(alignment: .top) {
            GeometryReader { geo in
                WorldCanvas(place: place, view: view)
                    .contentShape(Rectangle())
                    .gesture(
                        SimultaneousGesture(
                            MagnifyGesture().onChanged { g in
                                view.span = min(max(base.span / g.magnification, 0.5), 360)
                            }.onEnded { _ in base = view },
                            DragGesture(minimumDistance: 4).onChanged { g in
                                let k = geo.size.width / base.span
                                view.lon = base.lon - g.translation.width / k
                                view.lat = min(max(base.lat + g.translation.height / k * cos(base.lat * .pi / 180), -75), 80)
                            }.onEnded { _ in
                                if view.lon > 180 { view.lon -= 360 } else if view.lon < -180 { view.lon += 360 }
                                base = view
                            }
                        )
                        .exclusively(before: TapGesture(count: 2).onEnded {
                            withAnimation(.easeOut(duration: 0.2)) { view.span = max(view.span / 2, 0.5); base = view }
                        })
                    )
            }
            .ignoresSafeArea()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(place.name).font(theme.ui(15, .semibold)).foregroundStyle(p.fg.color)
                    if !subtitle.isEmpty { Text(subtitle).font(theme.ui(11.5)).foregroundStyle(p.fg.alpha(0.6).color) }
                }
                Spacer()
                Button { withAnimation(.easeOut(duration: 0.25)) { view = .around(place); base = view } } label: {
                    Image(systemName: "scope").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.fg.color)
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to \(place.name)")
                Button { close() } label: {
                    Icon("x", size: 14, color: p.fg.color).frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4)
            .background(p.bg.alpha(0.88).color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 10)
            Text("Natural Earth").font(.system(size: 9)).foregroundStyle(p.fg.alpha(0.35).color).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .allowsHitTesting(false)
        }
    }
}

/// Under a tool thread: the places the model showed.
struct MapStepExtras: View {
    let steps: [ChatMessage]
    let maxWidth: CGFloat
    @State private var places: [WorldMap.Place] = []

    var body: some View {
        VStack(spacing: 0) { ForEach(places) { MapCard(place: $0, maxWidth: maxWidth) } }
            .task(id: steps.filter { $0.tool == "map" && !$0.running }.map(\.args).joined()) {
                let wanted = steps.filter { $0.tool == "map" && !$0.running && $0.summary != "Error" && $0.summary != "Not found" }
                guard !wanted.isEmpty else { places = []; return }
                let found: [WorldMap.Place] = await Task.detached {
                    var seen = Set<String>(), out: [WorldMap.Place] = []
                    for s in wanted {
                        guard let a = s.args.data(using: .utf8).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                              let q = WorldMap.placeArg(a),
                              let p = WorldMap.shared.find(q, country: (a["country"] as? String).flatMap { $0.isEmpty ? nil : $0 }),
                              seen.insert(p.id).inserted else { continue }
                        out.append(p)
                    }
                    return out
                }.value
                places = found
            }
    }
}
