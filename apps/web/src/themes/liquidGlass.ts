/* oxlint-disable t3code/no-untranslated-copy -- Colors and CSS are values, not copy. Like other built-in theme names, the label is not translated. */
import { type ThemeDefinition, type WEB_ONLY_THEME_IDS } from "@t3tools/shared/themePalettes";

// No rule adds a backdrop filter: the app's glass surfaces keep their stock blur, and the floating
// sidebar is a translucent fill over the canvas, so this costs no more GPU than the stock theme.
// Theme CSS is unlayered and applies after the app's layered styles, so these rules outrank the
// utilities they restyle. themeCssHooks.test.ts fails when a selector here leaves the source.
const css = `
/*
 * Liquid Glass: glass stays on the navigation and control layer (the sidebar, the composer, and
 * floating menus, popovers, and dialogs). Content keeps its opaque surfaces.
 */

:root {
  --radius: 0.75rem;
  --glass-saturation: 1.8;
  --glass-panel-inset: 0.5rem;
  /* Concentric: sidebar rows sit one content inset inside the panel edge. */
  --glass-panel-radius: calc(var(--control-radius) + var(--sidebar-content-inset));
  --glass-edge: color-mix(in srgb, var(--foreground) 9%, transparent);
  --glass-rim: inset 0 1px 0 0 rgb(255 255 255 / 70%), inset 0 0 0 1px rgb(255 255 255 / 30%);
  --glass-shadow: 0 12px 32px -14px rgb(0 0 0 / 24%);
}

:root.dark {
  --glass-saturation: 1.5;
  --glass-edge: rgb(255 255 255 / 10%);
  --glass-rim: inset 0 1px 0 0 rgb(255 255 255 / 14%), inset 0 0 0 1px rgb(255 255 255 / 5%);
  --glass-shadow: 0 16px 40px -14px rgb(0 0 0 / 70%);
}

/* The sidebar floats as a panel inset from the window edges. The phone sheet keeps its edges. */
[data-app-sidebar][data-slot="sidebar-container"] {
  padding: var(--glass-panel-inset);
  border-width: 0;
}

[data-app-sidebar] > [data-slot="sidebar-inner"] {
  overflow: hidden;
  border-radius: var(--glass-panel-radius);
  background-color: color-mix(in srgb, var(--sidebar) 82%, transparent);
  box-shadow:
    var(--glass-rim),
    0 0 0 1px var(--glass-edge),
    var(--glass-shadow);
}

/* Keeps the brand row on the window's titlebar line, level with the chat header, despite the inset. */
[data-app-sidebar][data-slot="sidebar-container"] [data-sidebar-titlebar] {
  margin-top: calc(var(--glass-panel-inset) * -1);
}

[data-slot="composer-shell"] {
  --chat-composer-outline: var(--glass-edge);
}

/* An attached banner widens the card past the input, which then draws its own edge. */
[data-slot="composer-shell"]:not(:has([data-composer-banner-surface="attached"]))
  [data-slot="composer-host"] {
  box-shadow: var(--glass-rim), var(--glass-shadow);
}

:is(.dropdown-glass, .dialog-glass, .surface-glass, .alert-glass) {
  border-color: var(--glass-edge);
  box-shadow: var(--glass-rim), var(--glass-shadow);
}

@media (prefers-reduced-transparency: reduce) {
  /* !important: the Glass opacity setting writes these inline. */
  :root {
    --glass-opacity: 100% !important;
    --glass-blur: 0px !important;
  }

  [data-app-sidebar] > [data-slot="sidebar-inner"] {
    background-color: var(--sidebar);
  }
}

@media (prefers-contrast: more) {
  :root,
  :root.dark {
    --glass-opacity: 96% !important;
    --glass-edge: color-mix(in srgb, var(--foreground) 40%, transparent);
  }
}
`;

