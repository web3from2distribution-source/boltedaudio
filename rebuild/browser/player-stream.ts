// Reference sections: playback bounds + SW range-decrypt mapping (Issue 5).
import { CANON, piecePlainLen } from "../shared/canonical";
export const BLOB_PATH_MAX = 512 * 1024 * 1024; // DECISION threshold, docs/05
export function playbackPlan(plainBytes: number) {
  return plainBytes <= BLOB_PATH_MAX
    ? { path: "blob", heapBoundBytes: 3 * CANON.PIECE_PLAIN_BYTES, spoolBytes: plainBytes,
        note: "Blob backing disk-or-memory is browser-decided; heap O(piece)" }
    : { path: "sw-range", heapBoundBytes: 8 * CANON.PIECE_PLAIN_BYTES, spoolBytes: 0,
        note: "LRU 8 decrypted pieces; per-piece GCM/AAD gate; hash policy per docs/05 decision" };
}
// Map plaintext byte range [start,end] to piece indices + offsets within pieces.
export function rangeToPieces(plainBytes: number, start: number, end: number) {
  const out: { index: number; plainOff: number; from: number; to: number }[] = [];
  let off = 0;
  for (let i = 0; off < plainBytes; i++) {
    const len = piecePlainLen(plainBytes, i);
    if (off + len > start && off <= end)
      out.push({ index: i, plainOff: off, from: Math.max(start, off) - off,
                 to: Math.min(end, off + len - 1) - off });
    off += len;
  }
  return out;
}
// INTEGRATE (Service Worker): on fetch /bav-media/<id> with Range header:
//  pieces = rangeToPieces(...); for each, fetch ciphertext part range from
//  /media/<contentHash>.boltenc, decrypt+verify GCM/AAD, slice [from,to],
//  respond 206 with Content-Range. Cache decrypted pieces LRU<=8 keyed by
//  (contentHash,index); clear cache+key on lock/logout/track-change/expiry
//  via postMessage. Key reaches SW only via postMessage from aligned page,
//  held in SW memory, never Cache Storage / IndexedDB.
// Upload-side MP4 faststart check: parse first boxes from file slices;
// warn if 'moov' not before 'mdat'. INTEGRATE with existing metadata read.
export function mp4Faststart(firstBoxes: string[]): boolean {
  const moov = firstBoxes.indexOf("moov"), mdat = firstBoxes.indexOf("mdat");
  return moov !== -1 && (mdat === -1 || moov < mdat);
}
