/**
 * The secret check on text agents add to the notebook. It looks for credentials by their shape: tokens
 * with a known prefix, private key blocks, and "password: value" style assignments whose value isn't an
 * obvious placeholder. Refusals name the kind and the line, never the value.
 */

/** What the check found. The value stays inside this module. */
export interface SecretFinding {
  kind: string;
  /** 1-based, in the text as it will be saved. */
  line: number;
}

interface Match extends SecretFinding {
  value: string;
}

/** Tokens with a prefix of their own. Order matters only for the names: each line reports each value once. */
const TOKENS: { kind: string; pattern: RegExp }[] = [
  { kind: "GitHub token", pattern: /\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})\b/g },
  { kind: "Anthropic API key", pattern: /\bsk-ant-[A-Za-z0-9_-]{20,}/g },
  { kind: "API key", pattern: /\bsk-(?!ant-)[A-Za-z0-9_-]{20,}/g },
  { kind: "AWS access key", pattern: /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g },
  { kind: "Slack token", pattern: /\bxox[abprs]-[A-Za-z0-9-]{10,}/g },
  { kind: "Google API key", pattern: /\bAIza[0-9A-Za-z_-]{35}(?![0-9A-Za-z_-])/g },
  { kind: "private key", pattern: /-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----/g },
];

/**
 * A name ending in password, passwd, api key, secret or token, then ":" or "=" (not "=="), then a value.
 * Quotes and Markdown emphasis around the name and before the value are allowed: "api_key": "...",
 * **Password:** ... The value is a quoted string or a run of non-space characters.
 */
const ASSIGNMENT =
  /(?<![A-Za-z0-9])[A-Za-z0-9_-]*?(password|passwd|api[_-]?key|secret|token)["'`*_]*\s*[:=](?!=)\s*(?:\*\*|__|\*|_)?\s*(?:"([^"\n]*)"|'([^'\n]*)'|`([^`\n]*)`|(\S*))/gi;

const KIND_OF_NAME: Record<string, string> = { password: "password", passwd: "password", secret: "secret", token: "token" };

/** Words that stand in for a value in examples and templates. */
const PLACEHOLDER_WORDS = new Set([
  "", "changeme", "change-me", "change_me", "none", "null", "nil", "undefined", "redacted", "placeholder", "hidden",
  "tbd", "todo", "n/a", "na", "example", "password", "secret", "token", "true", "false", "empty",
]);

/** Values that are clearly not a credential: placeholders, masks and references to one kept elsewhere. */
function isPlaceholder(raw: string): boolean {
  const value = raw.trim().replace(/[,;.]+$/, "");
  const lower = value.toLowerCase();
  if (PLACEHOLDER_WORDS.has(lower)) return true;
  if (/^[*•.xX#_-]+$/.test(value)) return true;
  if (/xxx/i.test(value) || /example/i.test(value)) return true;
  if (value.startsWith("<") || lower.startsWith("your")) return true;
  // References: ${VAR}, $VAR, {{ var }}, %VAR%, process.env.X, os.environ["X"], os.getenv("X"), ENV["X"].
  if (/^(\$|\{\{|%)/.test(value)) return true;
  if (/^(process\.env|os\.environ|os\.getenv|getenv\(|env\.|env\[)/i.test(value)) return true;
  return false;
}

/** A token whose body is a mask (all one character, or x's, or the word EXAMPLE) is an example. */
function isExampleToken(value: string): boolean {
  const body = value.replace(/^(?:gh[pousr]_|github_pat_|sk-ant-|sk-|AKIA|ASIA|xox[abprs]-|AIza)/, "");
  return /x{4,}/i.test(body) || /example/i.test(body) || /^(.)\1*$/.test(body);
}

function matches(text: string): Match[] {
  const found: Match[] = [];
  text.split("\n").forEach((line, index) => {
    const number = index + 1;
    const here: Match[] = [];
    for (const { kind, pattern } of TOKENS) {
      for (const match of line.matchAll(pattern)) {
        if (kind !== "private key" && isExampleToken(match[0])) continue;
        here.push({ kind, line: number, value: match[0] });
      }
    }
    // A line that already holds a known token reports that, not the name it was assigned to.
    if (!here.length) {
      for (const match of line.matchAll(ASSIGNMENT)) {
        const value = match[2] ?? match[3] ?? match[4] ?? match[5] ?? "";
        if (isPlaceholder(value)) continue;
        const name = match[1].toLowerCase();
        here.push({ kind: KIND_OF_NAME[name] ?? "API key", line: number, value: match[0] });
      }
    }
    found.push(...here);
  });
  return found;
}

/** Every secret in a text, by kind and line. */
export function findSecrets(text: string): SecretFinding[] {
  return matches(text).map(({ kind, line }) => ({ kind, line }));
}

/**
 * The secrets the new text adds to the old: those whose value the old text didn't already hold. So a note
 * that already has a secret can still be edited, even on that line, and lines are counted in the new text.
 */
export function addedSecrets(oldText: string | undefined, newText: string): SecretFinding[] {
  const before = oldText ?? "";
  return matches(newText).filter((m) => !before.includes(m.value)).map(({ kind, line }) => ({ kind, line }));
}

const article = (kind: string) => (/^[aeiou]/i.test(kind) && !/^one/i.test(kind) ? "an" : "a");

/** The refusal: what looks like a secret, and where, in plain words. Never the value. */
export function secretRefusal(found: SecretFinding[], where: string): string {
  const parts = found.slice(0, 5).map((f) => `${article(f.kind)} ${f.kind} on line ${f.line}`);
  const more = found.length > 5 ? `, and ${found.length - 5} more` : "";
  const list = parts.length > 1 ? `${parts.slice(0, -1).join(", ")} and ${parts.at(-1)}` : parts[0];
  return `Nothing was saved: this looks like ${list}${more} of ${where}. Never put passwords, tokens or keys in the notebook. If you are sure it isn't a secret, send it again with not_a_secret: true.`;
}
