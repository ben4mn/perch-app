/**
 * Who may close a task (task_complete and task_drop): relay.config.json's `agentCompletion`.
 *
 * - "evidence", the default: an agent closes its own tasks freely, and anyone else's (the owner's, pair's,
 *   another agent's, or a task with no owner) only with evidence of at least MIN_EVIDENCE characters.
 * - "own": an agent closes only its own tasks, as before. Everyone else's it proposes with task_propose_done.
 */
export type AgentCompletion = "evidence" | "own";

export const DEFAULT_AGENT_COMPLETION: AgentCompletion = "evidence";

/** The shortest evidence (or reason, for task_drop) that counts, after trimming. */
export const MIN_EVIDENCE = 10;

/**
 * The setting for the config's value, and a line for the log when the value isn't one the Relay knows.
 * A missing key (or null) is the default. Anything else unknown allows less, not more, as a scopes key that
 * isn't a list of names does: the owner who set it meant something, and a typo shouldn't open it up.
 */
export function agentCompletionSetting(value: unknown): { mode: AgentCompletion; notice?: string } {
  if (value === undefined || value === null) return { mode: DEFAULT_AGENT_COMPLETION };
  if (value === "evidence" || value === "own") return { mode: value };
  return {
    mode: "own",
    notice: `relay.config.json's agentCompletion is ${JSON.stringify(value)}, which isn't "evidence" or "own", so agents close only their own tasks. Set it to "evidence" or "own", or leave it out for "evidence".`,
  };
}

/**
 * How an agent may close a task: "free" for its own, "evidence" for anyone else's under the default
 * setting, and "refused" for anyone else's under "own". A task with no owner is anyone else's.
 */
export function closeRule(owner: string | undefined, agent: string, mode: AgentCompletion): "free" | "evidence" | "refused" {
  if (owner === agent) return "free";
  return mode === "evidence" ? "evidence" : "refused";
}
