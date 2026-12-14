/**
 * Bridge to the persistent, logged-in Tekion browser (Playwright server on
 * :9225 exposing POST /eval { js }). Every internal-API call runs INSIDE the
 * page so Tekion's cookies + localStorage token attach automatically — the
 * same path the GL snapshot (scripts/gl-snapshot.ts) already relies on.
 *
 * Pure plumbing: no Tekion knowledge here beyond "are we logged in".
 */

export class BrowserNotAuthenticated extends Error {
  constructor(msg: string) {
    super(msg);
    this.name = "BrowserNotAuthenticated";
  }
}

export class BrowserEvalError extends Error {
  constructor(msg: string) {
    super(msg);
    this.name = "BrowserEvalError";
  }
}

export interface BrowserBridgeOptions {
  /** Base URL of the persistent browser server. Default env TEKION_BROWSER or :9225. */
  baseUrl?: string;
  /** Per-eval timeout. Default 240s (job/search for 50 ROs is ~0.4s; headroom for slow nights). */
  timeoutMs?: number;
  fetchImpl?: typeof fetch;
}

export class BrowserBridge {
  readonly baseUrl: string;
  private readonly timeoutMs: number;
  private readonly fetchImpl: typeof fetch;
  private static paceChain: Promise<void> = Promise.resolve();
  private static lastEvalAt = 0;
  // Omar lane (:9229) mid-job re-sign-in (Dec 14 2026). One sign-in at a time, a few per process.
  private static reauthInFlight: Promise<boolean> | null = null;
  private static reauthCount = 0;

  constructor(opts: BrowserBridgeOptions = {}) {
    this.baseUrl = (opts.baseUrl ?? process.env.TEKION_BROWSER ?? "http://127.0.0.1:9225").replace(/\/$/, "");
    this.timeoutMs = opts.timeoutMs ?? 240_000;
    this.fetchImpl = opts.fetchImpl ?? fetch;
  }

  /**
   * Evaluate JS in the page. The expression MUST resolve to a JSON string
   * (we JSON.parse it) or a plain JSON value. Throws BrowserEvalError on
   * transport / page errors.
   */
  async eval<T = unknown>(js: string): Promise<T> {
    // Optional pacing (Dec 6 2026, nightly release terms: under 25 Tekion calls a
    // minute). Off unless TEKION_EVAL_MIN_INTERVAL_MS is set; when set, evals are
    // serialized and spaced at least that many ms apart (start to start).
    const gapMs = Number(process.env.TEKION_EVAL_MIN_INTERVAL_MS);
    if (Number.isFinite(gapMs) && gapMs > 0) {
      const turn = BrowserBridge.paceChain.then(async () => {
        const wait = BrowserBridge.lastEvalAt + gapMs - Date.now();
        if (wait > 0) await new Promise((r) => setTimeout(r, wait));
        BrowserBridge.lastEvalAt = Date.now();
      });
      BrowserBridge.paceChain = turn.catch(() => undefined);
      await turn;
    }
    // Omar lane only: if Tekion has signed the page out (60-min idle timer, or anything
    // else), sign back in and carry on with THIS call, so a job resumes where it was
    // instead of failing every store after the drop. Local page checks only; the one
    // extra Tekion call is the probe inside omar-lane-reauth.sh.
    if (this.omarLane() && (await this.signedOut())) await this.reauth("before a call");
    try {
      return await this.rawEval<T>(js);
    } catch (err) {
      if (!(this.omarLane() && err instanceof BrowserEvalError && (await this.signedOut()))) throw err;
      if (!(await this.reauth("during a call"))) throw err;
      return await this.rawEval<T>(js);
    }
  }

  private omarLane(): boolean {
    return /:9229$/.test(this.baseUrl) && process.env.OMAR_LANE_AUTO_REAUTH !== "0";
  }

  /** True only when the page answers AND says it is signed out. Unreachable browser = false. */
  private async signedOut(): Promise<boolean> {
    try {
      const r = await this.rawEval<string>(
        `JSON.stringify((location.hostname==='app.tekioncloud.com' && !!localStorage.getItem('t_token') && location.pathname.indexOf('/login')!==0) ? 'IN' : 'OUT')`,
      );
      return r === "OUT";
    } catch {
      return false;
    }
  }

