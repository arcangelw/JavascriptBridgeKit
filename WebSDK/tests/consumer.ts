import type { BridgeCapability, BridgeFailure, BridgeReady, CallOptions, HandlerContext, JsonValue } from "javascriptbridgekit-types"

export async function echo(signal: AbortSignal): Promise<JsonValue> {
  const sdk = window.JavascriptBridge
  if (!sdk) throw new Error("宿主未安装")
  sdk.register("web.echo", async (input, context: HandlerContext) => context.signal.aborted ? null : input)
  let unsubscribe: (() => void) | undefined
  try {
    const ready: BridgeReady = await sdk.ready()
    const caps: readonly BridgeCapability[] = ready.capabilities
    if (caps.includes("events")) unsubscribe = sdk.on("app.notice", async () => {})
    const options: CallOptions = { signal }
    const reply = await sdk.call<{ text: string }>("native.echo", { text: "你好" }, options)
    if (typeof reply?.text !== "string") throw new Error("回显格式无效")
    return reply
  } finally {
    unsubscribe?.()
    sdk.unregister("web.echo")
  }
}

export function failureCode(error: BridgeFailure): string {
  return error.code
}
