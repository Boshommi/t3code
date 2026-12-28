// Compares imported theme files (T3Core ThemePalette.parseFile) with the web's `parseThemeFile`:
// ids, roles filled in from T3 Chat, and whole palettes grown from a canvas and an accent color.
import { runParity } from "./parity.ts";
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { parseThemeFile } from "@t3tools/shared/themeFile";
import { parseThemeColor, themeOklchToRgb } from "@t3tools/shared/themeColors";
import type { ThemeColors } from "@t3tools/shared/themePalettes";

const seeds: ReadonlyArray<readonly [string, string]> = [
  ["#0b1020", "#7aa2f7"],
  ["#101010", "#ff0055"],
  ["#1d1f21", "#808080"],
  ["#fdf6e3", "#268bd2"],
  ["#ffffff", "#00aa55"],
  ["#f0e0ff", "#ffcc00"],
  ["#7f7f7f", "#3344ff"],
];
const files = [
  { version: 1, name: "Bare Bones!", appearance: "dark", colors: { canvas: "#101418" } },
  {
    version: 1,
    name: "Both",
    id: "both",
    appearance: "light",
    colors: { canvas: "rgb(250 250 240 / 0.9)", accent: "oklch(0.6 0.2 30)" },
    variants: { dark: { canvas: "#111", text: "hsl(40 20% 90%)" } },
  },
  { version: 1, name: "Broken", appearance: "dark", colors: { canvas: "nope" } },
  { version: 1, name: "", appearance: "dark", colors: { canvas: "#000" } },
  { version: 1, name: "Sideways", appearance: "sepia", colors: { canvas: "#000" } },
  ...seeds.flatMap(([canvas, accent], index) =>
    (["light", "dark"] as const).map((appearance) => ({
      version: 1,
      name: `Seed ${index}`,
      appearance,
      canvas,
      accent,
      colors: { focus: accent },
    })),
  ),
];

const parsed = (file: unknown) => {
  try {
    return parseThemeFile(file);
  } catch {
    return null;
  }
};
const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-theme-")),
  "cases.json",
);
NodeFS.writeFileSync(file, JSON.stringify(files.map((theme) => ({ file: theme }))));
const answers = runParity("theme", file);

let failed = 0;
files.forEach((theme, index) => {
  const want = parsed(theme);
  const got = answers[index];
  const problems: Array<string> = [];
  if ((want === null) !== (got === null)) problems.push(want ? "refused" : "accepted");
  if (want && got) {
    if (want.id !== got.id) problems.push(`id ${got.id}, not ${want.id}`);
    const sides: Array<readonly [string, ThemeColors | undefined]> = (
      ["light", "dark"] as const
    ).map((side) => [side, side === want.appearance ? want.colors : want.variants?.[side]]);
    for (const [side, colors] of sides) {
      for (const [role, css] of Object.entries(colors ?? {})) {
        const parsedColor = parseThemeColor(css);
        const rgb = parsedColor && themeOklchToRgb(parsedColor.color, false);
        const web = rgb && [rgb.r, rgb.g, rgb.b, parsedColor.alpha * 255];
        const swift = got[side][role];
        // Outside sRGB the web's own helper maps the color; the browser and the app paint it as it is.
        const mapped = swift?.some((value: number) => value < 0 || value > 1);
        if (!web || !swift) problems.push(`${side} ${role} missing`);
        else if (!mapped && web.some((value, at) => !(Math.abs(value - swift[at] * 255) <= 0.6)))
          problems.push(`${side} ${role} ${css} is ${swift}`);
      }
    }
  }
  if (problems.length === 0) return;
  failed += 1;
  console.log(`FAIL ${theme.name} ${theme.appearance}: ${problems.slice(0, 4).join("; ")}`);
});
console.log(`${files.length - failed}/${files.length} theme files match the web`);
process.exitCode = failed === 0 ? 0 : 1;