  /** Run scripts/omar-lane-reauth.sh (Omar's saved login + code reader). Never Joe's login. */
  private async reauth(when: string): Promise<boolean> {
    if (BrowserBridge.reauthInFlight) return BrowserBridge.reauthInFlight;
    const max = Number(process.env.OMAR_LANE_REAUTH_MAX_PER_RUN ?? 3);
    if (BrowserBridge.reauthCount >= max) {
      console.error(`[omar-lane] signed out ${when}; already re-signed in ${BrowserBridge.reauthCount}x this run, not trying again`);
      return false;
    }
    BrowserBridge.reauthCount++;
    const script = process.env.OMAR_REAUTH_SCRIPT ?? "/home/itadmin/dealer-detail/scripts/omar-lane-reauth.sh";
    console.error(`[omar-lane] ${new Date().toISOString()} signed out ${when}; re-signing in (${BrowserBridge.reauthCount}/${max}) and resuming`);
    BrowserBridge.reauthInFlight = (async () => {
      try {
        const { execFile } = await import("node:child_process");
        const run = () =>
          new Promise<number>((resolve) => {
            execFile("/usr/bin/bash", [script], { timeout: 660_000 }, (e) =>
              resolve(e ? (typeof (e as { code?: unknown }).code === "number" ? ((e as { code: number }).code) : 1) : 0),
            );
          });
        let rc = await run();
        // rc 2 = not attempted (another sign-in running, or inside the 3-min gap): wait once, retry.
        if (rc === 2) {
          await new Promise((r) => setTimeout(r, 200_000));
          rc = await run();
        }
        const ok = rc === 0;
        console.error(`[omar-lane] ${new Date().toISOString()} re-sign-in ${ok ? "OK, resuming" : `FAILED (rc=${rc})`}`);
        return ok;
      } catch (e) {
        console.error(`[omar-lane] re-sign-in error: ${(e as Error).message}`);
        return false;
      } finally {
        BrowserBridge.reauthInFlight = null;
      }
    })();
    return BrowserBridge.reauthInFlight;
  }

  /** One /eval round trip, no pacing, no re-sign-in. */
  private async rawEval<T = unknown>(js: string): Promise<T> {
    const ctl = new AbortController();
    const t = setTimeout(() => ctl.abort(), this.timeoutMs);
    try {
      let res: Response;
      try {
        res = await this.fetchImpl(`${this.baseUrl}/eval`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ js }),
          signal: ctl.signal,
        });
      } catch (err) {
        throw new BrowserEvalError(`browser unreachable at ${this.baseUrl}: ${(err as Error).message}`);
      }
      let body: { result?: unknown; error?: string };
      try {
        body = (await res.json()) as { result?: unknown; error?: string };
      } catch {
        throw new BrowserEvalError(`browser /eval returned non-JSON (HTTP ${res.status})`);
      }
      if (body.error) throw new BrowserEvalError(`browser eval error: ${body.error}`);
      const r = body.result;
      if (typeof r === "string") {
        try {
          return JSON.parse(r) as T;
        } catch {
          throw new BrowserEvalError(`browser eval returned non-JSON string: ${r.slice(0, 200)}`);
        }
      }
      return r as T;
    } finally {
      clearTimeout(t);
    }
  }

  /**
   * Hard gate: throws BrowserNotAuthenticated unless the page is on
   * app.tekioncloud.com with a session token. Uses hostname equality, NOT a
   * regex — the regex version broke through curl→JSON escaping (10/22 GL cron).
   */
  async assertAuthenticated(): Promise<void> {
    let st: { host: string; hasToken: boolean; hasCookie: boolean };
    try {
      st = await this.eval(
        `JSON.stringify({host: location.hostname, hasToken: !!localStorage.getItem('t_token'), hasCookie: document.cookie.indexOf('tcookie=')>=0})`,
      );
    } catch (err) {
      throw new BrowserNotAuthenticated(`cannot inspect browser session: ${(err as Error).message}`);
    }
    if (st.host !== "app.tekioncloud.com" || !st.hasToken || !st.hasCookie) {
      throw new BrowserNotAuthenticated(
        `browser not logged into Tekion (host=${st.host} token=${st.hasToken} cookie=${st.hasCookie}) — re-run restore_9223_session / log in on ${this.baseUrl}`,
      );
    }
  }
}
