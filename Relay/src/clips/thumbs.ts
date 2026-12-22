/**
 * Small thumbnails of preview pictures whose links expire (Meta's signed CDN links for Threads and Instagram).
 * At most 600 pixels wide, JPEG, with no metadata: tens of kilobytes. They live in blobs/thumbs/, beside the
 * clips' media, and the apps read them with GET /api/thumb/<sha256>. Pictures from other sites stay links.
 */
import sharp from "sharp";

export const THUMB_WIDTH = 600;
/** A picture bigger than this many pixels is refused before it is decoded (a decompression bomb). */
const MAX_INPUT_PIXELS = 50_000_000;

/** A JPEG at most THUMB_WIDTH wide (never enlarged), turned upright, with no EXIF, GPS or colour profile kept. */
export async function makeThumbnail(bytes: Buffer): Promise<Buffer> {
  return sharp(bytes, { limitInputPixels: MAX_INPUT_PIXELS, failOn: "error" })
    .rotate()
    .resize({ width: THUMB_WIDTH, withoutEnlargement: true })
    .flatten({ background: "#ffffff" })
    .jpeg({ quality: 72, mozjpeg: true })
    .toBuffer();
}
