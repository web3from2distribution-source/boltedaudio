// Generate the server ML-KEM-768+X25519 keypair OFFLINE (never inside the
// Worker). Prints SERVER_KEY_JSON to stdout and the public fingerprint to
// stderr. Back the JSON up offline like money: losing it orphans every
// wrapped track key; rotating it does the same. Run once, before first
// deploy:  npm run keygen > server-key.json   (then store as Worker secret
// and delete/encrypt the local copy per your custody practice).
import { ml_kem768 } from "@noble/post-quantum/ml-kem.js";
import { x25519 } from "@noble/curves/ed25519.js";
import { sha256 } from "@noble/hashes/sha2.js";

const mlkem = ml_kem768.keygen();
const xSecret = x25519.utils.randomSecretKey();
const publicKey = new Uint8Array(1184 + 32);
publicKey.set(mlkem.publicKey, 0);
publicKey.set(x25519.getPublicKey(xSecret), 1184);
const b64 = (b) => Buffer.from(b).toString("base64");
console.error("fingerprint:",
  "0x" + Buffer.from(sha256(publicKey)).toString("hex"));
console.log(JSON.stringify({
  version: 2,
  algorithm: "ML-KEM-768+X25519-HKDF-SHA256-AES-256-GCM",
  mlkemSecretKey: b64(mlkem.secretKey),
  x25519SecretKey: b64(xSecret)
}));
