// Decodes every command the Swift app builds with the contract's JSON codec.
import { runParity } from "./parity.ts";
import { OrchestrationV2Command } from "@t3tools/contracts/orchestrationV2";
import * as Schema from "effect/Schema";

const decode = Schema.decodeUnknownSync(Schema.toCodecJson(OrchestrationV2Command));
const commands = runParity("commands");
let failed = 0;
for (const command of commands) {
  try {
    decode(command);
  } catch (error: any) {
    failed += 1;
    process.exitCode = 1;
    console.log(`FAIL ${command.type}: ${String(error.message).split("\n").slice(0, 2).join(" ")}`);
  }
}
console.log(
  `${commands.length - failed}/${commands.length} sidebar commands decode as OrchestrationV2Command`,
);

// Pull request RPC inputs, by the method they are sent to.
import {
  PullRequestActionInput,
  PullRequestArtifactsInput,
  PullRequestCommentInput,
  PullRequestCommentUpdateInput,
  PullRequestDiffFileContentsInput,
  PullRequestDiffInput,
  PullRequestFilterOptionsInput,
  PullRequestInvalidateInput,
  PullRequestLabelChangeInput,
  PullRequestListInput,
  PullRequestListStatsInput,
  PullRequestReactionInput,
  PullRequestRef,
  PullRequestReviewerCandidatesInput,
  PullRequestReviewerRequestInput,
  PullRequestSetFilesViewedInput,
  PullRequestSubmitReviewInput,
  PullRequestThreadCommentsInput,
  PullRequestThreadReplyInput,
  PullRequestThreadResolutionInput,
  PullRequestUpdateInput,
} from "@t3tools/contracts/pullRequest";
import {
  OrchestrationGetFullThreadDiffInput,
  OrchestrationGetTurnDiffInput,
} from "@t3tools/contracts/checkpointDiff";
import { GitRunStackedActionInput, VcsListRefsInput } from "@t3tools/contracts/git";
import {
  ReviewBranchCommitsInput,
  ReviewDiffFileContentsInput,
  ReviewDiffPreviewInput,
} from "@t3tools/contracts/review";
const inputs: Record<string, Schema.Top> = {
  "pullRequests.list": PullRequestListInput,
  "pullRequests.detail": PullRequestRef,
  "pullRequests.diff": PullRequestDiffInput,
  "pullRequests.comment": PullRequestCommentInput,
  "pullRequests.submitReview": PullRequestSubmitReviewInput,
  "pullRequests.runAction": PullRequestActionInput,
  "pullRequests.listStats": PullRequestListStatsInput,
  "pullRequests.filterOptions": PullRequestFilterOptionsInput,
  "pullRequests.activity": PullRequestRef,
  "pullRequests.checks": PullRequestRef,
  "pullRequests.stack": PullRequestRef,
  "pullRequests.filesViewed": PullRequestRef,
  "pullRequests.labelCandidates": PullRequestRef,
  "pullRequests.reviewGuide": PullRequestRef,
  "pullRequests.generateReviewGuide": PullRequestRef,
  "pullRequests.update": PullRequestUpdateInput,
  "pullRequests.updateComment": PullRequestCommentUpdateInput,
  "pullRequests.threadComments": PullRequestThreadCommentsInput,
  "pullRequests.replyToThread": PullRequestThreadReplyInput,
  "pullRequests.setThreadResolution": PullRequestThreadResolutionInput,
  "pullRequests.setReaction": PullRequestReactionInput,
  "pullRequests.reviewerCandidates": PullRequestReviewerCandidatesInput,
  "pullRequests.requestReviewers": PullRequestReviewerRequestInput,
  "pullRequests.setLabels": PullRequestLabelChangeInput,
  "pullRequests.setFilesViewed": PullRequestSetFilesViewedInput,
  "pullRequests.artifacts": PullRequestArtifactsInput,
  "pullRequests.diffFileContents": PullRequestDiffFileContentsInput,
  "pullRequests.invalidate": PullRequestInvalidateInput,
  "review.getDiffPreview": ReviewDiffPreviewInput,
  "git.runStackedAction": GitRunStackedActionInput,
  "orchestration.getTurnDiff": OrchestrationGetTurnDiffInput,
  "orchestration.getFullThreadDiff": OrchestrationGetFullThreadDiffInput,
  "review.getBranchCommits": ReviewBranchCommitsInput,
  "review.getDiffFileContents": ReviewDiffFileContentsInput,
  "vcs.listRefs": VcsListRefsInput,
};
const payloads = runParity("pr-payloads");
let payloadFailures = 0;
for (const { method, payload } of payloads) {
  try {
    Schema.decodeUnknownSync(Schema.toCodecJson(inputs[method] as never), {
      onExcessProperty: "error",
    })(payload);
  } catch (error: any) {
    payloadFailures += 1;
    process.exitCode = 1;
    console.log(`FAIL ${method}: ${String(error.message).split("\n").slice(0, 2).join(" ")}`);
  }
}
console.log(`${payloads.length - payloadFailures}/${payloads.length} pull request inputs decode`);

