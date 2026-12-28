// Runs a few of the web's settings modules in Node. Import this before `import()`ing one of them.
import * as NodeFS from "node:fs";
import * as NodeModule from "node:module";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

export const WEB = NodeURL.fileURLToPath(new URL("../../web/src/", import.meta.url));

/** The web's modules that run for real; the rest of what they import is stubbed. */
const REAL = new Set([
  "components/settings/settingsSearch.ts",
  "components/settings/KeybindingsSettings.logic.ts",
  "components/usage/usageShortcuts.ts",
  "keybindings.ts",
]);
const STUBS: Record<string, string> = {
  isElectron: "true",
  isMacPlatform: "() => true",
  isWindowsPlatform: "() => false",
  SUPPORTED_LOCALES: "[]",
};
/** Messages stay plain English: `msg("x")`, msg`x ${{ name: value }}` and msg({ context })`x`. */
const GT = `
const fill = (parts, ...values) => parts.reduce((text, part, index) => text + Object.values(values[index - 1])[0] + part);
export const msg = (first, ...rest) => typeof first === "string" ? first : Array.isArray(first) ? fill(first, ...rest) : (parts, ...values) => fill(parts, ...values);
export const mSource = (message) => message;
export const getMessages = () => mSource, useMessages = getMessages, useGT = getMessages, part = msg, plural = () => "";
`;
const module = (source: string) => `data:text/javascript,${encodeURIComponent(source)}`;

NodeModule.registerHooks({
  resolve(specifier, context, next) {
    const parent = context.parentURL;
    if (!parent?.includes("/apps/web/src/")) return next(specifier, context);
    if (specifier === "gt-react") return { url: module(GT), shortCircuit: true };
    if (/^(@t3tools|effect)\//.test(specifier))
      return next(specifier, { ...context, parentURL: import.meta.url });
    const from = NodeURL.fileURLToPath(parent);
    const target = specifier.startsWith("~/")
      ? NodePath.join(WEB, specifier.slice(2))
      : NodePath.resolve(NodePath.dirname(from), specifier);
    const file = `${NodePath.relative(WEB, target)}.ts`;
    if (specifier.startsWith(".") || specifier.startsWith("~/")) {
      if (REAL.has(file))
        return { url: NodeURL.pathToFileURL(NodePath.join(WEB, file)).href, shortCircuit: true };
      if (file === "lib/utils.ts")
        return {
          url: module(
            `export { normalizeSearchText } from ${JSON.stringify(import.meta.resolve("@t3tools/shared/searchRanking"))}; export const isMacPlatform = () => true, isWindowsPlatform = () => false;`,
          ),
          shortCircuit: true,
        };
    }
    const names = [
      ...NodeFS.readFileSync(from, "utf8").matchAll(/import\s+\{([^}]*)\}\s+from\s+"([^"]+)"/g),
    ]
      .filter(([, , source]) => source === specifier)
      .flatMap(([, list]) => list!.split(","))
      .map((name) => name.trim().split(" as ")[0]!)
      .filter((name) => name !== "" && !name.startsWith("type "));
    return {
      url: module(
        names.map((name) => `export const ${name} = ${STUBS[name] ?? "undefined"};`).join("\n"),
      ),
      shortCircuit: true,
    };
  },
});
