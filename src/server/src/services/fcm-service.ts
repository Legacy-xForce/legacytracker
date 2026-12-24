import admin from "firebase-admin";

import type { TrackingCommand } from "./live-controller";

let messaging: admin.messaging.Messaging | null = null;

// A stale "go live" push is worthless after a minute — let FCM/APNs drop it
// instead of waking the device late.
const COMMAND_TTL_SECONDS = 60;
// Devices also check on their own every few hours; a day covers phones that
// are off for a while without piling up stale notices.
const UPDATE_NOTICE_TTL_SECONDS = 24 * 60 * 60;

const INVALID_TOKEN_CODES = new Set([
  "messaging/registration-token-not-registered",
  "messaging/invalid-registration-token",
]);

/** What a push did: dead tokens to prune, and the first delivery error, if any. */
export interface PushResult {
  invalidTokens: string[];
  error: unknown | null;
}

export function initializeFcm(): boolean {
  const json = process.env.FIREBASE_SERVICE_ACCOUNT_JSON;
  if (!json) {
    return false;
  }
  try {
    const serviceAccount = JSON.parse(json) as admin.ServiceAccount;
    const app = admin.initializeApp({
      credential: admin.credential.cert(serviceAccount),
    });
    messaging = admin.messaging(app);
    return true;
  } catch {
    return false;
  }
}

export function fcmAvailable(): boolean {
  return messaging !== null;
}

export async function sendCheckpointArrival(
  tokens: string[],
  arrival: {
    recipientId: string;
    trackedName: string;
    checkpointName: string;
  },
): Promise<PushResult> {
  const title = "Checkpoint arrival";
  const body = `${arrival.trackedName} entered ${arrival.checkpointName}`;
  const ttl = 120;
  return sendToTokens(tokens, {
    data: {
      type: "checkpoint_arrival",
      recipient_id: arrival.recipientId,
      arrival_title: title,
      arrival_body: body,
    },
    android: { priority: "high", ttl: ttl * 1000 },
    apns: {
      headers: {
        "apns-push-type": "alert",
        "apns-expiration": String(Math.floor(Date.now() / 1000) + ttl),
      },
      payload: { aps: { alert: { title, body }, sound: "default" } },
    },
  });
}

/**
 * Sends a data-only tracking command to every device. Returns the tokens FCM
 * reported as permanently invalid (for pruning) and any delivery error.
 *
 * `live` goes out at high priority: on Android that grants the brief
 * background-start allowance the engine needs to take a fresh GPS fix. iOS
 * background (content-available) pushes must use apns-priority 5 and push
 * type `background` — priority 10 is rejected for them.
 */
export async function sendTrackingCommand(
  tokens: string[],
  command: TrackingCommand,
  ttlSeconds: number,
): Promise<PushResult> {
  const live = command === "live";
  return sendToTokens(
    tokens,
    backgroundPush(
      {
        type: "tracking_command",
        lt_cmd: command,
        lt_ttl: String(ttlSeconds),
      },
      live ? "high" : "normal",
    ),
  );
}

/**
 * Asks one user's devices for a fresh position right now (`lt_cmd: refresh`),
 * whatever live mode says. Same delivery rules as `live`: high priority for
 * the brief background-start allowance, and a short TTL, since a viewer is
 * waiting on the answer and gives up after about half a minute.
 */
export async function sendRefreshCommand(
  tokens: string[],
): Promise<PushResult> {
  return sendToTokens(
    tokens,
    backgroundPush({ type: "tracking_command", lt_cmd: "refresh" }),
  );
}

/**
 * Tells devices a new Android release is out (`lt_cmd: update`), so the
 * native updater fetches and installs it now instead of at its next periodic
 * check. Normal priority: it can wait for the phone's next maintenance
 * window. No APNs options — iOS has no self-update and ignores the command.
 */
export async function sendAppUpdateNotice(
  tokens: string[],
  versionCode: number,
): Promise<PushResult> {
  return sendToTokens(tokens, {
    data: {
      type: "app_update",
      lt_cmd: "update",
      lt_version: String(versionCode),
    },
    android: {
      priority: "normal",
      ttl: UPDATE_NOTICE_TTL_SECONDS * 1000,
    },
  });
}

/**
 * The APNs/Android shape every background command shares: a data-only,
 * content-available push with a short expiry. iOS background pushes must use
 * apns-priority 5; priority 10 is rejected for them.
 */
function backgroundPush(
  data: Record<string, string>,
  priority: "high" | "normal" = "high",
): Omit<admin.messaging.MulticastMessage, "tokens"> {
  return {
    data,
    android: { priority, ttl: COMMAND_TTL_SECONDS * 1000 },
    apns: {
      headers: {
        "apns-push-type": "background",
        "apns-priority": "5",
        "apns-expiration": String(
          Math.floor(Date.now() / 1000) + COMMAND_TTL_SECONDS,
        ),
      },
      payload: { aps: { contentAvailable: true } },
    },
  };
}

async function sendToTokens(
  tokens: string[],
  message: Omit<admin.messaging.MulticastMessage, "tokens">,
): Promise<PushResult> {
  const result: PushResult = { invalidTokens: [], error: null };
  if (!messaging || tokens.length === 0) {
    return result;
  }

  for (let i = 0; i < tokens.length; i += 500) {
    const chunk = tokens.slice(i, i + 500);
    try {
      const response = await messaging.sendEachForMulticast({
        ...message,
        tokens: chunk,
      });
      response.responses.forEach((sent, index) => {
        const code = sent.error?.code;
        if (!sent.success && code && INVALID_TOKEN_CODES.has(code)) {
          result.invalidTokens.push(chunk[index]);
        } else if (!sent.success) {
          result.error ??=
            sent.error ?? new Error("FCM did not deliver the message");
        }
      });
    } catch (error) {
      // Keep sending the remaining chunks, but hand the failure back so the
      // caller can log it: location tracking itself must continue unaffected.
      result.error ??= error;
    }
  }
  return result;
}
