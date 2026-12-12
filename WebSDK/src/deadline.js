const duration = 10000
const now = () => performance.now()

function makeWait(deadline) {
  let resolve, reject, timer
  let pending = true
  const promise = new Promise((accept, refuse) => {
    resolve = accept
    reject = refuse
  })

  function start(expire) {
    if (!pending) return
    const remaining = deadline - now()
    if (remaining <= 0) expire()
    else timer = setTimeout(() => start(expire), Math.ceil(remaining))
  }

  function finish(settle, value) {
    if (!pending) return
    pending = false
    clearTimeout(timer)
    settle(value)
  }

  return {
    promise,
    start,
    get pending() { return pending },
    get expired() { return now() >= deadline },
    accept(value) { finish(resolve, value) },
    refuse(code) { finish(reject, failure(code)) }
  }
}
