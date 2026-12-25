// Reference sections: cross-refresh resume store (Issue 3).
// Persisted: wrapped secrets only. Never raw track key / token / WOTS / wallet key.
// INTEGRATE: replace idb helpers with app's existing IndexedDB wrapper if any.
const DB = "bav-resume", STORE = "uploads", KEYS = "localkeys";
function open(): Promise<IDBDatabase> {
  return new Promise((res, rej) => {
    const r = indexedDB.open(DB, 1);
    r.onupgradeneeded = () => { r.result.createObjectStore(STORE, { keyPath: "uploadId" });
      r.result.createObjectStore(KEYS); };
    r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error);
  });
}
async function tx(store: string, mode: IDBTransactionMode, fn: (s: IDBObjectStore) => IDBRequest) {
  const db = await open();
  return new Promise<any>((res, rej) => { const q = fn(db.transaction(store, mode).objectStore(store));
    q.onsuccess = () => res(q.result); q.onerror = () => rej(q.error); });
}
async function localKey(kind: "aes-gcm" | "aes-kw"): Promise<CryptoKey> {
  let k = await tx(KEYS, "readonly", s => s.get(kind));
  if (!k) { k = await crypto.subtle.generateKey(
      kind === "aes-gcm" ? { name: "AES-GCM", length: 256 } : { name: "AES-KW", length: 256 },
      false /* non-extractable */, kind === "aes-gcm" ? ["encrypt", "decrypt"] : ["wrapKey", "unwrapKey"]);
    await tx(KEYS, "readwrite", s => s.put(k, kind)); }
  return k;
}
export async function saveResume(rec: any, sessionToken: string, trackKey: CryptoKey) {
  const gcm = await localKey("aes-gcm"), kw = await localKey("aes-kw");
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encToken = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, gcm,
    new TextEncoder().encode(sessionToken));
  const wrappedTrackKey = await crypto.subtle.wrapKey("raw", trackKey, kw, "AES-KW");
  // rec: uploadId,wallet,role,contentHash,plainBytes,totalPieces,headerB64,bitmapB64,
  //      fileFingerprint,state,serverWrappedKeyB64,expiresAt. No raw secrets.
  await tx(STORE, "readwrite", s => s.put({ ...rec, iv: [...iv],
    encToken: [...new Uint8Array(encToken)], wrappedTrackKey: [...new Uint8Array(wrappedTrackKey)] }));
}
export async function loadResume(uploadId: string, wallet: string) {
  const rec = await tx(STORE, "readonly", s => s.get(uploadId));
  if (!rec) return null;
  if (rec.expiresAt < Date.now() || rec.wallet.toLowerCase() !== wallet.toLowerCase()) {
    await deleteResume(uploadId); return null; // expired or wrong wallet: refuse
  }
  const gcm = await localKey("aes-gcm"), kw = await localKey("aes-kw");
  const token = new TextDecoder().decode(await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: new Uint8Array(rec.iv) }, gcm, new Uint8Array(rec.encToken)));
  const trackKey = await crypto.subtle.unwrapKey("raw", new Uint8Array(rec.wrappedTrackKey),
    kw, "AES-KW", { name: "AES-GCM", length: 256 }, false /* non-extractable */, ["encrypt", "decrypt"]);
  return { rec, sessionToken: token, trackKey };
}
export const deleteResume = (uploadId: string) => tx(STORE, "readwrite", s => s.delete(uploadId));
export async function sweepExpiredResumes() { // call on every app load
  const all = await tx(STORE, "readonly", s => s.getAll());
  for (const r of all ?? []) if (r.expiresAt < Date.now()) await deleteResume(r.uploadId);
}
// Resume gate: verify re-selected file BEFORE sending any piece.
// INTEGRATE: streamingSha256 = existing 5 MiB slice hasher.
export async function verifyResumeFile(file: File, rec: any, streamingSha256: any) {
  if (file.size !== rec.plainBytes) return "SIZE_MISMATCH";
  return (await streamingSha256(file)).toLowerCase() === rec.contentHash.toLowerCase()
    ? "OK" : "HASH_MISMATCH";
}
