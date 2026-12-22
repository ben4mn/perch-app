/**
 * Media for clips, kept by content hash outside the notebook: <data>/blobs/sha256/<first 2 hex>/<64 hex>,
 * beside the Relay's config. Cards list the hashes, so the order of upload and card doesn't matter. Phase 1
 * keeps the only copy here: back this folder up.
 */
import { createHash, randomBytes } from "node:crypto";
import { createWriteStream, promises as fs, type ReadStream } from "node:fs";
import type { FileHandle } from "node:fs/promises";
import path from "node:path";
import type { Writable } from "node:stream";
import type { ClipMedia } from "./card.js";

/** 50 MB, the most one PUT /api/blob may send. */
export const MAX_BLOB_BYTES = 52_428_800;

export const isSha256 = (value: string) => /^[0-9a-f]{64}$/.test(value);

export type PutResult =
  | { status: 200 | 201; sha256: string; bytes: number }
  | { status: 400 | 413; error: string; destroy?: boolean };

export class BlobStore {
  constructor(public root: string) {}

  file(sha256: string): string {
    if (!isSha256(sha256)) throw new Error("Not a SHA-256.");
    return path.join(this.root, "sha256", sha256.slice(0, 2), sha256);
  }

  async size(sha256: string): Promise<number | undefined> {
    try {
      return (await fs.stat(this.file(sha256))).size;
    } catch {
      return undefined;
    }
  }

  async has(sha256: string): Promise<boolean> {
    return isSha256(sha256) && (await this.size(sha256)) !== undefined;
  }

  private async temp(): Promise<string> {
    const folder = path.join(this.root, "tmp");
    await fs.mkdir(folder, { recursive: true });
    return path.join(folder, `${process.pid}-${randomBytes(8).toString("hex")}`);
  }

  /** Moves a finished temporary file to its place, unless that hash is stored already. */
  private async settle(temp: string, sha256: string, bytes: number): Promise<{ status: 200 | 201; sha256: string; bytes: number }> {
    const existing = await this.size(sha256);
    if (existing !== undefined) {
      await fs.rm(temp, { force: true });
      return { status: 200, sha256, bytes: existing };
    }
    const target = this.file(sha256);
    await fs.mkdir(path.dirname(target), { recursive: true });
    await fs.rename(temp, target);
    return { status: 201, sha256, bytes };
  }

  /**
   * Stores a body that should hash to `expected`. A body over the limit is read to its end (up to twice the
   * limit, so the client hears the 413) but never kept. A file-system error (a full disk, too many open
   * files, a folder it can't write) is thrown once the body is read, so the request answers 500 and the
   * Relay keeps running.
   */
  async put(body: AsyncIterable<Buffer | Uint8Array> & { destroy?: () => void }, expected: string, limit = MAX_BLOB_BYTES): Promise<PutResult> {
    const temp = await this.temp();
    const out = createWriteStream(temp);
    // Open and write errors arrive as events, often while the loop waits for the client's next chunk.
    // Without a listener they would be uncaught and stop the process; this keeps the first one.
    let failure: Error | undefined;
    out.on("error", (error) => {
      failure ??= error;
    });
    const hash = createHash("sha256");
    let size = 0;
    let tooBig = false;
    try {
      for await (const chunk of body) {
        size += chunk.length;
        if (size > limit) {
          if (!tooBig) {
            tooBig = true;
            out.destroy();
          }
          if (size > limit * 2) {
            body.destroy?.();
            return { status: 413, error: `Media is limited to ${limit} bytes.`, destroy: true };
          }
          continue;
        }
        if (failure) continue;
        hash.update(chunk);
        if (!out.write(chunk)) await settled(out, "drain");
      }
      if (tooBig) return { status: 413, error: `Media is limited to ${limit} bytes.` };
      if (!failure) {
        out.end();
        await settled(out, "close");
      }
      if (failure) throw failure;
      const actual = hash.digest("hex");
      if (actual !== expected) {
        return { status: 400, error: `The body's SHA-256 is ${actual}, not the ${expected} in the address.` };
      }
      return await this.settle(temp, actual, size);
    } finally {
      if (!out.destroyed) out.destroy();
      await fs.rm(temp, { force: true }).catch(() => undefined);
    }
  }

  /** Deletes a blob; nothing happens when there is none. */
  async remove(sha256: string): Promise<void> {
    await fs.rm(this.file(sha256), { force: true });
  }

  /** Stores bytes the Relay fetched itself, such as a post's picture. */
  async putBuffer(bytes: Buffer, mime: string): Promise<ClipMedia> {
    const sha256 = createHash("sha256").update(bytes).digest("hex");
    if (!(await this.has(sha256))) {
      const temp = await this.temp();
      try {
        await fs.writeFile(temp, bytes);
        await this.settle(temp, sha256, bytes.length);
      } finally {
        await fs.rm(temp, { force: true }).catch(() => undefined);
      }
    }
    return { sha256, mime, bytes: bytes.length };
  }

  /**
   * Opens a blob to read, or undefined when there is none. The file is opened before anything is sent, so
   * an error answers 500 instead of breaking a reply; the stream closes it when it ends or is destroyed.
   */
  async open(sha256: string): Promise<{ stream: ReadStream; size: number; mime: string } | undefined> {
    let handle: FileHandle;
    try {
      handle = await fs.open(this.file(sha256), "r");
    } catch (error: any) {
      if (error?.code === "ENOENT") return undefined;
      throw error;
    }
    try {
      const { size } = await handle.stat();
      const head = Buffer.alloc(16);
      const { bytesRead } = await handle.read(head, 0, 16, 0);
      return { stream: handle.createReadStream({ start: 0 }), size, mime: sniff(head.subarray(0, bytesRead)) };
    } catch (error) {
      await handle.close().catch(() => undefined);
      throw error;
    }
  }
}

/** Resolves when the stream emits `event`, fails or closes, whichever is first; at once if it is done. */
function settled(stream: Writable, event: "drain" | "close"): Promise<void> {
  if (stream.destroyed || stream.closed) return Promise.resolve();
  return new Promise((resolve) => {
    const done = () => {
      stream.off(event, done);
      stream.off("error", done);
      stream.off("close", done);
      resolve();
    };
    stream.on(event, done);
    stream.on("error", done);
    stream.on("close", done);
  });
}

/** The media type from a blob's first bytes, for GET. Cards keep the type the device sent. */
function sniff(head: Buffer): string {
  const ascii = (start: number, end: number) => head.subarray(start, end).toString("latin1");
  if (head[0] === 0xff && head[1] === 0xd8 && head[2] === 0xff) return "image/jpeg";
  if (ascii(0, 8) === "\x89PNG\r\n\x1a\n") return "image/png";
  if (ascii(0, 4) === "GIF8") return "image/gif";
  if (ascii(0, 4) === "RIFF" && ascii(8, 12) === "WEBP") return "image/webp";
  if (ascii(0, 4) === "%PDF") return "application/pdf";
  if (ascii(4, 8) === "ftyp") {
    const brand = ascii(8, 12);
    if (["heic", "heix", "hevc", "hevx", "mif1", "msf1"].includes(brand)) return "image/heic";
    if (brand === "avif") return "image/avif";
    if (brand === "qt  ") return "video/quicktime";
    return "video/mp4";
  }
  return "application/octet-stream";
}
