// Writes Sources/T3App/LucideData.swift from the web's lucide-react: a name for every icon the web
// imports, and the outlines of all of them, since a project's icon can be any Lucide icon.
import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

const WEB = NodeURL.fileURLToPath(new URL("../../web/", import.meta.url));
const ICONS = NodePath.join(WEB, "node_modules/lucide-react/dist/esm/icons");

type IconNode = ReadonlyArray<readonly [tag: string, attributes: Record<string, string>]>;

/** An SVG path as absolute M, L, C and Z commands, in hundredths of a unit. */
function normalize(d: string): string {
  const tokens = d.match(/[a-z]|[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?/gi) ?? [];
  let out = "";
  let index = 0;
  let command = "";
  let x = 0;
  let y = 0;
  let startX = 0;
  let startY = 0;
  let control: readonly [kind: "C" | "Q", x: number, y: number] | undefined;
  const emit = (letter: string, ...points: ReadonlyArray<number>) => {
    out += letter + points.map((value) => Math.round(value * 100)).join(" ");
  };
  // An arc's flags may run into the next number ("a2 2 0 012 2"), so they are read digit by digit.
  const flag = () => {
    const token = tokens[index]!;
    if (token.length === 1) index += 1;
    else tokens[index] = token.slice(1);
    return token[0] === "1";
  };
  const number = () => Number(tokens[index++]);
  const cubic = (x1: number, y1: number, x2: number, y2: number, toX: number, toY: number) => {
    emit("C", x1, y1, x2, y2, toX, toY);
    [x, y] = [toX, toY];
  };
  while (index < tokens.length) {
    if (/[a-z]/i.test(tokens[index]!)) command = tokens[index++]!;
    const relative = command === command.toLowerCase();
    const px = () => number() + (relative ? x : 0);
    const py = () => number() + (relative ? y : 0);
    const kind = command.toUpperCase();
    const previous = control;
    control = undefined;
    switch (kind) {
      case "M":
        [x, y] = [px(), py()];
        [startX, startY] = [x, y];
        emit("M", x, y);
        command = relative ? "l" : "L";
        break;
      case "L":
        [x, y] = [px(), py()];
        emit("L", x, y);
        break;
      case "H":
        x = px();
        emit("L", x, y);
        break;
      case "V":
        y = py();
        emit("L", x, y);
        break;
      case "C":
      case "S": {
        const [x1, y1] =
          kind === "C"
            ? [px(), py()]
            : previous?.[0] === "C"
              ? [2 * x - previous[1], 2 * y - previous[2]]
              : [x, y];
        const [x2, y2, toX, toY] = [px(), py(), px(), py()];
        cubic(x1, y1, x2, y2, toX, toY);
        control = ["C", x2, y2];
        break;
      }
      case "Q":
      case "T": {
        const [qx, qy]: readonly [number, number] =
          kind === "Q"
            ? [px(), py()]
            : previous?.[0] === "Q"
              ? [2 * x - previous[1], 2 * y - previous[2]]
              : [x, y];
        const [toX, toY] = [px(), py()];
        cubic(
          x + (2 / 3) * (qx - x),
          y + (2 / 3) * (qy - y),
          toX + (2 / 3) * (qx - toX),
          toY + (2 / 3) * (qy - toY),
          toX,
          toY,
        );
        control = ["Q", qx, qy];
        break;
      }
      case "A": {
        const [rx, ry, rotation, large, sweep] = [number(), number(), number(), flag(), flag()];
        const [toX, toY] = [px(), py()];
        for (const segment of arc(x, y, rx, ry, rotation, large, sweep, toX, toY))
          cubic(...segment);
        [x, y] = [toX, toY];
        break;
      }
      case "Z":
        out += "Z";
        [x, y] = [startX, startY];
        break;
      default:
        throw new Error(`Unsupported path command ${command} in ${d}`);
    }
  }
  return out;
}

type Segment = [x1: number, y1: number, x2: number, y2: number, x: number, y: number];

/** SVG's endpoint arc (implementation notes, B.2.4) as cubics of at most a quarter turn. */
function arc(
  x: number,
  y: number,
  radiusX: number,
  radiusY: number,
  rotation: number,
  large: boolean,
  sweep: boolean,
  toX: number,
  toY: number,
): ReadonlyArray<Segment> {
  if (x === toX && y === toY) return [];
  let [rx, ry] = [Math.abs(radiusX), Math.abs(radiusY)];
  const [cos, sin] = [Math.cos((rotation * Math.PI) / 180), Math.sin((rotation * Math.PI) / 180)];
  const [dx, dy] = [(x - toX) / 2, (y - toY) / 2];
  const [ux, uy] = [cos * dx + sin * dy, -sin * dx + cos * dy];
  const scale = Math.hypot(ux / rx, uy / ry);
  if (scale > 1) [rx, ry] = [rx * scale, ry * scale];
  const denominator = (rx * uy) ** 2 + (ry * ux) ** 2;
  const root =
    Math.sqrt(Math.max(0, ((rx * ry) ** 2 - denominator) / denominator)) *
    (large === sweep ? -1 : 1);
  const [cx, cy] = [(root * rx * uy) / ry, (-root * ry * ux) / rx];
  const [centerX, centerY] = [
    cos * cx - sin * cy + (x + toX) / 2,
    sin * cx + cos * cy + (y + toY) / 2,
  ];
  const start = Math.atan2((uy - cy) / ry, (ux - cx) / rx);
  let turn = Math.atan2((-uy - cy) / ry, (-ux - cx) / rx) - start;
  if (sweep && turn < 0) turn += 2 * Math.PI;
  if (!sweep && turn > 0) turn -= 2 * Math.PI;
  const count = Math.max(1, Math.ceil(Math.abs(turn) / (Math.PI / 2) - 1e-6));
  const step = turn / count;
  const handle = (4 / 3) * Math.tan(step / 4);
  const point = (px: number, py: number) =>
    [centerX + cos * rx * px - sin * ry * py, centerY + sin * rx * px + cos * ry * py] as const;
  return Array.from({ length: count }, (_, index): Segment => {
    const [from, to] = [start + index * step, start + (index + 1) * step];
    return [
      ...point(Math.cos(from) - handle * Math.sin(from), Math.sin(from) + handle * Math.cos(from)),
      ...point(Math.cos(to) + handle * Math.sin(to), Math.sin(to) - handle * Math.cos(to)),
      ...point(Math.cos(to), Math.sin(to)),
    ];
  });
}

function toPath(tag: string, attributes: Record<string, string>): string {
  const n = (name: string) => Number(attributes[name] ?? 0);
  switch (tag) {
    case "path":
      return attributes.d!;
    case "line":
      return `M${n("x1")} ${n("y1")}L${n("x2")} ${n("y2")}`;
    case "polyline":
      return `M${attributes.points}`;
    case "polygon":
      return `M${attributes.points}Z`;
    case "circle":
    case "ellipse": {
      const [rx, ry] = tag === "circle" ? [n("r"), n("r")] : [n("rx"), n("ry")];
      const [cx, cy] = [n("cx"), n("cy")];
      return `M${cx + rx} ${cy}A${rx} ${ry} 0 1 1 ${cx - rx} ${cy}A${rx} ${ry} 0 1 1 ${cx + rx} ${cy}Z`;
    }
    case "rect": {
      const [x, y, width, height] = [n("x"), n("y"), n("width"), n("height")];
      const r = Math.min(Number(attributes.rx ?? attributes.ry ?? 0), width / 2, height / 2);
      if (r === 0) return `M${x} ${y}h${width}v${height}h${-width}Z`;
      const corner = (dx: number, dy: number) => `a${r} ${r} 0 0 1 ${dx} ${dy}`;
      return `M${x + r} ${y}h${width - 2 * r}${corner(r, r)}v${height - 2 * r}${corner(-r, r)}h${2 * r - width}${corner(-r, -r)}v${2 * r - height}${corner(r, -r)}Z`;
    }
    default:
      throw new Error(`Unsupported element ${tag}`);
  }
}

const canonical = new Map<unknown, string>();
const outlines: Array<string> = [];
const own: Array<string> = [];
const aliases = new Map<string, unknown>();
for (const file of NodeFS.readdirSync(ICONS).toSorted()) {
  if (!file.endsWith(".js") || file === "index.js") continue;
  const name = file.slice(0, -3);
  const module = (await import(NodeURL.pathToFileURL(NodePath.join(ICONS, file)).href)) as {
    readonly default: unknown;
    readonly __iconNode?: IconNode;
  };
  if (!module.__iconNode) {
    aliases.set(name, module.default);
    continue;
  }
  canonical.set(module.default, name);
  let stroke = "";
  let fill = "";
  for (const [tag, attributes] of module.__iconNode) {
    const path = normalize(toPath(tag, attributes));
    stroke += path;
    if (attributes.fill && attributes.fill !== "none") fill += path;
  }
  outlines.push(fill ? `${name}|${stroke}|${fill}` : `${name}|${stroke}`);
}
// The app's own icon, drawn like Lucide's (components/UserExclamationIcon.tsx).
const exclamation = NodeFS.readFileSync(
  NodePath.join(WEB, "src/components/UserExclamationIcon.tsx"),
  "utf8",
);
outlines.push(
  `user-exclamation|${[...exclamation.matchAll(/ d: "([^"]+)"/g)].map(([, d]) => normalize(d!)).join("")}`,
);
// The app's own `createLucideIcon` marks, which only this file draws from.
const OWN_ICONS = { snapShot: "components/settings/SettingsSidebarNav.tsx" };
for (const [member, file] of Object.entries(OWN_ICONS)) {
  const source = NodeFS.readFileSync(NodePath.join(WEB, "src", file), "utf8");
  const [, name, node] = /createLucideIcon\("([^"]+)", (\[[\s\S]*?\n\])\)/.exec(source)!;
  // Evaluates an array literal from this repository's own source.
  const parts = new Function(`return ${node}`)() as IconNode;
  outlines.push(
    `${name}|${parts.map(([tag, attributes]) => normalize(toPath(tag, attributes))).join("")}`,
  );
  own.push(`  static var ${member}: Lucide { Lucide("${name}") }`);
}
const nameOf = (component: unknown, label: string) => {
  const name = canonical.get(component);
  if (!name) throw new Error(`No outline for ${label}`);
  return name;
};