/** Web and desktop only: its look is theme CSS, which mobile cannot render. */
export const LIQUID_GLASS_THEME: ThemeDefinition = {
  id: "liquid-glass" satisfies (typeof WEB_ONLY_THEME_IDS)[number],
  label: "Liquid Glass",
  appearance: "light",
  colors: {
    canvas: "oklch(0.970714 0.002651 286.35)",
    chrome: "oklch(0.970714 0.002651 286.35)",
    toolbar: "oklch(0.970714 0.002651 286.35)",
    toolbarForeground: "oklch(0.231576 0.003805 286.099)",
    toolbarBorder: "oklch(0.883398 0.005432 286.288)",
    toolbarControl: "oklch(0.932432 0.006701 286.269)",
    toolbarControlForeground: "oklch(0.231576 0.003805 286.099)",
    toolbarControlHover: "oklch(0.895939 0.006769 286.262)",
    surface: "oklch(0.988648 0.002638 286.351)",
    surfaceRaised: "oklch(1 0 0)",
    surfaceOverlay: "oklch(1 0 0)",
    text: "oklch(0.231576 0.003805 286.099)",
    textMuted: "oklch(0.539901 0.007695 286.139)",
    border: "oklch(0.917271 0.006729 286.266)",
    input: "oklch(0.865242 0.006829 286.256)",
    focus: "oklch(0.602765 0.217712 257.424)",
    accent: "oklch(0.602765 0.217712 257.424)",
    accentForeground: "oklch(1 0 0)",
    secondary: "oklch(0.932432 0.006701 286.269)",
    secondaryForeground: "oklch(0.231576 0.003805 286.099)",
    muted: "oklch(0.944229 0.005342 286.297)",
    mutedForeground: "oklch(0.539901 0.007695 286.139)",
    placeholder: "oklch(0.557176 0.007634 286.149)",
    secondaryLabel: "oklch(0.539901 0.007695 286.139)",
    iconMuted: "oklch(0.539901 0.007695 286.139)",
    error: "oklch(0.654215 0.232135 28.659)",
    errorForeground: "oklch(0.552875 0.22549 27.269)",
    errorSurface: "oklch(0.956016 0.018724 25.604)",
    warning: "oklch(0.76524 0.175207 62.574)",
    warningForeground: "oklch(0.547366 0.147079 48.886)",
    warningSurface: "oklch(0.971734 0.023076 75.863)",
    update: "oklch(0.602765 0.217712 257.424)",
    updateForeground: "oklch(0.495775 0.173947 257.604)",
    updateSurface: "oklch(0.951339 0.023416 256.101)",
    accentSurface: "oklch(0.951339 0.023416 256.101)",
    accentSurfaceForeground: "oklch(0.444543 0.156753 258.068)",
    messageSurface: "oklch(0.935457 0.006696 286.27)",
    messageForeground: "oklch(0.231576 0.003805 286.099)",
    messageAction: "oklch(0.602765 0.217712 257.424)",
    messageActionForeground: "oklch(1 0 0)",
    messageActionHover: "oklch(0.529627 0.189866 257.243)",
    codeBackground: "oklch(0.953556 0.006663 286.273)",
    codeForeground: "oklch(0.231576 0.003805 286.099)",
    searchMatchBackground: "oklch(0.915 0.11 85)",
    searchMatchForeground: "oklch(0.216164 0.028283 77.423)",
    searchMatchActiveBackground: "oklch(0.774202 0.151946 74.331)",
    searchMatchActiveForeground: "oklch(0.216164 0.028283 77.423)",
    sidebar: "oklch(0.9415 0.006685 286.271)",
    sidebarForeground: "oklch(0.231576 0.003805 286.099)",
    sidebarMutedForeground: "oklch(0.539901 0.007695 286.139)",
    sidebarControlSurface: "oklch(1 0 0)",
    sidebarRowHover: "oklch(0.902341 0.008111 286.236)",
    sidebarRowActive: "oklch(0.871998 0.009549 286.2)",
    sidebarRowSelected: "oklch(0.88735 0.009507 286.204)",
    sidebarBorder: "oklch(0.883398 0.005432 286.288)",
    terminalBackground: "oklch(0.970714 0.002651 286.35)",
    terminalForeground: "oklch(0.231576 0.003805 286.099)",
    terminalCursor: "oklch(0.602765 0.217712 257.424)",
    terminalSelection: "oklch(0.901672 0.047788 259.102)",
    terminalScrollbar: "oklch(0.831158 0.006898 286.249)",
    terminalScrollbarHover: "oklch(0.752035 0.005657 286.263)",
  },
  variants: {
    dark: {
      canvas: "oklch(0.22728 0.003823 286.092)",
      chrome: "oklch(0.22728 0.003823 286.092)",
      toolbar: "oklch(0.22728 0.003823 286.092)",
      toolbarForeground: "oklch(0.970714 0.002651 286.35)",
      toolbarBorder: "oklch(0.341438 0.003448 286.216)",
      toolbarControl: "oklch(0.293901 0.003582 286.177)",
      toolbarControlForeground: "oklch(0.970714 0.002651 286.35)",
      toolbarControlHover: "oklch(0.349196 0.003429 286.221)",
      surface: "oklch(0.256955 0.003706 286.136)",
      surfaceRaised: "oklch(0.293901 0.003582 286.177)",
      surfaceOverlay: "oklch(0.293901 0.003582 286.177)",
      text: "oklch(0.970714 0.002651 286.35)",
      textMuted: "oklch(0.68124 0.007254 286.206)",
      border: "oklch(0.341438 0.003448 286.216)",
      input: "oklch(0.402375 0.003308 286.25)",
      focus: "oklch(0.624254 0.205577 255.486)",
      accent: "oklch(0.624254 0.205577 255.486)",
      accentForeground: "oklch(1 0 0)",
      secondary: "oklch(0.293901 0.003582 286.177)",
      secondaryForeground: "oklch(0.970714 0.002651 286.35)",
      muted: "oklch(0.293901 0.003582 286.177)",
      mutedForeground: "oklch(0.68124 0.007254 286.206)",
      placeholder: "oklch(0.648309 0.007346 286.193)",
      secondaryLabel: "oklch(0.68124 0.007254 286.206)",
      iconMuted: "oklch(0.68124 0.007254 286.206)",
      error: "oklch(0.663303 0.22361 28.292)",
      errorForeground: "oklch(0.707322 0.184697 25.944)",
      errorSurface: "oklch(0.274891 0.042529 24.736)",
      warning: "oklch(0.782365 0.171055 67.223)",
      warningForeground: "oklch(0.820286 0.15236 73.25)",
      warningSurface: "oklch(0.303001 0.042824 79.494)",
      update: "oklch(0.624254 0.205577 255.486)",
      updateForeground: "oklch(0.724542 0.145147 255.343)",
      updateSurface: "oklch(0.282884 0.067603 254.425)",
      accentSurface: "oklch(0.282884 0.067603 254.425)",
      accentSurfaceForeground: "oklch(0.909781 0.044013 256.786)",
      messageSurface: "oklch(0.293901 0.003582 286.177)",
      messageForeground: "oklch(0.970714 0.002651 286.35)",
      messageAction: "oklch(0.624254 0.205577 255.486)",
      messageActionForeground: "oklch(1 0 0)",
      messageActionHover: "oklch(0.666856 0.180599 253.716)",
      codeBackground: "oklch(0.256955 0.003706 286.136)",
      codeForeground: "oklch(0.970714 0.002651 286.35)",
      searchMatchBackground: "oklch(0.55 0.1 85)",
      searchMatchForeground: "oklch(0.970151 0 0)",
      searchMatchActiveBackground: "oklch(0.774202 0.151946 74.331)",
      searchMatchActiveForeground: "oklch(0.216164 0.028283 77.423)",
      sidebar: "oklch(0.269409 0.003662 286.151)",
      sidebarForeground: "oklch(0.970714 0.002651 286.35)",
      sidebarMutedForeground: "oklch(0.68124 0.007254 286.206)",
      sidebarControlSurface: "oklch(0.349196 0.003429 286.221)",
      sidebarRowHover: "oklch(0.313925 0.003522 286.195)",
      sidebarRowActive: "oklch(0.349196 0.003429 286.221)",
      sidebarRowSelected: "oklch(0.333636 0.003468 286.21)",
      sidebarBorder: "oklch(0.341438 0.003448 286.216)",
      terminalBackground: "oklch(0.22728 0.003823 286.092)",
      terminalForeground: "oklch(0.970714 0.002651 286.35)",
      terminalCursor: "oklch(0.624254 0.205577 255.486)",
      terminalSelection: "oklch(0.358859 0.080063 256.716)",
      terminalScrollbar: "oklch(0.402375 0.003308 286.25)",
      terminalScrollbarHover: "oklch(0.500704 0.004699 286.229)",
    },
  },
  css,
};
