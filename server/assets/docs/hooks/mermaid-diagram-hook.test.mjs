import assert from "node:assert/strict";
import test from "node:test";

const calls = [];
const fakeMermaid = {
  initialize(config) {
    calls.push({ type: "initialize", config });
  },
  run({ nodes }) {
    calls.push({ type: "run", source: nodes[0].textContent });
  },
};

globalThis.window = {
  mermaid: fakeMermaid,
  setTimeout,
  addEventListener() {},
  removeEventListener() {},
};

const { default: MermaidDiagramHook } = await import("./mermaid-diagram-hook.js");

test("renders docs diagrams in Mermaid's strict security level", async () => {
  const hook = Object.create(MermaidDiagramHook);
  hook.el = {
    isConnected: true,
    dataset: {},
    textContent: "  graph LR\n  A --> B  ",
    removeAttribute() {},
  };

  await hook.mounted();

  const initialize = calls.find((call) => call.type === "initialize");
  assert.equal(initialize.config.securityLevel, "strict");
  assert.equal(initialize.config.startOnLoad, false);
  assert.deepEqual(
    calls.filter((call) => call.type === "run").map((call) => call.source),
    ["graph LR\n  A --> B"],
  );
});
