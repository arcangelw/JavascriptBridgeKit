/**
 * v1 可传输的 JSON 值。无参数或无结果时显式传入 `null`。
 *
 * @remarks
 * 整个信封上限为 65,536 个 UTF-8 字节和 32 层容器。数字必须有限且绝对值
 * 不超过 `Number.MAX_SAFE_INTEGER`。金额和长整数建议使用字符串。
 * 对象只允许可枚举的数据属性，数组必须连续。运行时还会检查非法 UTF-16、
 * NFC 等价的重复键、循环引用和类实例。
 */
export type JsonValue = null | boolean | number | string | JsonValue[] | { [key: string]: JsonValue }

/**
 * 注册时同步抛出或异步调用拒绝时提供的桥接错误。
 *
 * @remarks
 * 捕获值可能来自业务代码，应先收窄 `unknown`。按 `code` 分支处理，并为未知码保留兜底逻辑。
 */
export type BridgeFailure = Error & {
  /** 本地错误码或宿主返回的原始错误码，常见值包括 `cancelled`、`timedOut`、`methodNotFound` 和 `invalidated`。 */
  readonly code: string
}

/**
 * 当前驻留协商的可选能力。`cancel` 支持尽力通知对端取消，
 * `events` 支持 Swift 向网页发送事件。双向方法调用是 v1 基础能力。
 */
export type BridgeCapability = "cancel" | "events"

/** 本次驻留的只读握手结果。新文档或往返缓存恢复后应重新等待就绪。 */
export interface BridgeReady {
  /** 宿主与网页共同支持的可选能力，可以为空。 */
  readonly capabilities: readonly BridgeCapability[]
}

/** 网页调用原生方法时的本地选项，独立于 JSON 载荷。 */
export interface CallOptions {
  /**
   * 已中止时跳过发送，等待中中止会以 `cancelled` 拒绝。共用同一信号的调用会分别检查 `aborted`。
   * 单独派发 `abort` 事件无效。若无法独立跟随且事件传播受阻，发现中止可能延迟到回复、传输失败或到期。
   * 协商 `cancel` 后会尽力通知宿主。已经产生的业务副作用可能保留。
   */
  signal?: AbortSignal
}

/** 原生调用网页方法时，每次执行独享的上下文。 */
export interface HandlerContext {
  /** 收到取消、执行到期或驻留结束时请求中止。将信号传给下游操作，处理器退出后才会释放执行名额。 */
  readonly signal: AbortSignal
}

/**
 * 撤销本次订阅。可重复调用，不改变当前事件快照中的成员。
 * @returns 无返回值。
 */
export type Unsubscribe = () => void

/**
 * App 在主文档开始时注入的只读桥接对象。
 *
 * @remarks
 * 先检查 `window.JavascriptBridge`，可在握手前注册方法和监听器。宿主解绑后旧文档仍可能保留此对象。
 * 同一文档从往返缓存恢复时，方法和未撤销的订阅继续生效，调用前须重新等待就绪。
 * 名称至少由两段 ASCII 标识符组成，各段以小写字母开头，后续仅允许字母或数字，
 * 以点分隔，总长至多 96 字节。`bridge.` 前缀由框架保留。
 */
export interface JavascriptBridge {
  /**
   * 首次等待宿主激活。已就绪时向宿主确认当前会话，并发等待共用一次确认。
   *
   * @remarks
   * 首次激活与首次等待共用期限。握手或确认失败后，同一次页面驻留中再次调用会得到原失败原因。
   * 从往返缓存恢复时，在 `pageshow` 的 `event.persisted` 分支等待新会话，捕获和普通监听均可。
   * 隐藏期间单独调用仍会得到上次驻留的终止原因。
   *
   * @returns 以本次驻留的能力集兑现。十秒逻辑期限到达、传输断开或会话退役时
   * 以 {@link BridgeFailure} 拒绝。冻结期间需等待页面恢复调度。
   */
  ready(): Promise<BridgeReady>

  /**
   * 在就绪的会话中调用原生方法。发送前校验整个请求的 JSON 表示。
   *
   * @remarks
   * 调用开始时确定目标会话和十秒期限，包含编码时间。换页后不会自动转发到新会话。
   * 单次调用超时后可以继续使用有效会话，重试写操作前应先核对业务结果。
   *
   * @typeParam Output - 省略时保留 {@link JsonValue}。指定泛型不会校验响应，建议先将收到的值赋给 `unknown` 再检查字段。
   * @param name - 原生方法名，例如 `inventory.read`。
   * @param input - 符合 {@link JsonValue} 限制的业务参数。
   * @param options - 可传递业务的 `AbortSignal`。
   * @returns 以原生返回的 JSON 值兑现。未就绪、参数非法、容量已满、十秒超时、
   * 中止、退役或远端错误会以 {@link BridgeFailure} 拒绝。
   */
  call<Output extends JsonValue = JsonValue>(name: string, input: JsonValue, options?: CallOptions): Promise<NoInfer<Output>>

  /**
   * 同步注册可由原生调用的网页方法，注册随当前文档保留。
   *
   * @remarks
   * 宿主的就绪状态只表示握手完成。若业务脚本延迟加载，应在注册成功后通知宿主再发起调用。
   *
   * @param name - 文档内唯一的方法名，例如 `web.echo`。
   * @param handler - 接收载荷和 {@link HandlerContext}，返回 JSON 值或兑现为 JSON 值的 Promise。
   * 无返回值时显式返回 `null`。处理器应验证输入并响应中止。
   * @returns 无返回值。
   * @throws 名称非法、处理器不可调用或名称重复时同步抛出 {@link BridgeFailure}。
   */
  register(name: string, handler: (input: JsonValue, context: HandlerContext) => JsonValue | Promise<JsonValue>): void

  /**
   * 同步按名称移除当前处理器。已开始的执行继续使用原处理器。
   *
   * @remarks
   * 此操作不核验注册者身份。交接方法时由原所有者先注销，再由新所有者注册，避免迟到的清理误删新处理器。
   *
   * @param name - 已注册的方法名。名称不存在时无操作。
   * @returns 无返回值。
   */
  unregister(name: string): void

  /**
   * 订阅 Swift 向网页投递的事件。同一函数可多次订阅，每次返回独立的撤销函数。
   *
   * @remarks
   * 订阅随文档保留，组件卸载时应撤销自己的订阅。分发开始时固定监听器集合，增删订阅只影响后续事件。
   * 若当前执行被取消、到期或页面驻留结束，SDK 停止调用剩余监听器。
   *
   * @param name - 事件名，例如 `inventory.changed`。
   * @param listener - 接收事件载荷。监听器按快照顺序同步调用，异常相互隔离。
   * 回执确认同步分发，异步监听器的完成与业务校验结果由网页自行处理。
   * @returns 仅撤销本次订阅的 {@link Unsubscribe}。
   * @throws 名称非法或监听器不可调用时同步抛出 {@link BridgeFailure}。
   */
  on(name: string, listener: (value: JsonValue) => unknown): Unsubscribe
}

declare global {
  /** 引入根入口的类型后，浏览器窗口可见的全局扩展。 */
  interface Window {
    /** 宿主只在主文档注入。普通浏览器和子页面可能缺失，安装冲突时原有同名属性会保留。 */
    readonly JavascriptBridge?: JavascriptBridge
  }
}
