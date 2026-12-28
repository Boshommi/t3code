// Writes Sources/T3App/BrandData.swift: the web's own icons (components/Icons.tsx, JetBrainsIcons,
// machine kinds, the wordmark, source control hosts) and its file-type icons, each as an SVG for
// light and dark, with the tables that pick a file's icon by name.
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

const web = new URL("../../web/", import.meta.url);
const path = (relative: string) => NodeURL.fileURLToPath(new URL(relative, web));
const { build } = (await import(
  new URL("node_modules/vite/dist/vite/node/index.js", web).href
)) as any;

const virtual = "\0t3-brands";
const { output } = await build({
  configFile: false,
  root: path("."),
  logLevel: "error",
  resolve: { alias: { "~": path("src") } },
  oxc: { jsx: { runtime: "automatic" } },
  ssr: { noExternal: true },
  plugins: [
    {
      name: "t3-brands",
      enforce: "pre",
      resolveId: (id: string) => (id === "t3-brands" ? virtual : undefined),
      load: (id: string) =>
        id === virtual
          ? `import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server.edge";
import * as Icons from "~/components/Icons";
import * as JetBrains from "~/components/JetBrainsIcons";
import { T3Wordmark } from "~/components/T3Wordmark";
import { UserExclamationIcon } from "~/components/UserExclamationIcon";
import { environmentMachineIcon } from "~/components/EnvironmentMachineIcon";
import { SourceControlIconArtwork } from "~/components/SourceControlIconArtwork";
import { editorIconOptions } from "~/components/editorIcons";
import { sourceControlClients } from "@t3tools/client-runtime/source-control-clients";
import { resolvePierreIconForEntry } from "~/pierre-icons";
import { getBuiltInSpriteSheet } from "@pierre/trees";
import { T3_FILE_ICON_SPRITE, T3_PIERRE_ICONS } from "@t3tools/shared/fileTreeIcons";
const svg = (component, props = {}) => renderToStaticMarkup(createElement(component, props));
const own = { ...Icons, ...JetBrains, T3Wordmark, UserExclamationIcon, MacMiniIcon: environmentMachineIcon("mac-mini"), MacStudioIcon: environmentMachineIcon("mac-studio") };
export const icons = Object.entries(own).map(([name, component]) => [name, svg(component)]);
export const hosts = sourceControlClients.definitions.filter((host) => host.icon).map((host) => [host.kind, svg(SourceControlIconArtwork, { icon: host.icon })]);
export const editors = editorIconOptions("MacIntel").map((option) => [option.value, Object.keys(own).find((name) => own[name] === option.Icon)]);
export const sprite = getBuiltInSpriteSheet("complete") + T3_FILE_ICON_SPRITE;
export const custom = T3_PIERRE_ICONS;
export const fileIcon = (name) => resolvePierreIconForEntry(name, "file");`
          : undefined,
    },
  ],
  build: {
    ssr: true,
    write: false,
    minify: false,
    target: "node22",
    rollupOptions: { input: "t3-brands", output: { codeSplitting: false } },
  },
});
const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-brands-")),
  "b.mjs",
);
NodeFS.writeFileSync(file, output[0].code);
const { icons, hosts, editors, sprite, custom, fileIcon } = await import(
  NodeURL.pathToFileURL(file).href
);

const caseName = (name: string) => {
  const base = name
    .replace(/Icon$/, "")
    .replace(/^T3/, "t3")
    .replace(/^CLion/, "clion");
  return base.replace(/^[A-Z]+(?=[A-Z][a-z]|$)|^[A-Z]/, (head) => head.toLowerCase());
};
type Look = "light" | "dark";
/** Tailwind's fill classes and light-dark() become plain paints: NSImage reads no stylesheet. */
const paint = (svg: string, look: Look) => {
  const themed = svg
    .replace(/light-dark\(([^,()]+),\s*([^()]+)\)/g, look === "light" ? "$1" : "$2")
    .replace(/var\(--document-icon-stroke,\s*([^()]+)\)/g, "$1")
    .replace(/style="(fill|stroke):\s*([^";]+);?"/g, '$1="$2"');
  const classes = /^<svg[^>]*class="([^"]*)"/.exec(themed)?.[1]?.split(" ") ?? [];
  const fill = (prefix: string) =>
    classes
      .find((name) => name.startsWith(`${prefix}fill-`))
      ?.slice(prefix.length + 5)
      .replace(/^\[(.*)\]$/, "$1")
      .replace(/^current$/, "currentColor");
  const lucide = classes.includes("lucide");
  const own = (look === "dark" ? fill("dark:") : undefined) ?? fill("");
  const head = /^<svg[^>]*>/.exec(themed)![0];
  const plain = head
    .replace(/ (class|className|aria-hidden|width|height|xmlns)="[^"]*"/g, "")
    .replace("<svg", '<svg xmlns="http://www.w3.org/2000/svg"')
    .replace(/stroke-width="2"/, lucide ? `stroke-width="1.75"` : `stroke-width="2"`);
  return (
    (own ? plain.replace(/ fill="[^"]*"/, "").replace("<svg", `<svg fill="${own}"`) : plain) +
    themed.slice(head.length)
  );
};

/** NSImage draws a mask at one pixel per unit, so the masked icons get smaller units. */
const sharpMasks = (svg: string) =>
  svg.includes("<mask") && svg.includes('viewBox="0 0 24 24"')
    ? svg
        .replace('viewBox="0 0 24 24"', 'viewBox="0 0 384 384"')
        .replace('<rect width="24" height="24"', '<rect width="384" height="384"')
        .replace(/<(path|circle) /g, '<$1 transform="scale(16)" ')
    : svg;
