// Compares imported theme files (T3Core ThemePalette.parseFile) with the web's `parseThemeFile`:
// ids, roles filled in from T3 Chat, whole palettes grown from a canvas and an accent color, VS Code
// themes, and the roles an edit in the theme editor carries along.
import { runParity } from "./parity.ts";
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import {
  getStandardThemeColors,
  parseThemeColor,
  themeOklchToRgb,
  updateThemeColorFamily,
} from "@t3tools/shared/themeColors";
import {
  THEME_COLOR_ROLES,
  type ThemeColorRole,
  type ThemeColors,
} from "@t3tools/shared/themePalettes";
import { parseThemeImport } from "@t3tools/shared/vscodeThemeImport";

const seeds: ReadonlyArray<readonly [string, string]> = [
  ["#0b1020", "#7aa2f7"],
  ["#101010", "#ff0055"],
  ["#1d1f21", "#808080"],
  ["#fdf6e3", "#268bd2"],
  ["#ffffff", "#00aa55"],
  ["#f0e0ff", "#ffcc00"],
  ["#7f7f7f", "#3344ff"],
];
const vsCode = [
  {
    name: "pierre-dark-soft",
    type: "dark",
    colors: {
      "editor.background": "#171717",
      "editor.foreground": "#d4d4d4",
      "sideBar.background": "#101010",
      "sideBar.foreground": "#8a8a8a",
      "sideBar.border": "#1d1d1d",
      focusBorder: "#69b1ff",
      "button.background": "#69b1ff",
      "button.foreground": "#171717",
      "input.border": "#2c2c2c",
      "input.placeholderForeground": "#525252",
      "list.hoverBackground": "#ffffff14",
      "editorError.foreground": "#7a1010",
      "editor.findMatchBackground": "#ffcc0080",
    },
    tokenColors: [
      { scope: "comment, string.quoted", settings: { foreground: "#7a7a7a" } },
      { scope: ["keyword"], settings: { foreground: "#ff88aa80" } },
      { scope: "keyword.control", settings: { foreground: "#ff0000" } },
    ],
  },
  {
    name: "Light",
    type: "light",
    colors: {
      "editor.background": "#ffffff",
      "button.background": "#007acc",
      "button.foreground": "#ffffff",
      "button.hoverBackground": "#b8b5df",
      "terminal.background": "color(display-p3 0.95 0.9 0.8)",
    },
  },
  { name: "Untyped", colors: { "editor.background": "#fdfdfd", "editor.foreground": "#202020" } },
  { name: "Ночь", type: "hc-black", colors: { "editor.background": "#000" } },
  { name: "No canvas", colors: { "editor.foreground": "#202020" } },
];
const files = [
  ...vsCode,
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
    return parseThemeImport(JSON.stringify(file));
  } catch {
    return null;
  }
};
const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-theme-")),
  "cases.json",
);
const edits = THEME_COLOR_ROLES.flatMap((role) =>
  (["light", "dark"] as const).flatMap((appearance) =>
    ["#3366cc", "#ffee00", "#10203080"].map((value) => ({
      role: role as ThemeColorRole,
      value,
      dark: appearance === "dark",
      colors: getStandardThemeColors(appearance),
    })),
  ),
);
NodeFS.writeFileSync(file, JSON.stringify([...files.map((theme) => ({ file: theme })), ...edits]));
const answers = runParity("theme", file);

const problemsOf = (label: string, colors: ThemeColors | undefined, got: Record<string, any>) =>
  Object.entries(colors ?? {}).flatMap(([role, css]) => {
    const parsedColor = parseThemeColor(css);
    const rgb = parsedColor && themeOklchToRgb(parsedColor.color, false);
    const web = rgb && [rgb.r, rgb.g, rgb.b, parsedColor.alpha * 255];
    const swift = got[role];
    // Outside sRGB the web's own helper maps the color; the browser and the app paint it as it is.
    const mapped = swift?.some((value: number) => value < 0 || value > 1);
    if (!web || !swift) return [`${label} ${role} missing`];
    return !mapped && web.some((value, at) => !(Math.abs(value - swift[at] * 255) <= 0.6))
      ? [`${label} ${role} ${css} is ${swift}`]
      : [];
  });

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
    for (const [side, colors] of sides) problems.push(...problemsOf(side, colors, got[side]));
    for (const [side, styles] of Object.entries(want.syntax ?? {}))
      for (const [type, style] of Object.entries(styles))
        if (style.color && style.color !== got.syntax[side]?.[type])
          problems.push(`${side} ${type} ${style.color} is ${got.syntax[side]?.[type]}`);
  }
  if (problems.length === 0) return;
  failed += 1;
  console.log(`FAIL ${theme.name} ${theme.appearance}: ${problems.slice(0, 4).join("; ")}`);
});
edits.forEach(({ role, value, dark, colors }, index) => {
  const want = updateThemeColorFamily(dark ? "dark" : "light", colors, role, value);
  const problems = problemsOf(role, want, answers[files.length + index]);
  if (problems.length === 0) return;
  failed += 1;
  console.log(`FAIL edit ${role} ${value} ${dark ? "dark" : "light"}: ${problems.slice(0, 4).join("; ")}`);
});
console.log(`${files.length + edits.length - failed}/${files.length + edits.length} theme files and edits match the web`);
process.exitCode = failed === 0 ? 0 : 1;