const imported = new Set<string>();
for (const file of NodeFS.readdirSync(NodePath.join(WEB, "src"), { recursive: true }) as string[]) {
  if (!/\.tsx?$/.test(file)) continue;
  const source = NodeFS.readFileSync(NodePath.join(WEB, "src", file), "utf8");
  for (const [, names] of source.matchAll(/import\s+\{([^}]*)\}\s+from\s+"lucide-react"/g))
    for (const item of names!.split(",")) {
      const name = item.trim().split(" as ")[0]!;
      if (name && !name.startsWith("type ")) imported.add(name.replace(/Icon$/, ""));
    }
}
const lucide = (await import(
  NodeURL.pathToFileURL(NodePath.join(ICONS, "../lucide-react.js")).href
)) as Record<string, unknown>;
for (const other of ["Lucide", "createLucide"]) imported.delete(other);

const KEYWORDS = new Set(["import", "repeat", "case", "switch", "default", "return", "in", "is"]);
const members = [...imported].toSorted().map((name) => {
  const member = name[0]!.toLowerCase() + name.slice(1);
  return `  static var ${KEYWORDS.has(member) ? `\`${member}\`` : member}: Lucide { Lucide("${nameOf(lucide[name], name)}") }`;
});

NodeFS.writeFileSync(
  new URL("../Sources/T3App/LucideData.swift", import.meta.url),
  `// Generated by harness/gen-icons.ts from the web's lucide-react. Do not edit.
// Lucide is ISC licensed: Copyright (c) Lucide Icons and Contributors.
extension Lucide {
${[...members, ...own].join("\n")}

  /// Every icon above once, for \`FoundationSamples\`.
  static let named = [${[...new Set([...imported].map((name) => nameOf(lucide[name], name)))]
    .toSorted()
    .map((name) => JSON.stringify(name))
    .join(", ")}].map { Lucide($0) }
}

enum LucideData {
  /// Older names that saved project icons may still carry.
  static let aliases = """
${[...aliases].map(([name, component]) => `${name}|${nameOf(component, name)}`).join("\n")}
"""

  /// One icon per line: name|outline, plus |outline of the parts that are also filled.
  static let outlines = """
${outlines.join("\n")}
"""
}
`,
);