/** It has no blend modes either: over VS Code's blues and greens, overlaying white gives about cyan. */
const overlays = (svg: string) =>
  svg.includes("mix-blend-mode:overlay")
    ? svg
        .replace(/<stop stop-color="#fff"/g, '<stop stop-color="#20f4ff"')
        .replace(/(<stop offset="1" stop-color=)"#fff"/g, '$1"#20f4ff"')
    : svg;

const brands = [
  ...icons.map(([name, svg]: [string, string]) => [caseName(name), svg]),
  ...hosts.map(([kind, svg]: [string, string]) => [
    `host${kind.replace(/(?:^|-)([a-z])/g, (_, first: string) => first.toUpperCase())}`,
    svg,
  ]),
] as ReadonlyArray<readonly [string, string]>;

const symbols = new Map<string, string>();
for (const [, id, viewBox, body] of sprite.matchAll(
  /<symbol id="([^"]+)" viewBox="([^"]+)"[^>]*>([\s\S]*?)<\/symbol>/g,
))
  symbols.set(id, `<svg viewBox="${viewBox}">${body.replace(/>\s+</g, "><").trim()}</svg>`);

const colors: Record<string, readonly [string, string]> = {};
for (const [, token, light, dark] of NodeFS.readFileSync(
  path("src/components/chat/PierreEntryIcon.tsx"),
  "utf8",
).matchAll(/^ {2}(\w+): \["(#\w+)", "(#\w+)"\],$/gm))
  colors[token!] = [light!, dark!];

// The library keeps its tables private, so its source gives the names worth asking about.
const keys = new Set([
  ...Object.keys(custom.byFileName),
  ...Object.keys(custom.byFileExtension),
  ...[
    ...NodeFS.readFileSync(
      path("node_modules/@pierre/trees/dist/builtInIcons.js"),
      "utf8",
    ).matchAll(/^\s+(?:"([^"]+)"|([\w$]+)): "\w+",?$/gm),
  ].map((match) => (match[1] ?? match[2])!),
]);
const byName: Record<string, string> = {};
const byExtension: Record<string, string> = {};
const files: Record<string, string> = {};
const use = (icon: { name: string; token?: string }) => {
  const id = icon.name.replace(/^(file-tree-builtin|t3-file-icon)-/, "");
  const key = icon.name.startsWith("t3-") ? `t3-${id}` : id;
  const svg = symbols.get(icon.name);
  if (!svg) throw new Error(`No symbol ${icon.name}`);
  const color = colors[icon.token ?? "default"] ?? colors.default!;
  files[key] ??= [0, 1]
    .map((side) =>
      paint(svg, side === 0 ? "light" : "dark").replaceAll("currentColor", color[side]!),
    )
    .filter((value, side, all) => side === 0 || value !== all[0])
    .join("\n");
  return key;
};
for (const key of [...keys].map((value) => value.toLowerCase()).toSorted()) {
  const named = fileIcon(key);
  const extended = fileIcon(`file.${key}`);
  if (extended.token !== "default") byExtension[key] = use(extended);
  if (named.token !== "default" && !(key.includes(".") && use(named) === tail(key)))
    byName[key] = use(named);
}
/** What the extensions alone would give, for leaving such names out. */
function tail(name: string): string | undefined {
  const parts = name.split(".");
  for (let at = 1; at < parts.length; at += 1) {
    const icon = fileIcon(`file.${parts.slice(at).join(".")}`);
    if (icon.token !== "default") return use(icon);
  }
  return undefined;
}
use(fileIcon("file"));

const quote = (value: string) => `##"${value}"##`;
const table = (values: Record<string, string>) =>
  Object.entries(values)
    .map(([key, value]) => `${key}|${value}`)
    .join("\n");
const cases = brands.map(([name, svg]) => {
  const [light, dark] = (["light", "dark"] as const).map((look) =>
    overlays(sharpMasks(paint(svg, look))),
  );
  return `    case .${name}: (${quote(light!)}, ${light === dark ? "nil" : quote(dark!)})`;
});

NodeFS.writeFileSync(
  new URL("../Sources/T3App/BrandData.swift", import.meta.url),
  `// Generated by harness/gen-brands.ts from the web's icon components and file-tree icons. Do not edit.

/// The web's own icons, by component name without \`Icon\`; \`host…\` are source control hosts.
enum Brand: String, CaseIterable {
${brands.map(([name]) => `  case ${name}`).join("\n")}

  /// The drawing for light and, when it differs, for dark.
  var svg: (light: String, dark: String?) {
    switch self {
${cases.join("\n")}
    }
  }

  /// By contracts \`EditorId\`.
  static let editors: [String: Brand] = [
${editors.map(([id, name]: [string, string]) => `    "${id}": .${caseName(name)},`).join("\n")}
  ]
}

enum FileIconData {
  /// "file name|icon" and "extension|icon", lower case.
  static let names = """
${table(byName)}
"""
  static let extensions = """
${table(byExtension)}
"""
  static let svgs: [String: String] = [
${Object.entries(files)
  .map(([key, svg]) => `    "${key}": #"""\n${svg}\n"""#,`)
  .join("\n")}
  ]
}
`,
);
console.log(`${brands.length} brands, ${Object.keys(files).length} file icons`);
