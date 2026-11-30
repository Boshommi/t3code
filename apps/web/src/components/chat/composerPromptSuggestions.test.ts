import { describe, expect, it } from "vite-plus/test";

import {
  buildPromptSuggestionCorpus,
  findPromptCompletion,
  searchPromptSuggestions,
} from "./composerPromptSuggestions";

describe("buildPromptSuggestionCorpus", () => {
  it("puts the open thread's newest prompts first and drops duplicates", () => {
    const corpus = buildPromptSuggestionCorpus(
      [
        { id: "1", prompt: "fix lint" },
        { id: "2", prompt: "review PR 12" },
      ],
      ["review PR 12", "explain the diff", "fix lint", ""],
    );
    expect(corpus).toEqual(["review PR 12", "fix lint", "explain the diff"]);
  });
});

describe("findPromptCompletion", () => {
  const corpus = ["Review PR 12 and make sure tests pass", "review the docs", "rev"];

  it("completes the newest prompt that starts with the typed text, ignoring case", () => {
    expect(findPromptCompletion(corpus, "review")).toBe(" PR 12 and make sure tests pass");
    expect(findPromptCompletion(corpus, "review t")).toBe("he docs");
  });

  it("needs a few characters and something left to add", () => {
    expect(findPromptCompletion(corpus, "re")).toBeNull();
    expect(findPromptCompletion(corpus, "review the docs")).toBeNull();
    expect(findPromptCompletion(corpus, "deploy")).toBeNull();
  });
});

describe("searchPromptSuggestions", () => {
  const corpus = [
    "deploy the preview",
    "review PR 12 and make sure tests pass",
    "make sure the build is green",
    "review the docs",
  ];

  it("requires every term and ranks contiguous matches above scattered ones", () => {
    expect(searchPromptSuggestions(corpus, "make sure", 10)).toEqual([
      "make sure the build is green",
      "review PR 12 and make sure tests pass",
    ]);
    expect(searchPromptSuggestions(corpus, "rev mksure", 10)).toEqual([
      "review PR 12 and make sure tests pass",
    ]);
  });

  it("lists the newest prompts for an empty query", () => {
    expect(searchPromptSuggestions(corpus, "  ", 2)).toEqual(corpus.slice(0, 2));
  });
});
