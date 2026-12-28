// Writes Sources/T3Core/ProviderDefinitions.swift from the clients' provider registry: names,
// badges, sign-in keys, settings fields and marks. Imported by path, since the client runtime is
// not a harness dependency.
import * as NodeFS from "node:fs";
import * as Schema from "effect/Schema";

// Field labels resolve through gt, which must be initialized first.
await import("../../../packages/shared/src/testing/i18n.ts");
const { providerClients } = await import("../../../packages/client-runtime/src/providerClients.ts");
const { deriveProviderSettingsFields } =
  await import("../../../packages/client-runtime/src/providerSettingsForm.ts");
const { resolveProviderInstanceEnabled } =
  await import("../../../packages/contracts/src/settings.ts");

type Icon = NonNullable<(typeof providerClients.definitions)[number]["icon"]>;

const quote = (value: string) => JSON.stringify(value);
const raw = (value: string) => `##"${value}"##`;

function svg(icon: Icon, scheme: "light" | "dark"): string {
  let defs = "";
  const paths = icon.paths.map((path, index) => {
    let fill = (path.fill ?? icon.fill)[scheme];
    if (path.gradient) {
      const { x1, y1, x2, y2, stops } = path.gradient;
      defs += `<linearGradient id="g${index}" gradientUnits="userSpaceOnUse" x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}">${stops
        .map((stop) => `<stop offset="${stop.offset}" stop-color="${stop.color}"/>`)
        .join("")}</linearGradient>`;
      fill = `url(#g${index})`;
    }
    return `<path fill="${fill}"${path.fillRule ? ` fill-rule="${path.fillRule}"` : ""} d="${path.d}"/>`;
  });
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${icon.viewBox}">${defs ? `<defs>${defs}</defs>` : ""}${paths.join("")}</svg>`;
}

// Antigravity's mark is a PNG that only the web's Icons.tsx has.
const png = /ANTIGRAVITY_ICON_DATA_URL =\s*"([^"]+)"/.exec(
  NodeFS.readFileSync(new URL("../../web/src/components/Icons.tsx", import.meta.url), "utf8"),
)?.[1];
if (!png) throw new Error("Icons.tsx no longer has the Antigravity mark");
const mark = (definition: (typeof providerClients.definitions)[number], scheme: "light" | "dark") =>
  definition.icon
    ? raw(svg(definition.icon, scheme))
    : definition.driverKind === "antigravity"
      ? quote(png)
      : "nil";

const field = (model: ReturnType<typeof deriveProviderSettingsFields>[number], visible?: string) =>
  [
    `Field(key: ${quote(model.key)}, title: ${quote(model.label)}`,
    ...(model.description ? [`description: ${quote(model.description)}`] : []),
    ...(model.placeholder ? [`placeholder: ${quote(model.placeholder)}`] : []),
    ...(model.clearWhenEmpty === "persist" ? ["persistEmpty: true"] : []),
    ...(model.short ? ["short: true"] : []),
    ...(model.signIn ? ["signIn: true"] : []),
    ...(model.secret ? ["secret: true"] : []),
    ...(model.acceptsSecretReference ? ["acceptsSecretReference: true"] : []),
    ...(model.options
      ? [
          `options: [${model.options.map((option) => `(${quote(option.value)}, ${quote(option.label)})`).join(", ")}]`,
        ]
      : []),
    ...(visible ? [visible] : []),
  ].join(", ") + ")";

const entries = providerClients.definitions.map((definition) => {
  const visibility = (key: string) => {
    const annotations = definition.settingsSchema.fields[key] as never;
    const rule = visibleWhen(annotations);
    return rule
      ? `visibleWhen: (${quote(rule.field)}, [${rule.values.map(quote).join(", ")}])`
      : undefined;
  };
  const fields = deriveProviderSettingsFields(definition).map((model) =>
    field(model, visibility(model.key)),
  );
  const local =
    definition.driverKind === "acpRegistry"
      ? deriveProviderSettingsFields(definition, { source: "local" }).map((model) => field(model))
      : [];
  const key = definition.signInKey;
  const list = (items: ReadonlyArray<string>) =>
    items.length === 0 ? "[]" : `[\n${items.map((item) => `        ${item},`).join("\n")}\n      ]`;
  return `    ProviderDefinition(
      driver: ${quote(definition.driverKind)}, label: ${quote(definition.label)},
      badge: ${definition.badgeLabel ? quote(definition.badgeLabel) : "nil"}, featured: ${definition.featured !== false},
      enabledByDefault: ${resolveProviderInstanceEnabled({ driver: definition.driverKind })},
      registryAgentIds: [${(definition.acpRegistryAgentIds ?? []).map(quote).join(", ")}],
      installCommand: ${definition.installCommand ? quote(definition.installCommand) : "nil"},
      signInKey: ${
        key
          ? `SignInKey(name: ${quote(key.name)}, label: ${quote(key.label)}, description: ${key.description ? quote(key.description) : "nil"}, placeholder: ${quote(key.placeholder)}, action: ${quote(key.action)}, choice: ${quote(key.choice)})`
          : "nil"
      },
      fields: ${list(fields)},
      localFields: ${list(local)},
      lightMark: ${mark(definition, "light")},
      darkMark: ${mark(definition, "dark")}),`;
});

/** The field's own annotation: `deriveProviderSettingsFields` applies it but does not report it. */
function visibleWhen(schema: never): { field: string; values: ReadonlyArray<string> } | undefined {
  const annotations = Schema.resolveAnnotationsKey(schema) ?? Schema.resolveAnnotations(schema);
  return annotations?.providerSettingsForm?.visibleWhen;
}

NodeFS.writeFileSync(
  new URL("../Sources/T3Core/ProviderDefinitions.swift", import.meta.url),
  `// Generated by harness/gen-providers.ts from packages/client-runtime/src/providerClients.ts. Do not edit.
extension ProviderDefinition {
  /// Add provider's order.
  public static let all: [ProviderDefinition] = [
${entries.join("\n")}
  ]
}
`,
);
