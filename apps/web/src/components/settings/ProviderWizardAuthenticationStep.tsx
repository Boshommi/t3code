import { useAtomValue } from "@effect/atom-react";
import type { EnvironmentId } from "@t3tools/contracts/baseSchemas";
import type {
  ProviderInstanceEnvironmentVariable,
  ProviderInstanceId,
} from "@t3tools/contracts/providerInstance";
import { getProviderClient } from "@t3tools/client-runtime/provider-clients";
import {
  nextProviderEnvironmentWithFieldSecret,
  nextProviderEnvironmentWithFieldValue,
  providerEnvironmentWithoutNames,
} from "@t3tools/client-runtime/provider-environment-variables";
import {
  managedInstanceLocks,
  signInKeyText,
  withProviderEnvironment,
} from "@t3tools/client-runtime/provider-instance-settings";
import {
  isProviderSignedIn,
  isProviderSignInActive,
  providerNames,
} from "@t3tools/client-runtime/provider-sign-in";
import { getProviderInstanceSummary } from "@t3tools/client-runtime/provider-status";
import {
  isProviderCheckPending,
  isProviderSnapshotHealthy,
} from "@t3tools/client-runtime/state/provider-instance-display";
import { useGT, useMessages } from "gt-react";
import { useState } from "react";

import {
  useEnvironmentSettings,
  usePersistEnvironmentProviderInstanceMutation,
} from "../../hooks/useSettings";
import { useManagedPolicy } from "../../state/managedPolicy";
import { useEnvironmentQuery } from "../../state/query";
import { providersIgnoringCheckedAtAtom, serverEnvironment } from "../../state/server";
import { Alert, AlertDescription } from "../ui/alert";
import { Button } from "../ui/button";
import { WizardFooter, WizardPanel } from "../ui/wizard";
import { ProviderAuthenticationSection, SignInStatus } from "./ProviderAuthenticationSection";
import {
  ProviderSignInKeyRow,
  readProviderEnvironmentVariable,
} from "./ProviderEnvironmentSection";
import { ProviderSetupSection } from "./ProviderSetupSection";
import { useSecretSources } from "./SecretSourceInput";
import { SettingsGroup } from "./SettingsGroup";
import { SettingsRow } from "./settingsLayout";

