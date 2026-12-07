import { parseTrackEvent } from '../../src/lib/track-schema';

// Minimal Workers types: the repo does not depend on @cloudflare/workers-types.
interface Env {
  EVENTS: { writeDataPoint(p: { blobs: string[]; doubles: number[] }): void };
}
interface Ctx {
  request: Request & { cf?: { country?: string } };
  env: Env;
}

export const onRequestPost = async ({ request, env }: Ctx) => {
  const text = await request.text();
  if (text.length > 1024) return new Response(null, { status: 204 });
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    return new Response(null, { status: 204 });
  }
  const e = parseTrackEvent(body);
  if (e) {
    env.EVENTS.writeDataPoint({
      blobs: [e.event, e.model ?? '', e.chip ?? '', String(e.mem ?? ''), request.cf?.country ?? '', e.asset ?? ''],
      doubles: [1],
    });
  }
  // Always 204: callers get no signal about what was valid.
  return new Response(null, { status: 204 });
};
