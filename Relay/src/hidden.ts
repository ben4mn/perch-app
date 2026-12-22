import { promises as fs } from "node:fs";
import path from "node:path";

/**
 * Paths the notebook keeps for Perch itself: the trash and Perch's own settings. They sync like any
 * other file, but search, list, tasks and links never show them. See docs/roadmap-0.3.0.md, section 2.
 * Must match `HiddenPaths` in Sources/PerchKit/Vault/HiddenPaths.swift.
 */
export const TRASH = ".trash";
export const PERCH = ".perch";
export const FEATURES_PATH = ".perch/features.json";

export function isHidden(relative: string): boolean {
  const first = relative.replace(/^\/+/, "").split("/")[0];
  return first === TRASH || first === PERCH;
}

export interface Features {
  trash: boolean;
  move: boolean;
}

/** Parses `.perch/features.json`. Anything but `true` for a key means off. */
export function parseFeatures(text: string | undefined): Features {
  try {
    const value = text === undefined ? undefined : JSON.parse(text);
    if (value && typeof value === "object" && !Array.isArray(value)) {
      return { trash: value.trash === true, move: value.move === true };
    }
  } catch {
    // Not JSON: off.
  }
  return { trash: false, move: false };
}

/** Reads the switch from a notebook clone. A missing file means off. */
export async function readFeatures(root: string): Promise<Features> {
  const text = await fs.readFile(path.join(root, FEATURES_PATH), "utf8").catch(() => undefined);
  return parseFeatures(text);
}
