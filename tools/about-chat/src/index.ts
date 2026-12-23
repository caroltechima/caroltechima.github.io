// About-page chat: a small Cloudflare Worker that answers questions about Carolina from her
// own material, using a Workers AI model (free daily allowance), and streams plain text back.
import { buildSystem, cleanMessages, MODEL } from "./prompt.js";
import aboutMe from "../../../about/knowledge/about-me.md";
import site from "../../../about/knowledge/site.md";

const SYSTEM = buildSystem(aboutMe, site);

function allowed(env: Env): string[] {
  return env.ALLOWED_ORIGINS.split(",").map((o) => o.trim());
}

function cors(origin: string | null, env: Env): Record<string, string> {
  const list = allowed(env);
  return {
    "Access-Control-Allow-Origin": origin !== null && list.includes(origin) ? origin : list[0],
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type",
    "Vary": "Origin",
  };
}

function reply(status: number, message: string, headers: Record<string, string>): Response {
  return new Response(JSON.stringify({ error: message }), {
    status,
    headers: { ...headers, "Content-Type": "application/json" },
  });
}

// Workers AI streams server-sent events. Depending on the model, each event carries
// {"response": "..."} or OpenAI-style {"choices":[{"delta":{"content":"..."}}]}.
function textOf(json: unknown): string {
  if (!json || typeof json !== "object") return "";
  // Only the answer: reasoning_content (the model's thinking) is never shown.
  const o = json as { response?: unknown; choices?: Array<{ delta?: { content?: unknown } }> };
  const c = o.choices?.[0]?.delta?.content;
  if (typeof c === "string" && c) return c;
  return typeof o.response === "string" ? o.response : "";
}

function toPlainText(sse: ReadableStream<Uint8Array>): ReadableStream<Uint8Array> {
  const decoder = new TextDecoder();
  const encoder = new TextEncoder();
  let buffer = "";
  return sse.pipeThrough(
    new TransformStream<Uint8Array, Uint8Array>({
      transform(chunk, controller) {
        buffer += decoder.decode(chunk, { stream: true });
        const lines = buffer.split("\n");
        buffer = lines.pop() ?? "";
        for (const line of lines) {
          const data = line.startsWith("data:") ? line.slice(5).trim() : "";
          if (!data || data === "[DONE]") continue;
          try {
            const text = textOf(JSON.parse(data));
            if (text) controller.enqueue(encoder.encode(text));
          } catch {
            // a partial or non-JSON line: skip it
          }
        }
      },
    }),
  );
}

export default {
  async fetch(request, env): Promise<Response> {
    const origin = request.headers.get("Origin");
    const headers = cors(origin, env);
    const url = new URL(request.url);

    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
    if (url.pathname !== "/chat" || request.method !== "POST") return reply(404, "Not found", headers);
    if (!origin || !allowed(env).includes(origin)) return reply(403, "This chat only answers on Carolina's site.", headers);

    const ip = request.headers.get("CF-Connecting-IP") ?? "local";
    const { success } = await env.CHAT_LIMIT.limit({ key: ip });
    if (!success) return reply(429, "That's a lot of questions at once. Try again in a minute.", headers);

    let body: unknown;
    try {
      body = await request.json();
    } catch {
      return reply(400, "Send JSON: { messages: [...] }", headers);
    }
    const messages = cleanMessages((body as { messages?: unknown })?.messages);
    if (!messages) return reply(400, "Send a conversation that ends with a question.", headers);

    try {
      const stream = (await env.AI.run(MODEL as keyof AiModels, {
        messages: [{ role: "system", content: SYSTEM }, ...messages],
        max_completion_tokens: 700, // answers are a few sentences; keeps each question cheap
        temperature: 0.3, // steady, factual answers
        chat_template_kwargs: { enable_thinking: false }, // answer directly: thinking used up the token budget
        stream: true,
      })) as ReadableStream<Uint8Array>;
      return new Response(toPlainText(stream), {
        headers: { ...headers, "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" },
      });
    } catch (err) {
      // Includes the free daily allowance running out: the page shows its email fallback.
      console.log(JSON.stringify({ event: "error", message: err instanceof Error ? err.message : String(err) }));
      return reply(503, "The chat is resting for today. Email carol.techima@gmail.com instead.", headers);
    }
  },
} satisfies ExportedHandler<Env>;