// Preview (browser panel) RPC inputs.
import {
  PreviewAdjustInput,
  PreviewClearProfileInput,
  PreviewCloseInput,
  PreviewListInput,
  PreviewOpenInput,
  PreviewReportProfilesInput,
  PreviewReportStatusInput,
  PreviewResizeInput,
} from "@t3tools/contracts/preview";
const previewInputs: Record<string, Schema.Top> = {
  "preview.open": PreviewOpenInput,
  "preview.close": PreviewCloseInput,
  "preview.list": PreviewListInput,
  "preview.reportStatus": PreviewReportStatusInput,
  "preview.resize": PreviewResizeInput,
  "preview.adjust": PreviewAdjustInput,
  "preview.reportProfiles": PreviewReportProfilesInput,
  "preview.clearProfile": PreviewClearProfileInput,
};
const previewPayloads = runParity("preview-payloads");
let previewFailures = 0;
for (const { method, payload } of previewPayloads) {
  try {
    Schema.decodeUnknownSync(Schema.toCodecJson(previewInputs[method] as never), {
      onExcessProperty: "error",
    })(payload);
  } catch (error: any) {
    previewFailures += 1;
    process.exitCode = 1;
    console.log(`FAIL ${method}: ${String(error.message).split("\n").slice(0, 2).join(" ")}`);
  }
}
console.log(
  `${previewPayloads.length - previewFailures}/${previewPayloads.length} preview inputs decode`,
);

// Settings window `server.updateSettings` payloads.
import { ProviderInstanceMutation } from "@t3tools/contracts/providerInstance";
import { ServerSettingsPatch } from "@t3tools/contracts/settings";
const decodeUpdate = Schema.decodeUnknownSync(
  Schema.toCodecJson(
    Schema.Struct({
      patch: ServerSettingsPatch,
      providerInstanceMutation: Schema.optionalKey(ProviderInstanceMutation),
    }),
  ),
  // A misspelled key would otherwise decode and be silently dropped.
  { onExcessProperty: "error" },
);
// The patch types `sourceControlHosts` values as unknown; the GitHub driver owns their shape.
// Not a harness dependency, so it is imported by path.
const { settings: GitHubSettings } =
  await import("../../../packages/source-control-github/src/shared/definition.ts");
const decodeGitHub = Schema.decodeUnknownSync(
  Schema.toCodecJson(GitHubSettings as Schema.Codec<unknown>),
  {
    onExcessProperty: "error",
  },
);
const updates = runParity("settings-patches");
let updateFailures = 0;
for (const update of updates) {
  try {
    decodeUpdate(update);
    const github = update.patch.sourceControlHosts?.github;
    if (github) decodeGitHub(github);
  } catch (error: any) {
    updateFailures += 1;
    process.exitCode = 1;
    console.log(
      `FAIL ${JSON.stringify(update).slice(0, 120)}: ${String(error.message).split("\n").slice(0, 2).join(" ")}`,
    );
  }
}
console.log(`${updates.length - updateFailures}/${updates.length} settings updates decode`);

// Provider sign-in, install and ACP Registry inputs, decoded with each RPC's payload schema.
import {
  AuthCreatePairingCredentialInput,
  AuthRevokeClientSessionInput,
  AuthRevokeConnectDeviceInput,
} from "@t3tools/contracts/auth";
import { EnvironmentCloudPreferencesRequest } from "@t3tools/contracts/environmentHttp";
import { WsRpcGroup } from "@t3tools/contracts/rpc";
const httpInputs: Record<string, unknown> = {
  "/api/auth/pairing-token": AuthCreatePairingCredentialInput,
  "/api/auth/clients/revoke": AuthRevokeClientSessionInput,
  "/api/auth/connect-devices/revoke": AuthRevokeConnectDeviceInput,
  "/api/connect/preferences": EnvironmentCloudPreferencesRequest,
};
const providerPayloads = runParity("provider-payloads");
let providerFailures = 0;
for (const { method, payload } of providerPayloads) {
  try {
    const schema = httpInputs[method] ?? WsRpcGroup.requests.get(method)?.payloadSchema;
    if (schema === undefined) throw new Error("unknown RPC method");
    Schema.decodeUnknownSync(Schema.toCodecJson(schema as Schema.Codec<unknown>), {
      onExcessProperty: "error",
    })(payload);
  } catch (error: any) {
    providerFailures += 1;
    process.exitCode = 1;
    console.log(`FAIL ${method}: ${String(error.message).split("\n").slice(0, 2).join(" ")}`);
  }
}
console.log(
  `${providerPayloads.length - providerFailures}/${providerPayloads.length} provider setup inputs decode`,
);

// Issue, issue tracker, scheduled task, workflow, thread details and timeline card inputs, decoded with each RPC's payload schema.
for (const [name, subcommand] of [
  ["issue", "issue-payloads"],
  ["scheduled task and workflow", "task-payloads"],
  ["thread details", "details-payloads"],
  ["timeline", "timeline-payloads"],
]) {
  const rpcPayloads = runParity(subcommand!);
  let rpcFailures = 0;
  for (const { method, payload } of rpcPayloads) {
    try {
      const rpc = WsRpcGroup.requests.get(method);
      if (rpc === undefined) throw new Error("unknown RPC method");
      Schema.decodeUnknownSync(Schema.toCodecJson(rpc.payloadSchema as Schema.Codec<unknown>), {
        onExcessProperty: "error",
      })(payload);
    } catch (error: any) {
      rpcFailures += 1;
      process.exitCode = 1;
      console.log(
        `FAIL ${method} ${JSON.stringify(payload).slice(0, 200)}: ${String(error.message).split("\n").slice(0, 2).join(" ")}`,
      );
    }
  }
  console.log(`${rpcPayloads.length - rpcFailures}/${rpcPayloads.length} ${name} inputs decode`);
}
