import assert from "node:assert/strict";
import { test } from "node:test";
import { addedSecrets, findSecrets, secretRefusal } from "../src/secrets.js";

/** A key block's first line, put together at run time so no file holds one. */
const keyHeader = (kind = "") => `-----BEGIN ${kind}PRIVATE KEY-----`;

// Values built at run time, so this file holds no string a secret scanner would flag.
const repeat = (chars: string, length: number) => chars.repeat(Math.ceil(length / chars.length)).slice(0, length);
const body36 = repeat("aB3dE5gH7j", 36);

const secrets: [string, string][] = [
  ["GitHub token", `ghp_${body36}`],
  ["GitHub token", `gho_${body36}`],
  ["GitHub token", `ghu_${body36}`],
  ["GitHub token", `ghs_${body36}`],
  ["GitHub token", `ghr_${body36}`],
  ["GitHub token", `github_pat_${repeat("11ABCDEFG0", 22)}_${repeat("aZ9", 59)}`],
  ["Anthropic API key", `sk-ant-api03-${repeat("Ab1-Cd2_Ef3", 90)}`],
  ["API key", `sk-proj-${repeat("Ab1Cd2Ef3", 48)}`],
  ["API key", `sk-${repeat("Ab1Cd2Ef3Gh", 48)}`],
  ["AWS access key", `AKIA${repeat("Q7R2T5W8Y3", 16)}`],
  ["Slack token", `xoxb-${repeat("1234567890", 12)}-${repeat("AbCdEf12", 24)}`],
  ["Slack token", `xoxp-${repeat("1234567890", 12)}`],
  ["Google API key", `AIza${repeat("Sy0Ab1Cd2Ef3", 35)}`],
  ["private key", keyHeader("RSA ")],
  ["private key", keyHeader("OPENSSH ")],
  ["private key", keyHeader()],
  ["password", "password: hunter2"],
  ["password", "DB_PASSWORD=Summer2026!"],
  ["password", "passwd = 'correct horse'"],
  ["password", "**Password:** opensesame"],
  ["API key", 'api_key: "abc123def456"'],
  ["API key", "\"apiKey\": \"q9w8e7r6\""],
  ["secret", "client_secret=s3cr3tvalue"],
  ["token", "token: 9f8e7d6c5b4a"],
  ["token", "https://example.com/hook?token=abc123xyz"],
];

test("each kind of secret is found, by name and line, never by value", () => {
  for (const [kind, value] of secrets) {
    const text = `First line.\n\nSome text ${value} after.\n`;
    const found = findSecrets(text);
    assert.equal(found.length, 1, `${kind}: ${value.slice(0, 12)}`);
    assert.equal(found[0].kind, kind, value.slice(0, 12));
    assert.equal(found[0].line, 3);
    const message = secretRefusal(found, "the note");
    assert.ok(message.includes(kind) && message.includes("line 3"), message);
    assert.ok(!message.includes(value), "the message never holds the value");
    assert.ok(message.includes("not_a_secret"), "it says how to send it anyway");
  }
});

test("placeholders, references and plain words don't trip it", () => {
  const safe = [
    "password: <your password>",
    "password: ***",
    "password: xxx",
    "password: XXXXXXXX",
    "password: changeme",
    "password:",
    "password: \"\"",
    "api_key = ${API_KEY}",
    "api_key: $PERCH_TOKEN",
    "token: {{ token }}",
    "secret = process.env.SECRET",
    "token = os.environ[\"TOKEN\"]",
    "api_key: your-api-key-here",
    "token: <redacted>",
    "password: none",
    `ghp_${"x".repeat(36)}`,
    "AKIAIOSFODNN7EXAMPLE",
    "sk-learn is a library",
    "Rotate the token every month.",
    "tokens: 1500",
    "if token == expected:",
    "The secret is to start early.",
    "Use ghp_ tokens for GitHub, and sk-ant- keys for Anthropic.",
  ];
  for (const line of safe) assert.deepEqual(findSecrets(line), [], line);
});

test("only the text being added is checked", () => {
  const old = "# Setup\n\npassword: hunter2\n\nEnd.\n";
  assert.deepEqual(addedSecrets(old, old + "\nA new line.\n"), [], "the old secret is already there");
  assert.deepEqual(addedSecrets(old, old.replace("End.", "The end.")), [], "an edit elsewhere");
  const found = addedSecrets(old, old + `\nkey: AKIA${"Q7R2T5W8Y3Q7R2T5"}\n`);
  assert.deepEqual(found, [{ kind: "AWS access key", line: 7 }]);
  // A secret already in the text is not new, even on a line that changed or when it is repeated.
  assert.deepEqual(addedSecrets(old, old.replace("password: hunter2", "password: hunter2 (the old one)")), []);
  assert.deepEqual(addedSecrets(old, old + "\npassword: hunter2\n"), []);
  // A different secret on that line is.
  assert.deepEqual(addedSecrets(old, old.replace("hunter2", "hunter3")), [{ kind: "password", line: 3 }]);
  assert.deepEqual(addedSecrets(undefined, "token: 9f8e7d6c5b4a"), [{ kind: "token", line: 1 }]);
  assert.deepEqual(addedSecrets("", "a\nb\npassword: hunter2"), [{ kind: "password", line: 3 }]);
});

test("the refusal names every kind and line, briefly", () => {
  const message = secretRefusal([{ kind: "password", line: 2 }, { kind: "GitHub token", line: 9 }, { kind: "password", line: 12 }], "the details");
  assert.match(message, /a password on line 2/);
  assert.match(message, /a GitHub token on line 9/);
  assert.match(message, /line 12/);
  assert.match(message, /of the details/);
});
