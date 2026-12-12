let installedChannel

function lookupChannel() {
  return window.webkit?.messageHandlers?.["__JBK_CHANNEL__"]
}

function install() {
  const slot = "__JBK_SLOT__"
  const occupied = () => "JavascriptBridge" in window || slot in window
  if (window !== window.top || occupied()) return
  try {
    installedChannel = lookupChannel()
    if (!installedChannel) return
  } catch {
    return
  }
  documentID = newID()
  const sdk = createAPI()
  if (occupied()) return
  Object.defineProperty(window, slot, { value: sdk })
  Object.defineProperty(window, "JavascriptBridge", { value: sdk })
  window.addEventListener("pagehide", hide)
  window.addEventListener("pageshow", event => {
    if (event.persisted) resume()
  }, true)
}
