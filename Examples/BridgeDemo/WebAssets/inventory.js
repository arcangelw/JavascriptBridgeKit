/** 当前商品的读请求与事件共用一个写入入口。页面离开时立即作废悬挂的读取。 */
function connectInventory(bridge, hasHost = false) {
  const quantity = document.querySelector("#quantity")
  const status = document.querySelector("#stock-status")
  const read = document.querySelector("#read")
  const sample = document.querySelector("#bad")
  let revision = 0
  let residence = 0
  let active = true

  function report(text, failed = false) {
    status.textContent = text
    status.classList.toggle("error", failed)
  }

  function apply(value, source) {
    if (!value || typeof value !== "object" || Array.isArray(value)
        || !Number.isSafeInteger(value.quantity) || value.quantity < 0) {
      report("库存响应字段无效，已保留最近一次有效值。", true)
      return
    }
    revision += 1
    quantity.dataset.value = String(value.quantity)
    quantity.textContent = `A1 库存 ${value.quantity}`
    report(source)
  }

  async function request(method) {
    const ticket = ++revision
    try {
      const snapshot = await bridge.call(method, { sku: "A1" })
      if (active && ticket === revision) apply(snapshot, `Web → Swift · ${method}`)
    } catch (error) {
      if (active && ticket === revision) report(error.code || "读取失败", true)
    }
  }

  async function resume() {
    active = true
    const documentVisit = ++residence
    const ticket = ++revision
    try {
      await bridge.ready()
      if (!active || documentVisit !== residence) return
      read.disabled = sample.disabled = false
      if (ticket === revision) await request("inventory.read")
    } catch (error) {
      if (active && ticket === revision) report(error.code || "库存服务不可用", true)
    }
  }

  if (!bridge) {
    quantity.textContent = "A1 库存不可用"
    report(hasHost ? "宿主可用，库存桥接未连接。" : "此页面需要 App，无法读取库存。")
    return
  }
  read.onclick = () => request("inventory.read")
  sample.onclick = () => request("inventory.sample")
  bridge.on("inventory.changed", value => {
    if (active) apply(value, "Swift → Web · inventory.changed")
  })
  bridge.on("inventory.availability", available => {
    if (!active) return
    revision += 1
    report(available ? "已安装，请重新读取。" : "已卸载，再次读取可查看错误。")
  })
  addEventListener("pagehide", () => {
    active = false
    revision += 1
    read.disabled = sample.disabled = true
  })
  addEventListener("pageshow", event => { if (event.persisted) resume() })
  resume()
}