export function ProviderWizardAuthenticationStep({
  environmentId,
  environmentLabel,
  instanceId,
  onFinish,
}: {
  readonly environmentId: EnvironmentId;
  readonly environmentLabel: string;
  readonly instanceId: ProviderInstanceId;
  readonly onFinish: () => void;
}) {
  const gt = useGT();
  const m = useMessages();
  const provider = useAtomValue(providersIgnoringCheckedAtAtom(environmentId), (providers) =>
    providers.find((candidate) => candidate.instanceId === instanceId),
  );
  const query = useEnvironmentQuery(
    serverEnvironment.providerAuthState({ environmentId, input: { instanceId } }),
    m,
  );
  const settings = useEnvironmentSettings(environmentId);
  const persistProviderInstance = usePersistEnvironmentProviderInstanceMutation(environmentId);
  const secretSources = useSecretSources(environmentId);
  const managedPolicy = useManagedPolicy(environmentId);
  const [enteringKey, setEnteringKey] = useState(false);

  const instance = settings.providerInstances?.[instanceId];
  const driverOption = getProviderClient(instance?.driver ?? provider?.driver);
  const signInKey = driverOption?.signInKey && signInKeyText(driverOption.signInKey, m);
  const keyVariable =
    signInKey && readProviderEnvironmentVariable(instance?.environment, signInKey.name);
  const instanceLocks = instance
    ? managedInstanceLocks(managedPolicy, instance.driver, m)
    : undefined;

  const updateEnvironment = async (
    environment: ReadonlyArray<ProviderInstanceEnvironmentVariable>,
  ) => {
    if (!instance) return false;
    const result = await persistProviderInstance({
      operation: "upsert",
      instanceId,
      instance: withProviderEnvironment(instance, environment),
    });
    return result._tag === "Success";
  };

  const signInKeyChoice =
    signInKey && instance ? { ...signInKey, onUse: () => setEnteringKey(true) } : undefined;
  const showKeyRow =
    signInKey !== undefined && instance !== undefined && (enteringKey || keyVariable !== undefined);
  const keyRow = showKeyRow ? (
    <ProviderSignInKeyRow
      signInKey={signInKey}
      variable={keyVariable}
      managedReason={
        instanceLocks?.wholeEnvironment || instanceLocks?.environmentNames.has(signInKey.name)
          ? instanceLocks.reason
          : undefined
      }
      readOnly={false}
      secretSources={secretSources}
      environmentId={environmentId}
      onChange={(value) =>
        updateEnvironment(
          nextProviderEnvironmentWithFieldValue(instance.environment, signInKey, value),
        )
      }
      onSecretChange={(secret) =>
        updateEnvironment(
          nextProviderEnvironmentWithFieldSecret(instance.environment, signInKey, secret),
        )
      }
      onClose={() => {
        setEnteringKey(false);
        if (keyVariable === undefined) return;
        return updateEnvironment(
          providerEnvironmentWithoutNames(instance.environment, new Set([signInKey.name])),
        );
      }}
    />
  ) : undefined;

  const auth = query.data;
  const active = isProviderSignInActive(auth);
  const signedIn = provider !== undefined && isProviderSignedIn(provider, auth);
  const checking =
    provider === undefined ||
    isProviderCheckPending(provider) ||
    (!showKeyRow && provider.installed && !signedIn && !query.error && auth?.methods === undefined);
  const canAuthenticate = (auth?.methods?.length ?? 0) > 0;
  const needsAccount =
    provider !== undefined &&
    !checking &&
    (canAuthenticate ||
      active ||
      signedIn ||
      provider.auth.status === "unauthenticated" ||
      !isProviderSnapshotHealthy(provider));
  const done = signedIn || (!showKeyRow && !checking && !needsAccount);
  const keyError =
    showKeyRow &&
    keyVariable !== undefined &&
    provider !== undefined &&
    !isProviderCheckPending(provider) &&
    provider.auth.status === "unauthenticated"
      ? provider.message
      : undefined;

  return (
    <>
      <WizardPanel className="min-h-72">
        <SettingsGroup variant="plain">
          {provider?.setup?.canInstall ? (
            // Installs the provider's CLI first when it is missing, then signs in.
            <ProviderSetupSection
              environmentId={environmentId}
              environmentLabel={environmentLabel}
              instanceId={instanceId}
              provider={provider}
              enabled={provider.enabled}
              readOnly={false}
              displayName={provider.displayName ?? provider.driver}
              signInKey={signInKeyChoice}
              keyRow={keyRow}
            />
          ) : keyRow ? (
            <>
              {keyRow}
              {keyVariable !== undefined ? (
                provider === undefined || isProviderCheckPending(provider) ? (
                  <SettingsRow
                    title={gt`Status`}
                    description={<SignInStatus busy>{gt`Checking sign-in…`}</SignInStatus>}
                  />
                ) : signedIn ? (
                  <SettingsRow
                    title={gt`Status`}
                    description={getProviderInstanceSummary(provider, provider.enabled, m).headline}
                  />
                ) : null
              ) : null}
            </>
          ) : provider && needsAccount ? (
            <ProviderAuthenticationSection
              environmentId={environmentId}
              environmentLabel={environmentLabel}
              instanceId={instanceId}
              provider={{
                ...provider,
                setup: {
                  ...provider.setup,
                  canInstall: provider.setup?.canInstall ?? false,
                  canAuthenticate:
                    canAuthenticate ||
                    (auth?.methods === undefined && provider.setup?.canAuthenticate === true),
                },
              }}
              readOnly={false}
              signInKey={signInKeyChoice}
            />
          ) : (
            <SettingsRow
              title={gt`Account`}
              description={
                checking ? (
                  <SignInStatus busy>{gt`Checking how to sign in…`}</SignInStatus>
                ) : (
                  gt`No sign-in needed. ${{ provider: providerNames(provider!).name }} is ready.`
                )
              }
            />
          )}
        </SettingsGroup>
        {keyError ? (
          <Alert variant="error" className="mt-3">
            <AlertDescription>{keyError}</AlertDescription>
          </Alert>
        ) : null}
      </WizardPanel>
      <WizardFooter>
        <Button
          size="sm"
          variant={done ? "default" : "outline"}
          disabled={active}
          onClick={onFinish}
        >
          {done ? gt`Done` : gt`Skip for now`}
        </Button>
      </WizardFooter>
    </>
  );
}
