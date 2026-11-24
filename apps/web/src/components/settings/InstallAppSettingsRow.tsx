import { T, useGT } from "gt-react";

import { promptAppInstall, useAppInstallState } from "../../pwa";
import { Button } from "../ui/button";
import { SettingsRow } from "./settingsLayout";
import { useSearchableSetting } from "./settingsSearch";

export function InstallAppSettingsRow() {
  const searchableSetting = useSearchableSetting();
  const gt = useGT();
  const state = useAppInstallState();
  return (
    <SettingsRow
      {...searchableSetting("install-app")}
      description={
        state === "installed"
          ? gt("T3 Code is running as an installed app.")
          : state === "promptable"
            ? gt("Open T3 Code in its own window, with unread counts on the app icon.")
            : gt(
                "Use your browser's install option, or Share, then Add to Home Screen on iPhone and iPad, to open T3 Code in its own window.",
              )
      }
      control={
        state === "promptable" ? (
          <Button size="sm" variant="outline" onClick={() => void promptAppInstall()}>
            <T>Install</T>
          </Button>
        ) : null
      }
    />
  );
}
