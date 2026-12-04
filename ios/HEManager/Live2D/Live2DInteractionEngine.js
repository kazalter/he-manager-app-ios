/*
MIT License

Copyright (c) 2026 Takamiya-reborn

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

Adapted from HE_manager l2dviewer (b9e5dae). ES module wiring is replaced
by the JavaScriptCore host. The interaction rules are carried over.
*/
const MotionPriority = { FORCE: 3 }

// dragmachine/triggers.js
/** 触发类型 -> 处理器映射表（扩展点：往表里加条目即接入新类型）。处理器签名 (machine, now, dt) -> void，在 step 里每帧调用，自身负责触发条件判定（冷却由 triggerAble 统一前置过滤）。
 * type 2/6/9/11（点击/连点/点参/点区间）不在此表：它们的触发由松手判定 + clickTriggerTime 确认窗口驱动（见 onUp/applyClickTrigger），与游戏 checkClickAction 对四种类型共用的行为一致。
 * 后续按 live2ddrag.lua 的 updateTrigger 逐型补齐：14 区间上下行触发、15/16 下棋小游戏（参照 Live2DExtend：九宫格 3×3 连线判定、按 getParameterTarget() ±1 记子）等，等有实际皮肤再实测。
 */
const TRIGGER_HANDLERS = {
  /** type 1 DRAG_TIME_ACTION（DD:1006-1021）：按住且参数现值进 num 邻域（|parameterValue-num| < |num|*0.25，用当前值、不做 fix）持续 time 秒触发；time/num 缺省回落 action_list 当前项（DD:992-1004，Lua 1-based 取 -1）。
   * triggerActionTime 触发后不清零（全库仅 startDrag 归零，DD:246），防重发靠冷却+单触发双闸，按住不松会按 limitTime 节奏重复触发；离开邻域不累计也不清零。
   * 回调实参恒 nil（CT:269/305），ON_ACTION_DRAG_TRIGGER 死路径不移植。 */
  1(m, now, dt) {
    if (!m._active) return
    const at = m.actionTrigger
    const item = Array.isArray(at.action_list)
      ? at.action_list[Math.min(Math.max(m.actionListIndex, 1), at.action_list.length) - 1]
      : null
    const time = at.time ?? item?.time ?? 0
    const num = at.num ?? item?.num
    if (num == null) return // 原文只 print("缺少参数 num")，无副作用
    if (Math.abs(m.parameterValue - num) < Math.abs(num) * 0.25) {
      m.triggerActionTime += dt
      if (time < m.triggerActionTime && !m.l2dIsPlaying) m.applyTrigger()
    }
  },
  /** type 5 DRAG_RELATION_IDLE（DD:1097-1104）：每帧（受冷却闸、无按压要求）const_fit 逐项——当前变体等于 entry.idle 且未播放 → setTargetValue（原文不做 fix），多项命中全执行。
   * 每帧重设清平滑进度（游戏 setTargetValue 同款），实际两帧内贴住目标；本型从不调 triggerAction，冷却只来自 PLAY 塌缩。 */
  5(m) {
    const fit = m.actionTrigger.const_fit
    if (!Array.isArray(fit) || m.l2dIsPlaying) return
    for (const e of fit) {
      if (m.orch.idleIndex === e.idle) m.setTargetValue(e.target)
    }
  },
  /** type 3 DRAG_DOWN_ACTION：按住 time 秒（无 time 时取 action_list 当前项的 time）顺序播 action_list；按住期间逐项推进，松手时若下标已离开 1 且配置 last，跳到列表末项播收尾动作（apply 内末位回卷）。
   * 按压计时用 _downTime，每次触发后重置——长按循环播完整个列表。 */
  3(m, now) {
    if (m._active) {
      // 游戏按住期间每帧 setAbleWithFlag(true)（updateTrigger 的冷却 gate 与本处一致：冷却中到不了这里）；ableFlag 屏蔽一切动作播放，但按住触发的动作要播出，靠触发瞬间临时开窗（见下）
      m.orch.pressLock(`type3 按住 ${m.drawAbleName}`, true)
      if (m.l2dIsPlaying) return
      const list = m.actionTrigger.action_list
      const item = Array.isArray(list)
        ? list[Math.min(Math.max(m.actionListIndex, 1), list.length) - 1]
        : null
      const hold = m.actionTrigger.time ?? item?.time ?? 0
      if (now - m._downTime >= hold) {
        // ableFlag 开窗（游戏 setAbleWithFlag(false) → EVENT_ACTION_APPLY → setAbleWithFlag(true)）：按住屏蔽的是其余一切播放路径，本机自发触发的动作必须能过 checkEnablePlay——wuzang_3 的充能姿势 touch_drag2 就是在这扇窗里播出的
        // applyTrigger 同步走 playAction，窗口内完成
        m.orch.pressLock('type3 开窗', false)
        m.applyTrigger()
        // 游戏触发后即清单触发标记（下标 ≠1 时），让下一项可继续触发
        if (m.actionListIndex !== 1) m.isTriggerAtion = false
        m.orch.pressLock('type3 开窗毕', true)
        m._downTime = now
      }
    } else if (m.actionTrigger.last && m.actionListIndex !== 1) {
      // 松手收尾：跳到末项播收尾动作，随后立即清冷却与单触发标记（游戏 checkResetTriggerTime 的 last 分支 + 松手分支，DD:1067-1073）
      m.orch.pressLock('type3 收尾', false)
      m.actionListIndex = m.actionTrigger.action_list.length
      m.applyTrigger()
      m.nextTriggerTime = 0
      m.isTriggerAtion = false
    } else {
      // 松手后的常规解锁（DD:1074-1076 else 分支）——缺了这条，按住触发改锁后松手锁会滞留
      m.orch.pressLock(`type3 松手后 ${m.drawAbleName}`, false)
    }
  },
  /** type 4 DRAG_RELATION_XY：按住拖动，双轴都进 num 邻域（容差 |num|·25%）持续 time 秒触发。计时器 startDrag 归零、离开邻域不累计（不清零，与游戏一致） */
  4(m, now, dt) {
    if (!m._active || m.l2dIsPlaying) return
    const num = m.actionTrigger.num
    if (!Array.isArray(num) || num.length < 2) return
    const nearX =
      Math.abs(m.fixTarget(m.offsetDragX) - num[0]) <= Math.abs(num[0]) * 0.25
    const nearY =
      Math.abs(m.fixTarget(m.offsetDragY) - num[1]) <= Math.abs(num[1]) * 0.25
    if (nearX && nearY) {
      m.triggerActionTime += dt
      if ((m.actionTrigger.time ?? 0) < m.triggerActionTime) m.applyTrigger()
    }
  },
  /** type 12 DRAG_EXTEND_ACTION_RULE（DD:1175-1178）：一次性置 extendActionFlag（原文永不清理，移植在 reset 清）。本机不是触发器而是动作过滤门：裁决在控制层 checkEnablePlay（CT:176-188）里先于白/黑名单查询 checkActionInExtend——shengluyisi_5 用它屏蔽系统动作 */
  12(m) {
    m.extendActionFlag = true
  },
  /** type 8 DRAG_DOWN_TOUCH：按住充能，每帧 target += dt/delta（delta 秒/单位），经 fix 钳制；按压期间保持机器可拖标记。
   * 游戏 setAbleWithFlag(_active)（DD:1114）同样每帧覆写、同样被冷却闸压制——多机共享锁的覆写冲突是原文结构性形态，非移植缺陷。 */
  8(m, now, dt) {
    m.orch.pressLock(`type8 ${m.drawAbleName}${m._active ? ' 按住' : ' 松开'}`, m._active)
    if (m._active) {
      m.setTargetValue(m.fixTarget(m.parameterTargetValue + dt / (m.actionTrigger.delta || 1)))
    }
  },
  /** type 7 DRAG_LISTENER_EVENT（DD:1109-1112）：原文 apply 分支前置 _listenerTrigger，该字段全文件只读不写（live2ddrag.lua:1110 唯一出现）——游戏里这条触发路径就是死的；机器的真实行为全在 onListenerEvent 的监听响应（已移植）。占位空处理器让 step 的分发免打"未实现"告警，语义与原文一致：什么都不发生。 */
  7() {},
  /** type 10 DRAG_ANIMATION_PLAY（DD:1137-1165）：动作链——当前播出的 state 名等于 trigger_name（"idle" 拼 trigger_index>0 的序号）且变体号等于 trigger_index 时，归一化播进过 trigger_rate 即触发本机 action（baifeng_2 的 idle9 播到 95% 接 touch_drag9）。
   * animationPlayApply 单次闩锁：命中期间不再触发，state 离开（含链尾动作起播）后复位——游戏在 IsName 不匹配的 else 分支清标记，链尾动作播完回 idle9 后会再次过点再次触发，循环保持原文语义。
   * 归一化时间 = 起播时刻起的经过时长 ÷ clip 时长（interaction.json clips 表，编排器 noteMotionStart 记 playStartAt、mount/sim 注入 clipDurationOf）；表缺时长时跳过（不闩锁，原文该分支总有时长可查）。 */
  10(m, now) {
    const at = m.actionTrigger
    let state = at.trigger_name
    if (state === 'idle' && at.trigger_index > 0) state += at.trigger_index
    if (m.orch.playingClip !== state || m.orch.idleIndex !== at.trigger_index) {
      m.animationPlayApply = false
      return
    }
    if (m.animationPlayApply) return
    const duration = m.orch.clipDurationOf?.(state)
    if (!duration) return
    const animNow = Number.isFinite(m.orch.model?.elapsedTime) ? m.orch.model.elapsedTime / 1000 : now
    if (at.trigger_rate <= (animNow - m.orch.playStartAt) / duration) {
      m.applyTrigger()
      m.isTriggerAtion = false
      m.animationPlayApply = true
    }
  },
}

// dragmachine/machine.js
/**
 * 单台拖拽参数机（游戏 Live2dDrag 类的 Web 还原）。模块级约定与触发类型总览见同目录 index.js 头注释；触发处理器表在 triggers.js。
 * == 状态变量契约（属主 × 写入点 × 复位责任） ==（改任何状态前先查这张表：跨域残留类 bug 的根因几乎都是"绕过属主直改"或"漏了某条路径的复位"；行末标注原文依据，live2ddrag.lua = DD）
 * | 变量 | 写入点（复位责任见末列） | 复位时机 |
 * | _active | onDown 置真；onUp/onCancel/stopDragIfApply 置假 | reset |
 * | clickTriggerTime | onDown(down型)/onUp 判定成功置；applyClickTrigger/step 作废清 | reset |
 * | nextTriggerTime | triggerAction 置 limitTime；noteMotionStart 塌缩 0.2；type3+last（onUp/stopDragIfApply/checkResetTriggerTime）与 type3 松手清零 | step 递减 / reset |
 * | isTriggerAtion | triggerAction 置真；无 action 分支/focus=1/type3 下标≠1/step !playing 清——step 每帧 !playing 即清是刻意偏离（原文只在状态广播释放 DD:1389，播放失败会滞留到下次广播，移植版取更宽容语义，不改） | reset |
 * | parameterToStart | onUp/onCancel（revert>0）置；step 归零并回 startValue | reset |
 * | parameterSmoothTime | onDown=smooth；onUp/onCancel=smoothRevert；reset=smooth | reset（跨域残留防回归点） |
 * | actionListIndex | onDown(type3)/applyTrigger 推进回绕/onListenerEvent 命中/loadSaved | reset / clearData |
 * | triggerActionTime | onDown 归零；type 1/4 累加（触发不清零，防重发靠双闸 DD:246） | reset |
 * | extendActionFlag | type12 handler 置真（一次性） | reset |
 * | animationPlayApply | type10 handler 闩锁（state 命中触发后置真）；state 离开清 | reset |
 * | offsetDragX/Y/TargetX/Y | onMove 累加；step 每 tick 落 target（游戏 updateDrag）；commitDragBase 落账；updatePartsSnap 吸附覆盖；step(checkReset)/onIdleChanged/loadSaved/reset 回 startValue | 各自路径 + reset |
 * | relations[].value/velocity/enable | updateRelations 每帧 | reset |
 * 按压锁 machineAble 属主在编排器（orchestrator.pressLock），本文件禁止直改。
 */

/** 游戏点击判定阈值（live2ddrag.lua checkClickAction）：位移 <30px 且时长 <0.5s */
const CLICK_RADIUS = 30
const CLICK_TIME = 0.5
/** 点击确认延迟：松手判定成功后 0.1s 才真正触发（游戏 clickTriggerTime） */
const CLICK_CONFIRM = 0.1
/** 数值吸附死区：与目标差 <0.05 直接贴合（游戏 updateParameterValue） */
const VALUE_EPS = 0.05
/** 平滑进度推进速率：游戏端 stepParameter 挂 30Hz 定时器，平滑进度每 tick 只走 Time.fixedDeltaTime(0.02s)（live2ddrag.lua DD:824），即每秒走 0.02×30=0.6——配置 100ms 的平滑实际耗时约 167ms，这就是拖拽阻尼感的来源。写成速率×dt 的形式使任意帧率下耗时一致；localStorage l2d_fixedDt 可覆盖 fixedDeltaTime 便于实机对照（Node 单测无 localStorage，须 typeof 守卫） */
const SMOOTH_RATE =
  ((typeof localStorage !== 'undefined' && Number(localStorage.getItem('l2d_fixedDt'))) || 0.02) * 30

/** Unity Mathf.SmoothDamp（maxSpeed 无穷）逐帧移植：relation_parameter 的联动参数用它平滑跟随拖动量，与线性 CustomSmoothValue 的手感不同——接近目标时先冲过再被阻尼拉回。vel 为速度状态（跨帧保持，存 relation 上）。 */
function smoothDamp(current, target, vel, smoothTime, dt) {
  smoothTime = Math.max(0.0001, smoothTime)
  const omega = 2 / smoothTime
  const x = omega * dt
  const exp = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
  const origTarget = target
  let change = current - target
  target = current - change
  const temp = (vel + omega * change) * dt
  vel = (vel - omega * temp) * exp
  let output = target + (change + temp) * exp
  if (origTarget - current > 0 === output > origTarget) {
    output = origTarget
    vel = (output - origTarget) / dt
  }
  return [output, vel]
}

/** 目标值修正（游戏 fixParameterTargetValue）：drag_direct 方向闸门 + range_abs 取绝对值 + range 钳制。机器与 relation 共用，参数各传 */
function fixRange(v, range, rangeAbs, dragDirect) {
  if (v < 0 && dragDirect === 1) v = 0
  else if (v > 0 && dragDirect === 2) v = 0
  if (rangeAbs) v = Math.abs(v)
  if (v < range[0]) v = range[0]
  else if (range[1] < v) v = range[1]
  return v
}

/** 单台参数机，对应一条 ship_l2d 条目（游戏 Live2dDrag 类） */
class DragMachine {
  constructor(entry, orch) {
    this.orch = orch
    this.id = entry.id
    this.drawAbleName = entry.draw_able_name || ''
    this.parameterName = entry.parameter
    this.mode = entry.mode && entry.mode !== 0 ? entry.mode : 1
    this.startValue = entry.start_value || 0
    this.range = Array.isArray(entry.range) ? entry.range : [0, 0]
    // offset = 拖动 1 单位参数所需像素数；0 视为无拖拽
    this.offsetX = entry.offset_x || 0
    this.offsetY = entry.offset_y || 0
    // 单位归一：配置值 ÷1000 = 秒
    this.smooth = (entry.smooth || 0) / 1000
    this.smoothRevert = (entry.revert_smooth || 0) / 1000
    this.revert = entry.revert === -1 ? -1 : (entry.revert || 0) / 1000
    this.ignoreReact = entry.ignore_react === 1
    this.ignoreAction = entry.ignore_action === 1
    this.dragDirect = entry.drag_direct || 0
    this.rangeAbs = entry.range_abs === 1
    this.partsData = Array.isArray(entry.parts_data?.parts) ? entry.parts_data.parts : null
    // parts_data.type：吸附方向（1/缺省=最近档位、2=只吸附 ≤ 当前值的档位、3=只吸附 ≥ 当前值的档位；充能机 type 2 配升序档位，松手落在已达档位）
    this.partsDataType = entry.parts_data?.type ?? null
    // revert_idle_index：idle 变体切到名单内时参数整体复位（true = 任意变体都复位）。bake 产物里的字符串形态（如 "1"）在游戏里同样不匹配任何分支，视为未配置
    this.revertIdleIndex = Array.isArray(entry.revert_idle_index)
      ? entry.revert_idle_index
      : entry.revert_idle_index === true
        ? true
        : null
    // relation_parameter 联动参数（游戏 _relationParameterList）：type 101/102 跟随拖动量、103 跟随连点下标查 relation_value、104 idle+计时（未实现），其余跟随机器参数目标值但 enable=false 恒不写。target 有值时直写不平滑；smooth/range/range_abs/drag_direct/mode 缺省回落机器自身配置
    this.relations = Array.isArray(entry.relation_parameter?.list)
      ? entry.relation_parameter.list.map((r) => ({
          type: r.type,
          name: r.name,
          start: r.start,
          target: r.target,
          smooth: r.smooth != null ? r.smooth / 1000 : null,
          range: Array.isArray(r.range) ? r.range : null,
          rangeAbs: r.range_abs === 1 ? true : null,
          dragDirect: r.drag_direct ?? null,
          mode: r.mode,
          relationValue: Array.isArray(r.relation_value) ? r.relation_value : null,
          // 运行时：平滑输出值 / SmoothDamp 速度 / 本帧是否可写
          value: r.start ?? this.startValue,
          velocity: 0,
          enable: false,
          warned: false,
        }))
      : []
    this.actionTrigger = entry.action_trigger && typeof entry.action_trigger === 'object' ? entry.action_trigger : null
    this.actionTriggerActive = entry.action_trigger_active || null
    // 联动层数据（游戏 live2ddrag.lua 的 listenerType/listenerChange/listenerApply）：{type, change: [[kind, matchList, value, listIndex?]], apply: [kind, ranges]}
    this.listenerData = entry.listener_data && typeof entry.listener_data === 'object' ? entry.listener_data : null
    this.revertActionIndex = entry.revert_action_index === 1
    // save_parameter=-1 不持久化；revert=-1 的机器松手即存（游戏 saveData）
    this.saveParameterFlag = entry.save_parameter !== -1
    this.limitTime = entry.limit_time > 0 ? entry.limit_time : 4

    // ---- 运行时状态（字段名对齐游戏，便于对照逆向）----
    this.parameterValue = this.startValue
    this.parameterTargetValue = this.startValue
    this.parameterStartValue = this.startValue
    this.parameterSmooth = 0
    this.parameterSmoothTime = this.smooth
    this.parameterToStart = null // 回弹倒计时（秒），null = 未启动
    this._active = false
    this._downPos = { x: 0, y: 0 }
    this._downTime = 0
    this._upPos = { x: 0, y: 0 }
    this.clickTriggerTime = null
    this.nextTriggerTime = 0 // 触发冷却
    this.isTriggerAtion = false // 动作已触发未播完标记（游戏 isTriggerAtion）
    this.extendActionFlag = false // type 12 扩展门置位（游戏 extendActionFlag）
    this.animationPlayApply = false // type 10 动作链单次闩锁（游戏 animationPlayApply）
    this.offsetDragX = this.startValue
    this.offsetDragY = this.startValue
    this.offsetDragTargetX = this.startValue
    this.offsetDragTargetY = this.startValue
    // 连点循环下标（type 6，1 起；读档在编排器构造处，游戏 loadData 的 GetDragActionIndex or 1）
    this.actionListIndex = 1
    // type 3/4 的按压累计计时（游戏 triggerActionTime：startDrag 归零）
    this.triggerActionTime = 0
    this._writeSeq = 0
    this.warned = false
  }

  /** 模型里是否存在本机参数（不存在则只记账不写模型，与游戏 GetCubismParameter 为 nil 一致） */
  hasParam() {
    return this.orch.paramIndex(this.parameterName) >= 0
  }

  /** 本机参数是否写模型（游戏 _parameterUpdateFlag）：类型白名单（2 点击 / 5 idle 跟随 / 7 监听 / 8 充能 / 10 动作链 / 13 参数移动 / 14 上下行 / 15 下棋）恒写；有拖拽量的机器经 updateDrag 置真。
   * type 3/4/6/9/11/12 的参数只是内部记账（type 9 的点参判定读的就是模型实时值），写模型反而会把内部值漏到画面上。 */
  writesParam() {
    if (this.offsetX || this.offsetY) return true
    const t = this.actionTrigger?.type
    return t === 2 || t === 5 || t === 7 || t === 8 || t === 10 || t === 13 || t === 14 || t === 15
  }

  /** 触发冷却与单触发互斥（游戏 isActionTriggerAble） */
  triggerAble(dt) {
    if (!this.actionTrigger?.type) return false
    if (this.nextTriggerTime > 0) {
      this.nextTriggerTime = Math.max(0, this.nextTriggerTime - dt)
      return false
    }
    return !this.isTriggerAtion
  }

  /** type 2/6/9/11 点击触发：checkClickAction 判定成功后由 step 调到（clickTriggerTime 到期窗口内）。播放 action（白名单检查在编排器 playAction 里）并应用 activeData；无 action 的机器只做 target 切换。
   * type 9 在触发前先查他参是否贴近 num（±0.05，游戏 EVENT_GET_PARAMETER 回调），不贴近则白点。
   * type 11 同读他参现值但按区间放行（DD:1028-1043：num[0] ≤ 值 < num[1] 才触发）；num 缺省回落 action_list 当前项（与 type 1 同款的 updateTrigger 前置取值）。 */
  async applyClickTrigger() {
    this.clickTriggerTime = null
    this.orch.pressLock(`点击确认 ${this.drawAbleName}`, false)
    const at = this.actionTrigger
    if (at?.type === 9) {
      const v = this.orch.readParameter(at.parameter ?? this.parameterName)
      if (v == null || Math.abs((at.num ?? 0) - v) > 0.05) {
        this.orch.debug?.(
          `${this.parameterName} type9 他参 ${at.parameter}=${v?.toFixed?.(2) ?? v} 未贴近 ${at.num}，不触发`,
        )
        return
      }
    }
    if (at?.type === 11) {
      const item = Array.isArray(at.action_list)
        ? at.action_list[Math.min(Math.max(this.actionListIndex, 1), at.action_list.length) - 1]
        : null
      const num = at.num ?? item?.num
      const v = this.orch.readParameter(at.parameter ?? this.parameterName)
      if (num == null || v == null || !(num[0] <= v && v < num[1])) {
        this.orch.debug?.(
          `${this.parameterName} type11 他参 ${at.parameter}=${v?.toFixed?.(2) ?? v} 不在区间 [${num?.[0]},${num?.[1]})，不触发`,
        )
        return
      }
    }
    const applied = await this.applyTrigger()
    // DRAG_CLICK 通知（DD:1022-1042/1130-1136）：type 2/9/11 的 apply 回调包 onEventNotice(ON_ACTION_DRAG_CLICK)，
    // 载荷由 onEventNotice 自造（getCommonNoticeData，恒非 nil）；type 6 不传回调不发（DD:1105-1109）。
    // slot17 对播放结果无守卫（播不出去也发）；重复 idle 豁免在回调打包前 return，被豁免的触发不发
    if (applied && this.actionTrigger?.type !== 6) this.orch.notice(2, { draw_able_name: this.drawAbleName })
  }

  /** 游戏按住期间的收尾豁免（isApplyStopDrag DD:543）：仅 type 14（DRAG_MOVE_DOWN_UP）为 false，本型未移植，恒可收尾 */
  isApplyStopDrag() {
    return this.actionTrigger?.type !== 14
  }

  /** 游戏触发收尾（apply 块三分支的 slot11，DD:424-428/443-484）：按压中触发即松开拖拽——单 action 触发、action_list 回绕、无 action 触发三处调用；action_list 非回绕推进不调。未按压 no-op（游戏 stopDrag 整体被 _active 包裹，DD:257）。
   * 尾部对齐游戏 stopDrag（DD:256-280）：回弹倒计时、type3+last 清冷却（checkResetTriggerTime）、拖拽基准落账、档位吸附、存档；不动按压锁——游戏靠下一帧 updateTrigger 松手分支解锁（DD:1074-1076）。 */
  stopDragIfApply() {
    if (!this.isApplyStopDrag() || !this._active) return
    this._active = false
    if (this.revert > 0) {
      this.parameterToStart = this.revert
      this.parameterSmoothTime = this.smoothRevert
    }
    if (this.actionTrigger?.type === 3 && this.actionTrigger.last) this.nextTriggerTime = 0
    this.commitDragBase()
    this.updatePartsSnap()
    this.saveData()
  }

  /** 游戏触发入口（onEventCallback EVENT_ACTION_APPLY 的 action 分支）。触发冷却/连点下标的推进都按游戏 apply 块的分支顺序落账：先取本次 action 与 activeData（type 6 从 action_list 按 actionListIndex 取并推进下标），再过重复 idle 豁免，最后才是 circle/target 与播放（async：等待引擎真实播放结果后才应用 activeData） */
  async applyTrigger() {
    const at = this.actionTrigger
    if (!at) return false
    let activeData = this.actionTriggerActive
    let action = null
    if (Array.isArray(at.action_list) && at.action_list.length) {
      // 连点循环（type 6）：本次播 action_list[actionListIndex]，随后下标推进、末位回卷（回卷即一轮连点完成，游戏在此收尾拖拽）；下标推进发生在重复 idle 豁免之前——被豁免跳过的触发同样消耗一次下标
      const idx = Math.min(Math.max(this.actionListIndex, 1), at.action_list.length)
      action = this.filterAction(at.action_list[idx - 1]?.action)
      const activeList = activeData?.active_list
      if (Array.isArray(activeList) && idx <= activeList.length) activeData = activeList[idx - 1] ?? null
      this.actionListIndex = idx === at.action_list.length ? 1 : idx + 1
      // revert_action_index：下标一推进，参数立刻回起始值（游戏 updateStateData 的 lastActionIndex != actionListIndex 分支，隔帧生效这里就地生效）
      if (this.revertActionIndex) this.setTargetValue(this.startValue)
      if (action) this.triggerAction()
      // 回绕即一轮完成：slot11 收尾松开拖拽（DD:461-467，非回绕推进不调）
      if (idx === at.action_list.length) this.stopDragIfApply()
    } else if (at.action != null) {
      // action 分支（可为随机数组）；空串动作走编排器的"空触发"路径
      action = this.filterAction(at.action)
      this.triggerAction()
      this.stopDragIfApply()
    } else {
      // 无 action 无 action_list（circle/target 纯开关机）：游戏同样过一遍 triggerAction，但立即清掉单触发标记（isTriggerAtion 不滞留）
      this.triggerAction()
      this.isTriggerAtion = false
      this.stopDragIfApply()
    }
    // 重复 idle 豁免：目标 idle 与当前相同且未开 repeat_flag 时整个触发跳过（菜单已摊开时再点摊开区无效，游戏 onEventCallback 的前置检查）；返回 false 告知点击层豁免（游戏在回调打包前 return，DRAG_CLICK 通知一并消失）
    if (activeData?.idle != null) {
      const idle = activeData.idle
      const same =
        typeof idle === 'number'
          ? idle === this.orch.idleIndex
          : Array.isArray(idle) && idle.length === 1 && idle[0] === this.orch.idleIndex
      if (same && !activeData.repeat_flag) {
// debug 读数：触发链关键步，debugHook 接线见 l2d/mount.js
        this.orch.debug?.(
          `${this.parameterName} 重复idle豁免(目标${idle}==当前${this.orch.idleIndex})触发跳过`,
        )
        return false
      }
    }
    // circle + target：点击把参数设到 target；已在 target 则回 startValue（0↔1 图层切换的机制）
    let target = at.target ?? null
    if (at.circle != null && target != null && target === this.parameterTargetValue) {
      target = this.startValue
    }
    if (target != null) {
      this.setTargetValue(target)
      if (at.target_focus === 1) this.setParameterValue(target) // 跳变，不过平滑
    }
    if (at.focus === 1) this.isTriggerAtion = false
    // 播放与否决定 activeData 是否应用（游戏 playAction 失败即不应用）
    await this.orch.onActionApply(this, action, activeData)
    return true
  }

  filterAction(action) {
    return Array.isArray(action) ? action[Math.floor(Math.random() * action.length)] : action
  }

  /** 联动层（游戏 live2ddrag.lua onListenerEvent）：编排器把事件扇给全部机器，这里分两段——
   * ① 冷却副作用（onListenerTrigger DD:205-215）：DRAG_CLICK 时 click_cd 名单含被点分区者自封 limitTime 冷却；PLAY 的 min(limitTime,0.2) 塌缩在编排器 noteMotionStart 统一收口（覆盖非机器路径），不在此重复。DOWN/XY_TRIGGER/DRAG_TRIGGER 无 click_cd 分支。
   * ② listenerType 匹配的机器才继续：change 名单按事件类型取校验名（PLAY=动作名 / DRAG_CLICK=被点分区名 getCommonNoticeData().draw_able_name / CHANGE_IDLE=变体号，区分大小写与数字/字符串）做 contains 命中 → kind 1 相对增量（target += value）、kind 2 绝对赋值（target = value；数据定案：kind1 全是 ±Δ 计数/充能条，kind2 是分区→档位阶梯与置位/清零对），过 fixTarget 钳制；命中即复位连点下标（第 4 元缺省 1——配置从未写过第 4 元，缺省复位是真实副作用）。
   * change_focus=false 的暂存分支配置零使用，未移植。
   * ③ apply 段（kind 1 全库仅 20703701 用）：target 落进区间 [low,high) → 整包 {idle, activeData} 交编排器 applyActiveData（游戏 EVENT_CHANGE_IDLE_INDEX 处理器），idle_enable/idle_ignore 按该变体取名单后再切 idle。多区间命中取最后一条、目标 idle 与当前变体相同时整个事件不发（enable/ignore 一并跳过，DD:183-193）。
   */
  onListenerEvent(type, data) {
    if (type === 2 && Array.isArray(this.actionTrigger?.click_cd) && this.actionTrigger.click_cd.includes(data.draw_able_name)) {
      this.nextTriggerTime = this.limitTime
    }
    const ld = this.listenerData
    if (!ld || ld.type !== type) return
    const checkName =
      type === 1 ? data.action : type === 2 ? data.draw_able_name : type === 3 ? data.idle : undefined
    if (checkName == null) return
    let changed = false
    for (const ch of ld.change ?? []) {
      if (!Array.isArray(ch?.[1]) || !ch[1].includes(checkName)) continue
      this.setTargetValue(this.fixTarget(ch[0] === 1 ? this.parameterTargetValue + ch[2] : ch[2]))
      changed = true
      const listIndex = ch.length >= 4 ? ch[3] : 1
      if (listIndex > 0) this.actionListIndex = listIndex
// debug 读数：触发链关键步，debugHook 接线见 l2d/mount.js
      this.orch.debug?.(
        `${this.parameterName} 联动 type${type} 命中[${checkName}] kind${ch[0]} ${ch[2]} → target ${this.parameterTargetValue}`,
      )
    }
    if (!changed) return
    const apply = ld.apply
    if (!Array.isArray(apply) || apply[0] !== 1) return
    // 多区间命中取最后一条（DD:187-191 循环覆写不 break）；目标 idle 与当前变体相同时整个 EVENT_CHANGE_IDLE_INDEX 不发——enable/ignore 落账一并跳过（DD:193 守卫），不是"切了没效果"而是"根本没切"
    let hit = null
    for (const range of apply[1] ?? []) {
      const [low, high, idle] = range
      if (this.parameterTargetValue >= low && this.parameterTargetValue < high) hit = idle
    }
    if (hit != null && hit !== this.orch.idleIndex) {
      this.orch.debug?.(`${this.parameterName} 联动 apply 命中 → idle ${hit}`)
      this.orch.applyActiveData(this.id, this.actionTriggerActive, true, hit)
    }
  }

  /** 触发冷却启动（游戏 triggerAction） */
  triggerAction() {
    this.nextTriggerTime = this.limitTime
    this.isTriggerAtion = true
  }

  /** type 12 扩展门裁决（游戏 checkActionInExtendFlag DD:1281-1314，由控制层 checkEnablePlay CT:176-188 在白/黑名单之前查询）：返回 'block' 拦截 / 'pass' 直通（越过白/黑名单与按压锁——锁以白名单实现，直通同样越过）/ null 不表态。
   * 参数值按名查他机 parameterValue（EVENT_GET_DRAG_PARAMETER CT:347-358：后注册者胜出、缺省 0；不是模型实时值也不是 targetValue）；区间左开右闭 (num[0], num[1]]。
   * 名单取本机 actionTriggerActive.ignore/.enable（bake 空表 {} 经 Array.isArray 判假即不含动作），同命中时 ignore 优先（CT:181-185 if/elseif 顺序）。 */
  checkActionInExtend(actionName) {
    if (!this.extendActionFlag) return null
    const num = this.actionTrigger.num
    if (!Array.isArray(num) || num.length < 2) return null
    const v = this.orch.readDragParameter(this.actionTrigger.parameter)
    if (!(num[0] < v && v <= num[1])) return null
    const ad = this.actionTriggerActive
    if (Array.isArray(ad?.ignore) && ad.ignore.includes(actionName)) return 'block'
    if (Array.isArray(ad?.enable) && ad.enable.includes(actionName)) return 'pass'
    return null
  }

  // ---- 指针事件（游戏 startDrag / onDrag / stopDrag）----

  onDown(pos, playing) {
    if (this.ignoreAction && playing) {
// debug 读数：触发链关键步，debugHook 接线见 l2d/mount.js
      this.orch.debug?.(`${this.drawAbleName} 播放中拒按(ignore_action=1)`)
      return
    }
    if (this._active) return
    this._active = true
    this._downPos = pos
    this._downTime = performance.now() / 1000
    this.triggerActionTime = 0
    // 连点下标只在 type 3（DRAG_DOWN_ACTION）按下时重置（游戏 startDrag 的 uv0 表只含该类型；type 6 的下标跨按压持续推进）
    if (this.actionTrigger?.type === 3) this.actionListIndex = 1
    this.parameterSmoothTime = this.smooth
    // 按压锁：原文只有无 down 配置的点击型在 checkClickAction firstActive 上锁（DD:1408-1410）；down 配置型按下即触发不上锁，type 3/8 的锁在各自 handler 分支里
    // 锁时机比原文（下一帧 updateTrigger）提前到按下同步，语义等价——本移植 onDown 没有 updateTrigger 帧
    const atDown = this.actionTrigger
    if (atDown && (atDown.type === 2 || atDown.type === 6 || atDown.type === 9 || atDown.type === 11) && !atDown.down) {
      this.orch.pressLock(`按下 ${this.drawAbleName}`, true)
    }
    // down 型触发：按下即排程（游戏 checkClickAction 的 firstActive 分支）
    if (this.actionTrigger?.down && (this.actionTrigger.focus === 1 || !playing)) {
      this.clickTriggerTime = performance.now() / 1000
    }
  }

  onMove(pos) {
    if (!this._active) return
    // 只累加拖动量不落 target——落 target 在 step 每 tick 做（游戏 updateDrag 与 onDrag 分离）
    if (this.offsetX) {
      this.offsetDragX = this.offsetDragTargetX + (pos.x - this._downPos.x) / this.offsetX
    }
    if (this.offsetY) {
      // 游戏用 Unity 屏幕坐标（y 向上），浏览器 y 向下——y 分量取反，否则 offset_y 型机器方向镜像（drag_direct 闸门会把"展开方向"的拖动整个钳死）
      this.offsetDragY = this.offsetDragTargetY + (this._downPos.y - pos.y) / this.offsetY
    }
  }

  /** 松手收尾的基准落账（游戏 stopDrag）：把本次拖到的值经 fix 后写成 offsetDragTarget——下次按住拖动从这里继续累加，滚动条手感就靠它 */
  commitDragBase() {
    this.offsetDragTargetX = this.fixTarget(this.offsetDragX)
    this.offsetDragTargetY = this.fixTarget(this.offsetDragY)
  }

  onUp(pos) {
    if (!this._active) return
    this._active = false
    // 回弹：revert>0 启动倒计时，平滑时间换 revert_smooth
    if (this.revert > 0) {
      this.parameterToStart = this.revert
      this.parameterSmoothTime = this.smoothRevert
    }
    const now = performance.now() / 1000
    this._upPos = pos
    const dx = Math.abs(pos.x - this._downPos.x) < CLICK_RADIUS
    const dy = Math.abs(pos.y - this._downPos.y) < CLICK_RADIUS
    const quick = now - this._downTime < CLICK_TIME
    const at = this.actionTrigger
    // 走 checkClickAction 点击判定的类型（2 点击 / 6 连点 / 9 点参 / 11 点区间）；其余类型松手只收尾（游戏里它们的 updateTrigger 分支不调 checkClickAction）
    const clickJudged = at?.type === 2 || at?.type === 6 || at?.type === 9 || at?.type === 11
    // 反应动作播放中点击不触发；例外是 focus=1 且播的正是本机动作（游戏 checkClickAction：未播放恒可点，播放中仅上述例外）
    const clickAllowed = this.orch.isPlaying
      ? at?.focus === 1 && this.orch.playActionName === at.action
      : true
    if (at?.down) {
      // down 型在按下时已排程，松手只收尾
    } else if (clickJudged && dx && dy && quick && clickAllowed) {
      // 松手判定成功，0.1s 后触发（游戏 clickTriggerTime）
      this.clickTriggerTime = now + CLICK_CONFIRM
// debug 读数：触发链关键步，debugHook 接线见 l2d/mount.js
      this.orch.debug?.(`${this.parameterName} 点击判定成功,0.1s后触发`)
    } else {
      this.orch.pressLock(`非点击松手 ${this.drawAbleName}`, false)
      if (clickJudged) {
// debug 读数：触发链关键步，debugHook 接线见 l2d/mount.js
        this.orch.debug?.(
          `${this.parameterName} 非点击松手` +
            (!dx || !dy ? '(位移超30px)' : '') +
            (!quick ? '(按压超0.5s)' : '') +
            (!clickAllowed ? '(反应动作播放中)' : ''),
        )
      }
    }
    // type 3 + last：松手清冷却，让收尾分支（step 的非按住路径）立即可判（游戏 stopDrag -> checkResetTriggerTime 的 last 分支）
    if (at?.type === 3 && at.last) this.nextTriggerTime = 0
    this.commitDragBase()
    this.updatePartsSnap()
    this.saveData()
  }

  /** 松手取消（pointercancel）：不构成点击，直接收尾 */
  onCancel() {
    if (!this._active) return
    this._active = false
    if (this.revert > 0) {
      this.parameterToStart = this.revert
      this.parameterSmoothTime = this.smoothRevert
    }
    this.orch.pressLock(`取消 ${this.drawAbleName}`, false)
    this.commitDragBase()
    this.updatePartsSnap()
    this.saveData()
  }

  /** parts_data 档位吸附：松手时目标值贴到档位（游戏 updatePartsParameter）。只对有拖拽量（offset_x/y）或 type 8 充能的机器生效；type 决定候选档位方向：1/缺省=最近档位、2=只取 ≤ 当前值（充能落位）、3=只取 ≥ 当前值 */
  updatePartsSnap() {
    if (!this.partsData) return
    if (!(this.offsetX || this.offsetY || this.actionTrigger?.type === 8)) return
    const value = this.parameterTargetValue
    let best = null
    let bestDist = null
    this.partsData.forEach((part, i) => {
      if (this.partsDataType === 2 && part > value) return
      if (this.partsDataType === 3 && part < value) return
      const dist = Math.abs(value - part)
      if (best === null || dist < bestDist) {
        bestDist = dist
        best = i
      }
    })
    if (best === null) return
    const snapped = this.partsData[best]
    this.offsetDragTargetX = snapped
    this.offsetDragTargetY = snapped
    if (snapped !== this.parameterTargetValue) this.setTargetValue(snapped)
  }

  /** 目标值修正：drag_direct 方向闸门 + range_abs 取绝对值 + range 钳制（游戏 fixParameterTargetValue） */
  fixTarget(v) {
    return fixRange(v, this.range, this.rangeAbs, this.dragDirect)
  }

  /** relation 版修正：relation 自带 range/range_abs/drag_direct 优先，缺省回落机器配置（游戏 fixRelationParameter） */
  fixRelation(r, v) {
    return fixRange(v, r.range ?? this.range, r.rangeAbs ?? this.rangeAbs, r.dragDirect ?? this.dragDirect)
  }

  setTargetValue(v) {
    if (v === this.parameterTargetValue && this.parameterValue !== this.parameterTargetValue) return
    this.parameterSmooth = 0
    this.parameterStartValue = this.parameterValue
    this.parameterTargetValue = v
    if (this.orch) this._writeSeq = ++this.orch._writeCounter
  }

  setParameterValue(v) {
    this.parameterValue = v
    if (this.orch) this._writeSeq = ++this.orch._writeCounter
  }

  /** 每帧步进（游戏 stepParameter 的 updateParameterValue + checkReset + 触发调度） */
  step(dt, now, playing, playActionName) {
    this.l2dIsPlaying = playing
    this.l2dPlayActionName = playActionName
    if (this.isTriggerAtion && !playing) this.isTriggerAtion = false
    const able = this.triggerAble(dt)
    // 点击确认窗口：到期且不在冷却中才触发，过窗（>0.1s）作废（游戏里 checkClickAction 在 updateTrigger 内、受 isActionTriggerAble 前置过滤）
    if (this.clickTriggerTime != null && now >= this.clickTriggerTime) {
      if (able && now - this.clickTriggerTime <= CLICK_CONFIRM) this.applyClickTrigger()
      else {
        this.clickTriggerTime = null
        this.orch.pressLock(`确认窗作废 ${this.parameterName}`, false)
// debug 读数：触发链关键步，debugHook 接线见 l2d/mount.js
        this.orch.debug?.(
          `${this.parameterName} 确认窗口作废(${able ? '过窗' : `冷却中${this.nextTriggerTime.toFixed(2)}s`})`,
        )
      }
    }
    if (able && this.actionTrigger) {
      const handler = TRIGGER_HANDLERS[this.actionTrigger.type]
      if (handler) handler(this, now, dt)
      else if (
        !this.warned &&
        this.actionTrigger.type !== 2 &&
        this.actionTrigger.type !== 6 &&
        this.actionTrigger.type !== 9 &&
        this.actionTrigger.type !== 11
      ) {
        this.warned = true
        console.warn(`[l2d] ship_l2d ${this.id}（${this.drawAbleName}）触发类型 ${this.actionTrigger.type} 未实现，已忽略`)
      }
    }
    // 回弹倒计时：归零回 startValue 并复位拖拽基准（游戏 checkReset）
    if (this.parameterToStart != null && !this._active) {
      this.parameterToStart -= dt
      if (this.parameterToStart <= 0) {
        this.parameterToStart = null
        this.setTargetValue(this.startValue)
        this.offsetDragX = this.offsetDragTargetX = this.startValue
        this.offsetDragY = this.offsetDragTargetY = this.startValue
      }
    }
    // 拖拽落 target（游戏 updateDrag DD:688）：按住期间每 tick 用当前拖动量重设目标并重启平滑进度——位置不变也重启（start 与 target 重合，参数一步贴合）；Y 优先（原文 slot1 先后被 offsetX/Y 赋值，后者胜）
    if (this._active && (this.offsetX || this.offsetY)) {
      if (this.offsetY) this.setTargetValue(this.fixTarget(this.offsetDragY))
      else this.setTargetValue(this.fixTarget(this.offsetDragX))
    }
    // 平滑趋近目标（游戏 updateParameterValue + Live2DExtend.CustomSmoothValue）：进度按 SMOOTH_RATE×dt 推进，复刻 fixedDeltaTime×30Hz 的 1.67× 时长拉伸
    if (this.parameterValue !== this.parameterTargetValue) {
      const span = Math.abs((this.range[1] ?? 0) - (this.range[0] ?? 0))
      const eps = Math.min(VALUE_EPS, Math.max(1e-4, span * 0.002))
      if (Math.abs(this.parameterValue - this.parameterTargetValue) < eps) {
        this.setParameterValue(this.parameterTargetValue)
      } else if (this.parameterSmoothTime > 0) {
        this.parameterSmooth = Math.min(this.parameterSmooth + SMOOTH_RATE * dt, this.parameterSmoothTime)
        this.setParameterValue(
          this.parameterStartValue +
            (this.parameterTargetValue - this.parameterStartValue) *
              (this.parameterSmooth / this.parameterSmoothTime),
        )
      } else {
        this.setParameterValue(this.parameterTargetValue)
      }
    }
    this.updateRelations(dt)
  }

  /** relation 联动参数逐帧求值（游戏 updateRelationValue）：type 101/102 跟随拖动量 offsetDragX/Y（按下拖动才有新值，松手后保持最后落点）、103 跟随连点下标查 relation_value、其余类型跟随机器参数目标值但恒不可写。
   * 目标值经 relation 自带修正项（缺省回落机器）钳制：有 target 直写；贴近（±0.01）直接吸附；否则 SmoothDamp 平滑（smooth 缺省回落机器 smooth）。 */
  updateRelations(dt) {
    for (const r of this.relations) {
      let raw
      let enable
      if (r.type === 101) {
        raw = this.offsetDragX ?? r.start ?? this.startValue
        enable = true
      } else if (r.type === 102) {
        raw = this.offsetDragY ?? r.start ?? this.startValue
        enable = true
      } else if (r.type === 103) {
        // 游戏是 Lua 1-based 表 relation_value[actionListIndex]（live2ddrag.lua updateRelationValue），JS 数组要 -1 对齐，否则初始就取到第二档、开关整体反相（shengluyisi_5 的 touch_drag20/21 图层开关）
        raw = r.relationValue?.[this.actionListIndex - 1] ?? 0
        enable = true
      } else {
        raw = this.parameterTargetValue
        enable = false
        if (!r.warned) {
          r.warned = true
          console.warn(`[l2d] ship_l2d ${this.id}（${this.drawAbleName}）relation 类型 ${r.type} 未实现，已忽略`)
        }
      }
      r.enable = enable
      if (!enable) continue
      const fixed = this.fixRelation(r, raw)
      if (r.target != null) {
        r.value = r.target
        r.velocity = 0
      } else if (Math.abs(fixed - r.value) <= 0.01) {
        r.value = fixed
        r.velocity = 0
      } else {
        ;[r.value, r.velocity] = smoothDamp(r.value, fixed, r.velocity, r.smooth ?? this.smooth, dt)
      }
    }
  }

  /** idle 变体切换回调（编排器 changeIdleIndex 里广播）：变体切到 revert_idle_index 名单内时参数与拖拽基准整体复位（游戏 updateStateData 的 revertIdleIndex 分支） */
  onIdleChanged(n) {
    const r = this.revertIdleIndex
    if (!(r === true || (Array.isArray(r) && r.includes(n)))) return
    this.setTargetValue(this.startValue)
    this.offsetDragX = this.offsetDragTargetX = this.startValue
    this.offsetDragY = this.offsetDragTargetY = this.startValue
  }

  /** 持久化（游戏 saveData：revert=-1 且未禁用时存目标值；type 6 另存连点下标） */
  saveData() {
    if (this.revert === -1 && this.saveParameterFlag) {
      this.orch.saveValue(String(this.id), this.parameterTargetValue)
    }
    if (this.actionTrigger?.type === 6) {
      this.orch.saveValue(`${this.id}__listIndex`, this.actionListIndex)
    }
  }

  /** HUD 读数用：当前状态下命中本分区是否会有响应。纯查询（不推进冷却、不改状态），供交互点提示按真实路由着色——机器分区不走 interaction.json 的参数门控，红绿必须按机器自己的触发条件判定。
   * 返回 true 可交互 / false 被冷却·单触发·播放中·重复 idle 豁免·点参档位挡下 / null 触发类型未实现。 */
  interactable() {
    const at = this.actionTrigger
    if (!at?.type) return true // 纯拖拽机：按住即响应
    // 按住型（1 拖拽邻域计时 / 3 长按播表 / 4 双轴邻域 / 8 充能）：不冷却不单触发滞留即可响应——type 1 的邻域门槛靠拖拽达成，按压本身恒可发起
    if (at.type === 1 || at.type === 3 || at.type === 4 || at.type === 8) {
      return !(this.nextTriggerTime > 0 || this.isTriggerAtion)
    }
    if (at.type !== 2 && at.type !== 6 && at.type !== 9 && at.type !== 11) {
      // type 10 动作链是纯自动触发（idle 变体过点联动播），不构成用户可点判定——按"被挡"参与分区聚合，不当未实现计橙
      if (at.type === 10) return false
      return null
    }
    if (this.nextTriggerTime > 0 || this.isTriggerAtion) return false
    // 反应播放中仅 focus=1 且播的正是本机动作时可点（checkClickAction 语义，数组 action 与游戏一致按不等处理）
    if (this.orch.isPlaying && !(at.focus === 1 && this.orch.playActionName === at.action)) {
      return false
    }
    // type 9 点参：他参不贴近 num（±0.05）时白点（与 applyClickTrigger 同判据，读模型实时值）
    if (at.type === 9) {
      const v = this.orch.readParameter(at.parameter ?? this.parameterName)
      if (v == null || Math.abs((at.num ?? 0) - v) > 0.05) return false
    }
    // type 11 点区间：他参现值不在 num 区间时白点（与 applyClickTrigger 同判据）
    if (at.type === 11) {
      const item = Array.isArray(at.action_list)
        ? at.action_list[Math.min(Math.max(this.actionListIndex, 1), at.action_list.length) - 1]
        : null
      const num = at.num ?? item?.num
      const v = this.orch.readParameter(at.parameter ?? this.parameterName)
      if (num == null || v == null || !(num[0] <= v && v < num[1])) return false
    }
    // 重复 idle 豁免：目标 idle 与当前相同且未开 repeat_flag 时整个触发跳过
    const idle = this.actionTriggerActive?.idle
    if (idle != null) {
      const same =
        typeof idle === 'number'
          ? idle === this.orch.idleIndex
          : Array.isArray(idle) && idle.length === 1 && idle[0] === this.orch.idleIndex
      if (same && !this.actionTriggerActive.repeat_flag) return false
    }
    return true
  }

  /** 读档（游戏 loadData）：revert=-1 的机器恢复持久化值 */
  loadSaved(value) {
    if (this.revert === -1 && this.saveParameterFlag && value != null) {
      this.setParameterValue(value)
      this.setTargetValue(value)
      this.offsetDragX = this.offsetDragTargetX = value
      this.offsetDragY = this.offsetDragTargetY = value
    }
  }

  /** 全量复位（游戏 clearData，对应"重置交互状态"） */
  reset() {
    this._active = false // 按压中的机器一并松开（编排器 resetAll 调用）
    this.clickTriggerTime = null
    this.parameterToStart = null
    this.isTriggerAtion = false
    this.extendActionFlag = false
    this.animationPlayApply = false
    this.nextTriggerTime = 0
    // 平滑状态一并归位：松手路径会把 parameterSmoothTime 留在 smoothRevert，复位后若不还原，下次触发用回弹时长插值（跨域残留）
    this.parameterSmoothTime = this.smooth
    this.parameterSmooth = 0
    this.actionListIndex = 1
    this.triggerActionTime = 0
    for (const r of this.relations) {
      r.value = r.start ?? this.startValue
      r.velocity = 0
      r.enable = false
    }
    this.setParameterValue(this.startValue)
    this.setTargetValue(this.startValue)
    this._writeSeq = 0
    this.offsetDragX = this.offsetDragTargetX = this.startValue
    this.offsetDragY = this.offsetDragTargetY = this.startValue
  }
}

// dragmachine/orchestrator.js
/** 编排器（游戏 Live2D 类的路由面）：持有全部机器、idle 变体号与动作白/黑名单。单台机器的实现见 machine.js。 */

/** 加载与模型同目录的拖拽参数机配置；缺失（未烘焙/非 L2D 皮肤）返回 null */
async function loadL2dConfig(modelUrl) {
  return fetch(modelUrl.replace(/model3\.json$/, 'l2d.json'))
    .then((r) => (r.ok ? r.json() : null))
    .catch(() => null)
}

/**
 * 编排器：持有全部机器、idle 变体号与动作白/黑名单（游戏 Live2D 类的路由面）。
 * == 编排器级状态契约（属主 × 写入点 × 复位责任） ==
 * | 变量 | 写入点 | 复位时机 |
 * | machineAble（按压锁） | pressLock 唯一入口（写入方全集：machine.onDown/applyClickTrigger/onUp/onCancel/step 窗口作废、triggers.js type3×4+type8、resetAll）；setMachineAble 仅供测试拦截与 pressLock 落底 | pressLock(…,false) 各收尾路径 / resetAll |
 * | isPlaying/playActionName | noteMotionStart 清后按需置真（被顶掉动作不发 finish，起播即清算旧反应）/noteMotionFinish 清 | resetAll；滞留即锁死一切点击（HUD playing 读数） |
 * | enablePlayActions/ignorePlayActions | applyActiveData 唯一写（enable 在场即遮蔽 idle_enable，原文 #x>=0 恒真语义） | resetAll |
 * | idleIndex | changeIdleIndex 唯一写（resetAll 直接置 0） | resetAll |
 * | _lastStartIdle | noteMotionStart 记，noteMotionFinish 用 | resetAll |
 * | activeOwner | applyActiveData 落账（HUD 读数） | resetAll |
 * 机器级状态（_active/isTriggerAtion/nextTriggerTime/…）契约见 machine.js 头注释；写机器状态前先查那张表。
 * @param model pixi Live2DModel
 * @param config loadL2dConfig 的结果
 * @param playAction (clipName) => boolean 播放回调，L2dStage 提供：解析 clip 名 -> 动作组并播放（FORCE），返回是否真的播了
 */
class DragOrchestrator {
  constructor(model, config, playAction) {
    this.model = model
    this.skinId = config.skin_id
    this.idleIndexMap = config.idle_index ?? {}
    this.playAction = playAction
    this.idleIndex = 0 // 变体号不跨会话恢复，见 machines 读档处的注释
    this.enablePlayActions = []
    this.ignorePlayActions = []
    this.machineAble = false // 有机器按下期间屏蔽动作播放（游戏 EVENT_ACTION_ABLE）
    this.isPlaying = false
    this.playActionName = ''
    this.playingClip = '' // 最近一次起播的 clip 名（含 idle 组——type 10 动作链的 state 名判据需要 idle clip 名，playActionName 只记反应动作）
    this.playStartAt = 0 // playingClip 的起播时刻（动画时钟，秒）——type 10 归一化播进度的起算点
    this.clipDurationOf = null // (clipName) => 秒 | undefined，查 clip 时长；mount/sim 从 interaction.json clips 表注入，type 10 用
    this._writeCounter = 0
    this.machines = config.entries.map((e) => new DragMachine(e, this))
    // 读档：只恢复机器拖拽参数值。idle 变体号/白名单不跨会话恢复——存档里只有变体号、没有交互图状态（菜单摊开与否），单独恢复变体号会造出"菜单没开但 touch_idle1 被重复 idle 豁免跳过"的自不一致死态；游戏里两者是配套恢复的，这里拿不到后者就干脆都从干净态起步
    for (const m of this.machines) {
      m.loadSaved(this.loadValue(String(m.id)))
      // 连点下标跨会话恢复（游戏 loadData 的 GetDragActionIndex or 1）
      const listIndex = this.loadValue(`${m.id}__listIndex`)
      if (listIndex != null) m.actionListIndex = listIndex
    }
  }

  /** 参数下标缓存（机器层写值用；模型里不存在的参数返回 -1，只记账不写） */
  paramIndex(pid) {
    if (!this._idx) this._idx = new Map()
    if (!this._idx.has(pid)) {
      this._idx.set(pid, this.model.internalModel.coreModel.getParameterIndex(pid))
    }
    return this._idx.get(pid)
  }

  /** 机器分区名（大小写不敏感）。两边命名风格不同：ship_l2d 的 draw_able_name 是驼峰（TouchDrag1），model3.json HitAreas 的 Name 是小写下划线形式（touch_drag1），hitTest 返回的是后者——比较前剔除下划线等分隔符，否则永不匹配、机器路由整体失效。 */
  machinesForZone(zoneName) {
    if (!zoneName || !this.machines.length) return []
    const key = String(zoneName).toLowerCase().replace(/[^a-z0-9]/g, '')
    return this.machines.filter(
      (m) => m.drawAbleName.toLowerCase().replace(/[^a-z0-9]/g, '') === key,
    )
  }

  /** 同名分区的注册最早一台（兼容旧查询点；指针路由已改用 machinesForZone） */
  machineByZone(zoneName) {
    return this.machinesForZone(zoneName)[0] ?? null
  }

  /** 分区的路由优先级键：该分区在注册名单里的最早位置（机器按 ship_l2d 条目序构建）。游戏 GetDragPart（C#）对全部射线命中取"DragParts 名单下标最大者胜"——名单 = assistantTouchParts 排最前 + 条目序的 draw_able_name，FindIndex 取首现位置，故这里同样取最早注册序作比较键。 */
  zoneOrder(zoneName) {
    const first = this.machinesForZone(zoneName)[0]
    return first ? this.machines.indexOf(first) : -1
  }

  /** 分区可交互状态（HUD 着色）：同名分区常挂多台机器（wuzang_3 的 TouchDrag2 挂充能 + 双联动 + 长按 4 台），任意一台可响应即算可交互；全部被挡时红、全部类型未实现时橙 */
  zoneInteractable(zoneName) {
    const ms = this.machinesForZone(zoneName)
    if (!ms.length) return null
    let blocked = false
    for (const m of ms) {
      let s = m.interactable()
      if (s === true) {
        // 机器自身可触发还不够：动作还得过白名单（游戏 checkEnablePlay 前置于播放）——不查名单的话提示层会对过不了名单的触发点报可交互
        if (!this.actionPassable(m)) s = false
      }
      if (s === true) return true
      if (s === false) blocked = true
    }
    return blocked ? false : null
  }

  /** 机器本次触发将播的动作能否过白名单；空触发机（circle/target）不播动作，白名单无关，恒可过。type 6 取当前下标的条目，随机数组任一项可过即可 */
  actionPassable(m) {
    const at = m.actionTrigger
    if (!at) return true
    let action = Array.isArray(at.action_list) && at.action_list.length
      ? at.action_list[Math.min(Math.max(m.actionListIndex, 1), at.action_list.length) - 1]?.action
      : at.action
    if (Array.isArray(action)) return action.some((a) => a && this.checkEnablePlay(a))
    return !action || this.checkEnablePlay(action)
  }

  /** 读模型参数实时值（游戏 EVENT_GET_PARAMETER：GetCubismParameter 缺失回 0）。机器参数每帧经 applyLayer 写入模型，读模型即读到机器叠加后的值 */
  readParameter(pid) {
    const idx = this.paramIndex(pid)
    if (idx < 0) return 0
    return this.model.internalModel.coreModel.getParameterValueByIndex(idx)
  }

  /** type 12 扩展门的参数值源（游戏 EVENT_GET_DRAG_PARAMETER CT:347-358）：按 parameterName 在机器里匹配，取该机 parameterValue（机器当前值），后注册者胜出，无匹配默认 0——不是模型实时值、不是 targetValue */
  readDragParameter(pid) {
    let v = 0
    for (const m of this.machines) {
      if (m.parameterName === pid) v = m.parameterValue
    }
    return v
  }

  // ---- 指针事件分发（L2dStage 调用；返回是否被机器消费）----

  /** 按下命中分区：startDrag 广播给该分区的**全部**机器（游戏 onPointDown 遍历 drags 匹配 drawAbleName，非只第一台）——wuzang_3 的 TouchDrag2 上充能、联动、长按三套机器共享分区，靠同时按压协同；各机器自己的 ignoreAction/已激活守卫在 machine.onDown 内 */
  onDown(zoneName, pos) {
    const ms = this.machinesForZone(zoneName)
    if (!ms.length) return false
    for (const m of ms) m.onDown(pos, this.isPlaying)
    return true
  }

  onMove(pos) {
    // 移动路由只按 _active（游戏 updateDrag DD:688+ 遍历按压中的机器）：machineAble 是播放闸不是移动闸——down 配置型/type4 按压期间原文不上锁，挪用锁当移动门会把它们的拖动整个掐掉
    for (const m of this.machines) if (m._active) m.onMove(pos)
  }

  /** @returns true 手势被机器消费（不再走 playHitMotion 旧路径） */
  onUp(zoneName, pos) {
    let consumed = false
    for (const m of this.machines) {
      if (m._active) {
        m.onUp(pos)
        consumed = true
      }
    }
    if (!consumed && this.machineByZone(zoneName)) return true
    return consumed
  }

  onCancel() {
    for (const m of this.machines) if (m._active) m.onCancel()
  }

  // ---- 动作播放路由（游戏 checkEnablePlay + playAction + applyActiveData）----

  /** 按压锁唯一写入口（游戏 setAbleWithFlag DD:1316-1324 的语义：幂等值守卫 + 变迁广播）。
   * 锁滞留 = 一切播放被 machineAble 拦死，触发链里只剩"被机器按压拦下"却没有来由——reason 留痕让最后一条"按压锁→开"直接点名是哪次按压把锁带走的。
   * 全部写入方必须走这里，禁止直改 machineAble。 */
  pressLock(reason, able) {
    if (this.machineAble === able) return
    this.debug?.(`按压锁→${able ? '开' : '关'}(${reason})`)
    this.setMachineAble(able)
  }

  /** 裸 setter：供测试 monkeypatch 拦截与 pressLock 落底，不留痕 */
  setMachineAble(able) {
    this.machineAble = able
  }

  /** 白名单/黑名单检查，对一切动作播放生效（游戏 checkEnablePlay）。
   * 游戏里 "idle" 在白名单检查之前恒放行（Lua slot13 首条：触发改 idle 变体的收尾分支后白名单是 48 项 touch_idle/clip 名，重播 idle 走名单会被整个拦死）。
   * 按压锁（ableFlag）在游戏里是用 setEnableActions(['none action apply']) 换白名单实现的，idle 同样越过它，故豁免放最前。 */
  checkEnablePlay(actionName) {
    if (actionName === 'idle') return true
    // type 12 扩展门（CT:176-188）：先于白/黑名单——任一 extend 机 ignore 命中即拦、enable 命中即直通。原文 ableFlag 以白名单实现，直通同样越过按压锁；真实配置（shengluyisi_5）只用 ignore 屏蔽，enable 直通撬锁属原文潜在形态
    for (const m of this.machines) {
      if (!m.extendActionFlag) continue
      const verdict = m.checkActionInExtend(actionName)
      if (verdict === 'block') return false
      if (verdict === 'pass') return true
    }
    if (this.machineAble) return false
    if (this.enablePlayActions.length && !this.enablePlayActions.includes(actionName)) return false
    if (this.ignorePlayActions.includes(actionName)) return false
    return true
  }

  /** 诊断钩子：舞台侧注入 debugHook 后，触发链关键步写 console（既有消费方）。
   * 同时落环形缓冲 tapLog（上限 12 条，带 [s] 时间戳），供 HUD 面板读触发链（拒按/点击判定/豁免/窗口作废/播放结果/名单写入），按最后一条判定卡在哪道门。 */
  debug(line) {
    ;(this.tapLog ??= []).push({ t: performance.now() / 1000, line })
    if (this.tapLog.length > 12) this.tapLog.shift()
    this.debugHook?.(line)
  }

  /** 联动广播（游戏 onListenerHandle → live2ddrag onListenerEvent）：全部机器无差别收到。
   * 有消费方的事件有三类：PLAY(1)（CT:288 播放成功后）、DRAG_CLICK(2)（type 2/9/11 点击应用后，载荷 draw_able_name=被点分区，见 machine.applyClickTrigger）、CHANGE_IDLE(3)（changeIdleIndex）。
   * DOWN(5)/XY_TRIGGER(6)/DRAG_TRIGGER(7) 在原文是死路径——apply 回调体带 if-slot0 守卫而回调实参恒 nil（CT:269/305），通知永远不出；ON_ACTION_PARAMETER 在 3759 条配置里零监听者，不发。 */
  notice(type, data) {
    for (const m of this.machines) m.onListenerEvent(type, data)
  }

  /** action='idle' 的变体选支（游戏 applyActiveData idle 段同款规则，live2d.lua CT:1166-1182）：数字直取（负数视为未配置）、数组按 repeat_flag 剔除当前变体后随机。返回 number | null */
  pickIdleVariant(activeData) {
    const idle = activeData.idle
    if (typeof idle === 'number') return idle >= 0 ? idle : null
    if (Array.isArray(idle) && idle.length) {
      const pool = activeData.repeat_flag ? idle : idle.filter((n) => n !== this.idleIndex)
      return pool.length ? pool[Math.floor(Math.random() * pool.length)] : null
    }
    return null
  }

  /** 机器触发 -> 播放动作。action 非空且真的播出去（存在 + 白名单放行 + 引擎接受）才应用 activeData；action 为空则直接应用（游戏"空触发"分支）。 */
  async onActionApply(machine, action, activeData) {
    const seq = (this._actionApplySeq = (this._actionApplySeq ?? 0) + 1)
    if (action) {
      // action='idle' 先切变体后播：游戏里 play("idle") 的 SetAction 与 applyActiveData 的 SetInteger("idle",n) 同帧落账（live2d.lua CT:286-291），Animator 下一帧才评估迁移——实际播出的就是 activeData 指向的新变体子状态，且游戏播放器（整数迁移）不存在"重播正在循环的同支 idle"这回事，恒成功
      // 移植端 playLuaAction 重播在循环的同支会被引擎 MotionState.reserve 以 "Motion is already playing" 拒绝（播放失败 → activeData 不入账）
      // 先落账变体再播，playLuaAction 按 idleClipFor(新变体) 解析出新 clip；游戏对 idle_focus=1 的空动作机同款先切后播先例（CT:280-284）
      // 选支只做一次并带给 applyActiveData——数组 idle 的两次随机不得各选各的；新旧变体解析出同一 clip 时预切无意义（引擎照样拒绝同支），维持原序
      let picked
      const prevIdleIndex = this.idleIndex
      if (
        action === 'idle' &&
        activeData?.idle != null &&
        this.model.internalModel.settings?.motions?.idle
      ) {
        const variant = this.pickIdleVariant(activeData)
        if (
          variant != null &&
          variant !== this.idleIndex &&
          this.idleClipFor(variant) !== this.idleClipFor(this.idleIndex)
        ) {
          picked = variant
          this.changeIdleIndex(variant)
        }
      }
      // playAction 返回引擎的真实播放结果（async）：拒播时 activeData 不入账，否则 idle 变体号/白名单会记到一次没播出去的动作上
      // 先切路径的变体号是唯一例外——游戏侧该路径无失败形态（见上），变体先行落账与播出强绑定
      const played = await this.playAction(action)
      if (seq !== this._actionApplySeq) return
      // debug 读数：触发链关键步，debugHook 接线见 l2d/mount.js
      this.debug?.(
        `${machine.parameterName} 触发 ${action}` +
          // type 10 的触发由 step 里归一化进度自动判定（DRAG_ANIMATION_PLAY），非点击路径
          (machine.actionTrigger?.type === 10 ? '[type10自动] ' : '') +
          ` 播放${played ? '成功' : '失败'}` +
          (picked != null ? `(idle变体→${picked}已先切)` : '') +
          (Array.isArray(activeData?.enable)
            ? `,名单→${activeData.enable.length}项`
            : ',名单不变'),
      )
      if (played) {
        // 游戏在 checkEnablePlay 通过后、applyActiveData 之前发 PLAY 通知（live2d.lua:288）：type 1 监听机在此改 target/换挡
        this.notice(1, { action })
        if (picked != null) this.applyActiveData(machine.id, activeData, true, null, picked)
        else this.applyActiveData(machine.id, activeData, true)
      } else if (picked != null) {
        this.changeIdleIndex(prevIdleIndex, false)
      }
    } else {
      this.applyActiveData(machine.id, activeData, true)
    }
  }

  /** 应用 activeData：白/黑名单 + idle 变体切换（游戏 applyActiveData）。
   * @param payloadIdle 事件负载里的 idle（联动层 EVENT_CHANGE_IDLE_INDEX 的负载值）：activeData.idle 缺省时回落到它（游戏 slot7 = activeData.idle or payload.idle）；idle_enable/idle_ignore 按这个变体号取对应名单
   * @param pickedIdle action='idle' 先切后播路径已选定的变体（onActionApply 挑好的那只）：数组 idle 不再重挑（两次随机会各选各的）、数字 idle 不再重复 changeIdleIndex（变体已落账，重复发 CHANGE_IDLE 通知是噪音）；仅在先切真正发生过时才传
   */
  applyActiveData(machineId, activeData, save, payloadIdle = null, pickedIdle) {
    if (!activeData) return
    // Lua 空表经 bake 序列化成 {} 而非 []：enable/ignore 是序列名单，空表 = 清空白/黑名单，游戏 setEnableActions({}) 照常落账——只认 isArray 会把收尾变体（touch_idle3/5/7/9 的 enable={}）的清空动作整个吞掉，白名单永久滞留在 touch_idle 链的 48 项上
    const asList = (v) =>
      Array.isArray(v) ? v : v && typeof v === 'object' ? Object.values(v) : null
    // 目标变体号（原始值）：idle_enable/idle_ignore 的按变体匹配用它——数组 idle（随机挑选）在游戏里跟数字变体号永远不相等，等价于不生效，原样保留这个语义
    const rawIdle = activeData.idle ?? payloadIdle
    let idle = rawIdle
    const enable = asList(activeData.enable)
    if (enable) {
      this.enablePlayActions = enable
      // 落账机器追踪（HUD 读数）：白名单与 idle 由同一台机的 activeData 写入，HUD 直接点名最近写入方
      this.activeOwner = machineId
    } else if (Array.isArray(activeData.idle_enable)) {
      // 按变体号取白名单（游戏 idle_enable 分支）：[[变体号,名单],...] 中匹配目标变体的那条生效；enable 在场时本分支整个不走（游戏 if/elseif）
      for (const [variant, list] of activeData.idle_enable) {
        if (variant === rawIdle) {
          this.enablePlayActions = asList(list) ?? []
          this.activeOwner = machineId
        }
      }
    }
    const ignore = asList(activeData.ignore)
    if (ignore) this.ignorePlayActions = ignore
    else if (Array.isArray(activeData.idle_ignore)) {
      for (const [variant, list] of activeData.idle_ignore) {
        if (variant === rawIdle) this.ignorePlayActions = asList(list) ?? []
      }
    }
    if (Array.isArray(idle) && idle.length) {
      // 数组 idle：随机挑一个；不开 repeat_flag 时剔除当前值（游戏 applyActiveData）。先切路径已选定 pickedIdle 时不重挑
      if (pickedIdle !== undefined) idle = pickedIdle
      else {
        const pool = activeData.repeat_flag ? idle : idle.filter((n) => n !== this.idleIndex)
        idle = pool.length ? pool[Math.floor(Math.random() * pool.length)] : null
      }
    } else if (pickedIdle !== undefined) {
      // 数字 idle 已在播放前落账（先切后播），重复 changeIdleIndex 只会重发 CHANGE_IDLE 通知
      idle = null
    }
    if (idle != null && typeof idle === 'number') {
      // 无 idleIndex 相等守卫：原文 CT:1159 的守卫比较的是恒 nil 的 indexIndex（反编译笔误），条件恒真——同值也走 changeIdleIndex（同值时广播照发、机器不复位，见 changeIdleIndex）
      this.changeIdleIndex(idle, save)
      if (save) this.saveValue('__action', machineId)
    }
  }

  changeIdleIndex(n, save = true) {
    const changed = this.idleIndex !== n
    this.idleIndex = n
    // 变体切换广播给机器：revert_idle_index 名单内的机器整体复位（游戏 updateStateData 的 revertIdleIndex 分支）。复位整体在 `l2dIdleIndex ~= idleIndex` 守卫内（DD:1355）——同值广播不复位
    if (changed) for (const m of this.machines) m.onIdleChanged(n)
    // CHANGE_IDLE 通知（游戏 changeIdleIndex 的 onListenerHandle）无条件发（CT:1206-1224，同值也发，idle_change 标志监听机不消费）：type 3 监听机同值也按变体号改 target
    this.notice(3, { idle: n })
    if (save) {
      this.saveValue('__idle', n)
      if (n === 0) this.saveValue('__action', 0)
    }
  }

  /** idle 变体号 -> 组内 clip 名（bake 产物 idle_index 表；未收录按基础 idle） */
  idleClipFor(index) {
    return this.idleIndexMap[index] ?? this.idleIndexMap[0] ?? 'idle'
  }

  // ---- 播放状态回报（L2dStage 挂到 motionManager 事件上）----

  /** @param clipName 起播的 clip 名
   * @param idle 是否 idle 组（idle 是循环氛围动作，库内循环动作永不 isFinished、不产生 motionFinish，不能占用"反应动作播放中"状态——否则 isPlaying 永久滞留 true，点击触发恒被拦）
   */
  animClockSeconds() {
    return (Number.isFinite(this.model?.elapsedTime) ? this.model.elapsedTime : performance.now()) / 1000
  }

  shouldIgnoreGaze() {
    return this.machines.some(
      (m) =>
        m.ignoreReact &&
        (m._active || m.parameterValue !== m.parameterTargetValue || (m.parameterToStart != null && m.parameterToStart > 0)),
    )
  }

  noteMotionStart(clipName, idle = false) {
    // 被顶掉的旧反应动作不会再发 motionFinish（库只在动作队列排空且 playing 仍真时发一次 finish，FORCE 起播杀掉旧队列条目是无声的）：新动作起播即宣告旧反应终局，先清滞留的播放中
    // 否则长按姿势播放中松手、收尾切 idle 的场合 isPlaying 永久滞留真值，全机 ignore_action 拒按 + 触发处理器 l2dIsPlaying 早退，交互整体锁死
    this.isPlaying = false
    this.playActionName = ''
    this.playingClip = clipName
    this.playStartAt = this.animClockSeconds()
    // 最近一次起播是否 idle 组：noteMotionFinish 判定"反应动作播完"用（库的 motionFinish 事件不带 group 参数，只能在这里记）
    this._lastStartIdle = idle
    if (!idle) {
      this.isPlaying = true
      this.playActionName = clipName
    }
    // 动作起播后机器进短冷却（游戏 onListenerTrigger ON_ACTION_PLAY，DD:211）：游戏是无条件覆写 nextTriggerTime = min(limitTime, 0.2)，且广播源 CT:288 对一切播出成功生效——含 idle（挂载起播、FinishAction 尾部 changeActionIdle 收尾重播、变体切换重播）
    // 触发时先设的 limitTime（默认 4s）冷却会被真正播出的动作塌缩回 0.2s，只在"触发被重复 idle 豁免/播放失败"等不产出 ON_ACTION_PLAY 的场合才足额生效
    // pixi 的 motionStart 只在动作启动时发、循环不重发
    for (const m of this.machines) {
      m.nextTriggerTime = Math.min(m.limitTime, 0.2)
    }
  }

  noteMotionFinish() {
    const wasPlaying = this.isPlaying
    const name = this.playActionName
    const idle = this._lastStartIdle
    this.isPlaying = false
    this.playActionName = ''
    this.playingClip = ''
    // 游戏 FinishAction 处理器（live2d.lua:666）尾部的 changeActionIdle：反应动作播完**显式** force 重播 "idle"——游戏没有"引擎随机回落"这回事，Unity Animator 由 "idle" 整数参数原子地选变体子状态；这里等价于 playLuaAction('idle')（组名路由会按 idleClipFor(idleIndex) 解析变体下标）
    // 引擎的 startRandomMotion 回落补丁只作兜底，变体选支以这条游戏本体的显式路径为准
    if (wasPlaying && name && !idle) this.playAction?.('idle')
  }

  // ---- 每帧驱动与参数图层 ----

  step(dt) {
    const manager = this.model?.internalModel?.motionManager
    if (
      this.isPlaying &&
      manager &&
      typeof manager.playing === 'boolean' &&
      !manager.playing &&
      manager.state?.reservedGroup === undefined
    ) {
      this.noteMotionFinish()
    }
    const now = performance.now() / 1000
    for (const m of this.machines) m.step(dt, now, this.isPlaying, this.playActionName)
    if (this.machineAble && !this.machines.some((m) => m._active || m.clickTriggerTime != null)) {
      this.pressLock('无按压自愈解锁', false)
    }
  }

  /** 机器参数图层（游戏 AddParameterValue/ChangeParameterData 的叠加源）：mode 1=Override 直接写机器值、2=Additive 叠加、3=Multiply 相乘；relation 联动参数随后写入（游戏对 enable 的 relation 逐帧 ChangeParameterData，mode 缺省回落机器 mode）。
   * 引擎的 save/loadParameters 会把本层写入滞留到下一帧（见 Cubism4InternalModel.update：save 在 afterMotionUpdate 之后、load 在帧尾），动作曲线没覆盖的 additive/multiply 参数会逐帧累积——游戏端是"每帧先还原参数再叠加"，这里对齐成两阶段：beforeMotionUpdate 先撤掉上帧叠加还原底值，afterMotionUpdate 取（动作求值后的）干净底重新叠加。
   * model3 里没有的参数不入层（游戏 GetCubismParameter nil 时同样不落）。 */
  layerEntries() {
    if (!this._layer) {
      this._layer = []
      for (const m of this.machines) {
        if (m.hasParam() && m.writesParam()) {
          this._layer.push({ idx: this.paramIndex(m.parameterName), m, r: null, base: 0, additive: m.mode !== 1, inited: false })
        }
        for (const r of m.relations) {
          const idx = this.paramIndex(r.name)
          if (idx >= 0) {
            const mode = r.mode ?? m.mode
            this._layer.push({ idx, m, r, base: 0, additive: mode !== 1, inited: false })
          }
        }
      }
    }
    return this._layer
  }

  /** 叠加层阶段一（挂 beforeMotionUpdate）：撤掉上帧叠加，还原动作求值的底 */
  restoreLayer(core) {
    if (!this._layerBase?.size) return
    for (const [idx, base] of this._layerBase) {
      core.setParameterValueByIndex(idx, base)
    }
    this._layerBase.clear()
  }

  /** 叠加层阶段二（挂 afterMotionUpdate）：取干净底重新叠加；同参数多入口按最新写入者/relation 优先收口，防止同机叠加倍增或未触达兄弟机回写覆盖 */
  applyLayer(core) {
    const winners = new Map()
    for (const e of this.layerEntries()) {
      if (e.r && !e.r.enable) continue
      const prev = winners.get(e.idx)
      if (!prev) {
        winners.set(e.idx, e)
        continue
      }
      // 同机内的 relation（如 baifeng_2 的 type 101）优先于本机主条目；跨机按最新交互 _writeSeq（同序后来者）胜出
      if (prev.m === e.m && prev.r === null && e.r !== null) {
        winners.set(e.idx, e)
      } else if (!(prev.m === e.m && prev.r !== null && e.r === null) && e.m._writeSeq >= prev.m._writeSeq) {
        winners.set(e.idx, e)
      }
    }
    this._layerBase ??= new Map()
    this._layerBase.clear()
    for (const e of winners.values()) {
      const v = e.r ? e.r.value : e.m.parameterValue
      const cur = core.getParameterValueByIndex(e.idx)
      const mode = e.r ? (e.r.mode ?? e.m.mode) : e.m.mode
      let out
      if (mode === 2) out = cur + v
      else if (mode === 3) out = cur * v
      else out = v
      core.setParameterValueByIndex(e.idx, out)
      if (e.additive) this._layerBase.set(e.idx, cur)
    }
  }

  // ---- 持久化（localStorage 模拟 PlayerPrefs）----

  saveValue(key, value) {
    try {
      localStorage.setItem(`l2d_${this.skinId}_${key}`, JSON.stringify(value))
    } catch { /* 隐私模式等场景写入失败可忽略 */ }
  }

  loadValue(key) {
    try {
      const raw = localStorage.getItem(`l2d_${this.skinId}_${key}`)
      return raw == null ? null : JSON.parse(raw)
    } catch {
      return null
    }
  }

  /** 全量复位（游戏 ClearLive2dSave）：清存档、机器回 startValue、idle 归零、白名单清空 */
  resetAll() {
    this._actionApplySeq = (this._actionApplySeq ?? 0) + 1
    for (const m of this.machines) {
      this.saveValue(String(m.id), null)
      this.saveValue(`${m.id}__listIndex`, null)
    }
    this.saveValue('__idle', 0)
    this.saveValue('__action', 0)
    for (const m of this.machines) m.reset()
    this._writeCounter = 0
    this._layerBase?.clear()
    // 按压锁一并清掉：machineAble 置真后若没走到任何清假路径（如按压中复位），checkEnablePlay 恒假会连"重置交互"自己的重播一起拦死
    this.pressLock('重置交互', false)
    this.idleIndex = 0
    this.isPlaying = false
    this.playActionName = ''
    this._lastStartIdle = false
    this.enablePlayActions = []
    this.ignorePlayActions = []
    this.activeOwner = 0
  }

  /** type 11 判定门读数：同分区同参数的多台机器归并为一道门，区间段按 num 排列并附目标动作；判定读的是模型实时值（applyClickTrigger 同源），不是机器记账值 */
  gateInfo() {
    const gates = []
    for (const m of this.machines) {
      const at = m.actionTrigger
      if (at?.type !== 11) continue
      const param = at.parameter ?? m.parameterName
      let gate = gates.find((g) => g.zone === m.drawAbleName && g.param === param)
      if (!gate) {
        gate = { zone: m.drawAbleName, param, value: null, lo: Infinity, hi: -Infinity, bands: [] }
        gates.push(gate)
      }
      const item = Array.isArray(at.action_list)
        ? at.action_list[Math.min(Math.max(m.actionListIndex, 1), at.action_list.length) - 1]
        : null
      const num = at.num ?? item?.num
      if (!num) continue
      gate.lo = Math.min(gate.lo, num[0])
      gate.hi = Math.max(gate.hi, num[1])
      gate.bands.push({ lo: num[0], hi: num[1], action: at.action ?? item?.action ?? '' })
    }
    for (const g of gates) {
      g.bands.sort((a, b) => a.lo - b.lo)
      g.value = this.readParameter(g.param)
    }
    return gates
  }

  /** HUD 读数：idle 变体号、白名单规模、按住中的机器、各机器参数实时值、relation 联动参数实时值。返回结构化数据（键值对组），展示层负责排版 */
  hudInfo() {
    const active = this.machines.find((m) => m._active)
    const machines = this.machines
      .filter((m) => m.parameterName) // mode 2 联动机本机参数为空，走"联动"行
      .map((m) => [m.parameterName, Number(m.parameterValue.toFixed(2))])
    const relations = []
    for (const m of this.machines) {
      for (const r of m.relations) {
        if (!relations.some(([name]) => name === r.name)) {
          relations.push([r.name, Number(r.value.toFixed(2))])
        }
      }
    }
    return {
      idle: this.idleIndex,
      whitelist: this.enablePlayActions.length,
      // 名单里的 touch_idle 子集（紧凑记法 t17+t19）：唯一识别落账机器——#16 的名单是 17+19，#19 收尾后是 2+4，收尾机空名单显示 空
      wlIdle: this.enablePlayActions
        .filter((c) => /^touch_idle/.test(c))
        .map((c) => c.slice('touch_idle'.length))
        .join('+'),
      // 最近一次写入白名单的机器 key 尾号（0 = 尚无落账）
      actor: this.activeOwner ?? 0,
      able: this.machineAble,
      // 反应动作播放中标记：ignore_action 机器在播放中拒按、点击判定同样放行不了，isPlaying 若在动作结束后仍滞留真值即锁死
      playing: this.isPlaying,
      playName: this.playActionName,
      active: active ? active.drawAbleName : null,
      machines,
      relations,
      gates: this.gateInfo(),
      // 触发链最近读数（副本：ticker 每帧调 hudInfo，避免展示层持同引用）
      tap: (this.tapLog ?? []).slice(-6),
    }
  }
}

// interaction/runtime.js
/** 交互状态机运行时（InteractionRuntime）：把 interaction.json 实现成显式有向图——节点 = 状态参数的值向量，动作 = 边。协议背景与字段语义见同目录 index.js 头注释。 */

/** 加载与模型同目录的交互状态机数据；缺失（旧产物/无交互的模型）返回 null */
async function loadInteraction(modelUrl) {
  return fetch(modelUrl.replace(/model3\.json$/, 'interaction.json'))
    .then((r) => (r.ok ? r.json() : null))
    .catch(() => null)
}

/** 平滑复位窗口缺省值（秒）：mount.js 在 motionStart 时按起播 clip 查 fades.json 的转场时长传入（与新动作的渐入窗口严格同源同值）；这里只是 fades 表缺失/未命中时的兜底，与 motionPatches.js 的 config 渐变兜底同值 */
const RESET_FADE = 0.3

class InteractionRuntime {
  /**
   * @param model pixi-live2d-display 的 Live2DModel
   * @param interaction loadInteraction 的结果，null 时运行时全旁路：
   *                    参数全量复位、点击不做门控（等价旧行为）
   */
  constructor(model, interaction) {
    this.model = model
    this.interaction = interaction
    const clips = interaction?.clips ?? {}
    // 状态机参数：有动作以非默认值继承（起播边界非 0）——复位时必须跳过，否则"菜单摊开"等跨动作状态会在下一支动作开始瞬间被抹掉
    // 聚合按参数计：flatMap 横跨全部动作，某支动作里 [0,1]（起 0 收 1）的条目滤掉没关系，另一支动作 [1,0]（起播=1）的条目就是未复位的直接证据；纯 end-only（所有条目起播都是 0，如 sdrtx）才是复位管理的瞬态参数
    this.statePids = new Set(
      Object.values(clips)
        .flatMap((c) => Object.entries(c.state ?? {}))
        .filter(([, [start]]) => start !== 0)
        .map(([pid]) => pid),
    )
    // 连续摆位参数（carry）：菜单摊开时的场景位移（All_X）等——同样跨动作持续、同样不许被复位抹掉，但取值连续、只做保留不做门控（起播值=1 的前置约束只对开关参数成立，姿态参数凑巧取 1 不构成状态前置）
    this.carryPids = new Set(
      Object.values(clips).flatMap((c) => Object.keys(c.carry ?? {})),
    )
    // 复位豁免全集 = 开关 + 连续摆位
    this.preservePids = new Set([...this.statePids, ...this.carryPids])
    const core = model.internalModel.coreModel
    this.preserveIdx = new Set(
      [...this.preservePids]
        .map((pid) => core.getParameterIndex(pid))
        .filter((i) => i >= 0 && i < core.getParameterCount()),
    )
    this._initPartOpacities = model.internalModel._initPartOpacities
      ?? (typeof core.getPartCount === 'function'
        ? Float32Array.from({ length: core.getPartCount() }, (_, i) => core.getPartOpacityByIndex(i))
        : null)

    // ---- 有向图节点跟踪 ----
    // 节点 = preservePids 的值向量，初值取 moc 默认（模型加载即干净默认姿态）
    // pending 是"已起播但转移未落实"的 clip：motionFinish 结算它；被下一支动作顶掉时由 trackMotionStart 先行结算（结束值为绝对值，幂等）
    this.eps = 0.05
    this.node = new Map(
      [...this.preservePids].map((pid) => [pid, this.paramDefault(pid)]),
    )
    // 门控前置集：起播值=1 且该值可产出、且 moc 默认就能满足的开关（某动作从非 1 起播走到结束值=1，或 moc 默认即 1）；起播值 0/-1 是 t0 硬设（消隐/复位/表情预设），不构成前置
    // 「从非 1 起播」排除自要求自供给的死锁：若一个分支以自身才是唯一 end=1 产出者的参数起播，算可产出会让该分支从 t0 起永久不可达；不可产出且默认非 1 的前置同样豁免，待提取补全后再收紧
    // 前置还必须从 moc 默认即满足：游戏干净态的白名单为空、命中反应全放行，默认值给不出的"=1 起播"是动作曲线自己驱动的姿态值而非前置——曲线起播即把它带到位，循环 idle 的回收段再把结束值吸收回去；按前置处理会把摸头/普通触摸/特殊触摸这类基础反应从干净态起永久拦死
    this.gatedPids = new Set(
      Object.values(clips)
        .flatMap((c) => Object.entries(c.state ?? {}))
        .filter(([, [start, end]]) => end === 1 && start !== 1)
        .map(([pid]) => pid),
    )
    for (const pid of this.statePids) {
      if (this.paramDefault(pid) === 1) this.gatedPids.add(pid)
    }
    for (const pid of [...this.gatedPids]) {
      if (this.paramDefault(pid) !== 1) this.gatedPids.delete(pid)
    }
    this.pending = null
    this.lastFinishMode = null
    // 挂起的动作是否 idle 组:等待态判定用(见 canPlay)。idle 循环算等待态,其他动作播放中不算
    this.idleGroup = model.internalModel.motionManager?.groups?.idle ?? 'idle'
    this.pendingIdle = false
    // 白名单钩子：拖拽参数机编排器（L2dStage 挂载后注入）——游戏 Lua 层的 checkEnablePlay 对一切动作播放生效（enable/ignore 名单存 clip 名），这里前置到 canPlay，供命中路径与 playHitMotion 的组内选支共用
    this.checkEnable = null
    if (interaction) {
      const manager = model.internalModel.motionManager
      manager.on('motionStart', (group, index) => this.trackMotionStart(group, index))
      manager.on('motionFinish', () => this.trackMotionFinish())
    }
  }

  /** moc 默认值（按参数 id；模型里不存在的参数没有默认值，按 0 处理，与 paramValue 的虚拟下标行为一致） */
  paramDefault(pid) {
    const core = this.model.internalModel.coreModel
    const index = core.getParameterIndex(pid)
    return index >= 0 && index < core.getParameterCount()
      ? core.getParameterDefaultValue(index)
      : 0
  }

  /** 当前参数值（按参数 id；模型里不存在的参数经核心映射为虚拟下标，值为 0） */
  paramValue(pid) {
    return this.model.internalModel.coreModel.getParameterValueById(pid)
  }

  /** motion3 文件路径 -> clip 名（settings 的动作定义按组/下标给出） */
  clipOf(group, index) {
    const def = this.model.internalModel.settings?.motions?.[group]?.[index]
    return (def?.File ?? '').split('/').pop()?.replace(/\.motion3\.json$/, '') || null
  }

  /** 起播：先结算被顶掉的挂起动作，再挂起新动作。idle 变体是循环动作、永不 motionFinish，其开关状态（微笑眼等 idle 姿态预设）在起播瞬间即生效并持续整个循环——立即落账进节点，否则变体循环期间节点缺这份状态，依赖它的分支（如 touch_idle14 要求 ParamEyeLSmile=1）会被门控与 HUD 误判成不可达（游戏里参数由曲线实时驱动，起播即为此值） */
  trackMotionStart(group, index) {
    if (this.pending) this.applyEnd(this.pending)
    this.lastFinishMode = null
    this.pending = this.clipOf(group, index)
    this.pendingIdle = group === this.idleGroup
    if (this.pendingIdle && this.pending) this.applyEnd(this.pending)
  }

  /** 播完：落实挂起动作的转移（游戏 OnFinishAnim 的上报时机） */
  trackMotionFinish() {
    const events = this.interaction?.clips?.[this.pending]?.events ?? []
    const finish = events.filter((event) => event.function === 'OnFinishAnim').at(-1)
    this.lastFinishMode = Number.isFinite(finish?.int) ? finish.int : null
    this.applyEnd(this.pending)
    this.pending = null
    this.pendingIdle = false
  }

  /** 若底层运动管理器已停止播放且无保留动作，但非 idle 挂起状态仍滞留（如异常中断/未收到 motionFinish），自动清账解锁 */
  syncPlayingState() {
    if (this.pending === null || this.pendingIdle) return
    const manager = this.model?.internalModel?.motionManager
    if (manager && !manager.playing && manager.state?.reservedGroup === undefined) {
      this.trackMotionFinish()
    }
  }

  /** 把 clip 的结束值写进节点——有向图中沿这条边走一步。开关参数只写节点域内（statePids）的：end-only 参数（起播恒 0，如 sdrtx）由 resetParameters 的常规复位管理，写入节点会让它永久残留；连续摆位参数（carryPids）同样按结束值落账——收尾分支带回 0 的也写，节点随之清零 */
  applyEnd(clipName) {
    if (!clipName) return
    // 竞态序号：表外补全异步落账，只允许最后一次 applyEnd 的补全生效
    const seq = (this._applyEndSeq = (this._applyEndSeq ?? 0) + 1)
    const clip = this.interaction?.clips?.[clipName]
    const state = clip?.state ?? {}
    const carry = clip?.carry ?? {}
    for (const [pid, [, end]] of Object.entries(state)) {
      if (this.statePids.has(pid)) this.node.set(pid, end)
    }
    for (const [pid, [, end]] of Object.entries(carry)) {
      if (this.carryPids.has(pid)) this.node.set(pid, end)
    }
    this._syncBoundary(clipName, state, carry, seq)
  }

  /** 表外补全：节点跟随本支动作**实际驱动**的状态/摆位参数。state/carry 表剔除了首末均为 0 的开关（extract.py clip_boundary_state），但那正是有向图的回零边——基础 idle 曲线恒 0 而无表项时，节点学不到"已归零"，起播缓动会按滞留的旧节点值把开关再次摆出；对表里没记的参数按 motion3 真实末值补账，边界数据与提取同源（同一份 motion3 文件），无需重新提取 */
  _syncBoundary(clipName, state, carry, seq) {
    const apply = (boundary) => {
      if (!boundary || seq !== this._applyEndSeq) return
      for (const [pid, value] of boundary) {
        if (!(this.statePids.has(pid) || this.carryPids.has(pid))) continue
        // 只跳过 applyEnd 真正落账的表项：state 表项须 pid 在 statePids 内才会被写入（首值 0 的条目被构造过滤掉，applyEnd 不会写），此类参数若同属 carryPids，表项挡不住补账——wuzang_3 正反面切换（Param58/59/60）落在 carryPids，正面 idle 的 state 表项是 [0,0]，若照表项跳过则节点永远学不到回正面，摸头/摸身的起播缓动会把节点残值 30 再度摆出
        if ((pid in state && this.statePids.has(pid)) || pid in carry) continue
        this.node.set(pid, value)
      }
    }
    const cached = this._boundaryMap?.get(clipName)
    if (cached) {
      apply(cached)
      return
    }
    this.loadMotionBoundary(clipName).then(apply)
  }

  /** 单次拉取并解析 clip 的 motion3 元数据（末值边界 + Parameter/PartOpacity 驱动集），避免重复请求同一文件 */
  _loadMotionMeta(clip) {
    this._metaPromises ??= new Map()
    let p = this._metaPromises.get(clip)
    if (!p) {
      const file = this._clipFiles?.get(clip)
      if (!file || this._motionBase == null) return Promise.resolve(null)
      p = fetch(`${this._motionBase}${file}`)
        .then((r) => (r.ok ? r.json() : null))
        .then((m) => {
          if (!m) return null
          const boundary = new Map()
          const drivenParams = new Set()
          const drivenParts = new Set()
          for (const c of m.Curves ?? []) {
            if (c.Target === 'Parameter') {
              drivenParams.add(c.Id)
              const segs = c.Segments
              if (segs?.length >= 2) boundary.set(c.Id, segs[segs.length - 1])
            } else if (c.Target === 'PartOpacity') {
              drivenParts.add(c.Id)
            }
          }
          this._boundaryMap ??= new Map()
          this._boundaryMap.set(clip, boundary)
          this._drivenSet ??= new Map()
          this._drivenSet.set(clip, drivenParams)
          this._drivenPartsSet ??= new Map()
          this._drivenPartsSet.set(clip, drivenParts)
          return { boundary, drivenParams, drivenParts }
        })
        .catch(() => null)
      this._metaPromises.set(clip, p)
    }
    return p
  }

  /** clip 的参数边界（pid -> 末值）：motion3 曲线段布局 [t0,v0, type, ...]，末元素即曲线终值。挂载时 attachMotions 预热全部 clip，运行期全走 _boundaryMap 同步缓存 */
  loadMotionBoundary(clip) {
    this._boundaries ??= new Map()
    let p = this._boundaries.get(clip)
    if (!p) {
      p = this._loadMotionMeta(clip).then((meta) => meta?.boundary ?? null)
      this._boundaries.set(clip, p)
    }
    return p
  }

  /** clip 驱动的参数 id 集（motion3 全部 Parameter 曲线 Id）：起播缓动的豁免表 */
  loadMotionDriven(clip) {
    this._driven ??= new Map()
    let p = this._driven.get(clip)
    if (!p) {
      p = this._loadMotionMeta(clip).then((meta) => meta?.drivenParams ?? null)
      this._driven.set(clip, p)
    }
    return p
  }

  /** clip 驱动参数的下标集（同步读解析缓存；未预热返回 null，调用方按无豁免处理） */
  drivenIdxOf(clip) {
    const set = clip ? this._drivenSet?.get(clip) : null
    if (!set) return null
    const core = this.model.internalModel.coreModel
    const out = new Set()
    for (const pid of set) {
      const idx = core.getParameterIndex(pid)
      if (idx >= 0) out.add(idx)
    }
    return out
  }

  /** clip 驱动的部件下标集（PartOpacity 豁免表；未预热返回 null） */
  drivenPartIdxOf(clip) {
    const set = clip ? this._drivenPartsSet?.get(clip) : null
    if (!set) return null
    const core = this.model.internalModel.coreModel
    if (typeof core.getPartIndex !== 'function' || typeof core.getPartCount !== 'function') return null
    const count = core.getPartCount()
    const out = new Set()
    for (const pid of set) {
      const idx = core.getPartIndex(pid)
      if (idx >= 0 && idx < count) out.add(idx)
    }
    return out
  }

  /** 注入动作文件源（mount.js 在 runtime 创建后调）：记录 model3 同目录基址与 clip -> File 映射，并预热全部 clip 的边界与驱动集缓存 */
  attachMotions(modelUrl) {
    this._motionBase = modelUrl.replace(/[^/]*$/, '')
    this._clipFiles = new Map()
    const motions = this.model.internalModel.settings?.motions ?? {}
    for (const defs of Object.values(motions)) {
      for (const d of defs ?? []) {
        const clip = (d.File ?? '').split('/').pop()?.replace(/\.motion3\.json$/, '')
        if (clip) this._clipFiles.set(clip, d.File)
      }
    }
    return Promise.all([...this._clipFiles.keys()].map((clip) => this._loadMotionMeta(clip)))
  }

  /** 节点复位到干净默认态（"重置交互状态"用）：清挂起转移，状态参数全部回 moc 默认；配合拖拽参数机编排器的 resetAll 一起调 */
  resetState() {
    this.node = new Map(
      [...this.preservePids].map((pid) => [pid, this.paramDefault(pid)]),
    )
    this.pending = null
    this.pendingIdle = false
    this.lastFinishMode = null
  }

  /** 中性节点：全部开关状态参数都贴着 moc 默认值（无任何跨动作残留）。只查开关参数：连续摆位（姿态/位移）几乎总被某支动作残留，参与判定会让"分支挂起"永不解除、idle 永不回落 */
  isNeutral() {
    for (const pid of this.statePids) {
      const value = this.node.get(pid) ?? 0
      if (Math.abs(value - this.paramDefault(pid)) > this.eps) return false
    }
    return true
  }

  /**
   * 从网格级命中结果里挑第一个可用分区。入参来自 meshHitTest（已按渲染序排好、视觉最上层在前），本方法只做手势区分（与游戏一致）：一次 raycast 会同时命中 idle/head/body 与 drag 两族分区，控制器按手势挑族——点击取非 drag 分区，拖拽只取 drag 分区。
   * 不做透明度过滤：游戏 GetTouchPart/GetDragPart 与 CubismRaycaster 都是纯几何射线，隐藏但在位的判定网格照样响应（baifeng_2 idle17 隐藏标记实机可拖，见 gestures.js machineZonesAt 注释）。
   *
   * @param {string[]} names 命中的分区名（meshHitTest 的返回）
   * @param {'tap'|'drag'} gesture
   */
  firstVisibleHit(names, gesture = 'tap') {
    const areas = this.model.internalModel.hitAreas ?? {}
    const wantDrag = gesture === 'drag'
    for (const name of names) {
      const index = areas[name]?.index
      if (index === undefined) continue
      if (name.startsWith('touch_drag') !== wantDrag) continue
      return name
    }
    return ''
  }

  /**
   * 点击门控：与跟踪节点比对而非实时参数（实时值受逐帧曲线与眨眼/呼吸扰动）。前置只取起播值=1、可产出且 moc 默认即满足的开关（见构造函数 gatedPids）——起播值=1 意味着动作依赖该图层/道具已摊开/已持有，不符则不可触发（如道具被收起时其分支不可达）；默认值给不出的"=1 起播"不构成前置（动作曲线自己驱动该参数，游戏干净态全部基础反应放行；菜单分支这类默认态不可达的门控由参数机层负责）。未收录/无开关参数的反应动作（touch_drag 系等，extract.py 只落盘有事件或边界数据的 clip）在游戏里由控制器状态而非参数门控。
   * 手势只在等待态被处理（动作播放中途控制器不响应手势，见下方实现）：idle 循环算等待态（pendingIdle），反应动作播完由编排器显式回落 idle、等待态即恢复；菜单摊开后的拖拽分支在 pending 清空后照常可达。
   */
  canPlay(clipName) {
    if (this.checkEnable && !this.checkEnable(clipName)) return false
    if (!this.interaction) return true
    // 手势只在等待态被处理：反应动作播出期间一切命中触发不放行（游戏内 touch_head 播完前点 touch_body/head 一律无响应，仅"重置交互"入口豁免——resetInteraction 直写路径不过这里）
    // 该检查须对有/无 state 条目的 clip 一致生效，不能只写在无 state 分支——否则有 state 的动作可被中途顶掉；菜单摊开后的拖拽不受影响——touch_idle1 播完 pending 即清空，拖拽分支（机器路径为主）照常响应
    if (!(this.pending === null || this.pendingIdle)) return false
    const state = this.interaction.clips?.[clipName]?.state
    if (!state || !Object.keys(state).length) return true
    for (const [pid, [start]] of Object.entries(state)) {
      if (start !== 1 || !this.gatedPids.has(pid)) continue
      if (Math.abs((this.node.get(pid) ?? 0) - 1) > this.eps) return false
    }
    return true
  }

  /**
   * 平滑复位登记（motionStart 触发）：目的与 resetParameters 相同——非状态参数回 moc3 默认、状态机参数对齐到跟踪节点，防止上一支动作遗留的图层/道具开关（如 ParamCrusLLayer2、heiping）污染后续动作。
   * 落笔方式为登记一个与动作渐变同窗口的缓动复位，由 applySmoothReset 每帧落笔——未驱动参数缓动到默认/节点值，两头都无跳变；硬写会毁掉交叉渐变的混合起点。resetParameters（硬写）保留给挂载入口——模型未揭幕时硬写无示人瞬跳。
   * 新动作（clip）曲线驱动的参数整段豁免：引擎渐入以参数缓冲当前值为混合基线逐帧混入曲线（起播时旧动作已被终写），复位在这些参数上不落笔，混合基线即上一支动作的实际末态——与游戏动作间不复位参数的语义一致；缓存未预热时无豁免表、全量复位。
   *
   * @param {number} [durationSec] 缓动窗口（秒）：mount.js 按起播 clip 从 fades.json 查传入，与新动作渐入严格同窗；0 秒转场（login/home/change_* 硬切）同帧瞬跳落定，等价硬写
   * @param {string|null} [clip] 新起播动作的 clip 名，驱动参数豁免表由此解析
   */
  beginSmoothReset(durationSec = RESET_FADE, clip = null) {
    const core = this.model.internalModel.coreModel
    const exempt = this.drivenIdxOf(clip)
    const entries = []
    const count = core.getParameterCount()
    for (let i = 0; i < count; i++) {
      if (this.preserveIdx.has(i) || exempt?.has(i)) continue
      const from = core.getParameterValueByIndex(i)
      const target = core.getParameterDefaultValue(i)
      if (from !== target) entries.push({ idx: i, from, target })
    }
    // 状态机/摆位参数：实时值偏离节点（打断残留，如菜单摊到一半）时缓动对齐到协议态；新动作驱动的参数同豁免
    for (const [pid, value] of this.node) {
      const idx = core.getParameterIndex(pid)
      if (idx < 0 || idx >= core.getParameterCount() || exempt?.has(idx)) continue
      const from = core.getParameterValueByIndex(idx)
      if (from !== value) entries.push({ idx, from, target: value })
    }
    const partEntries = []
    if (this._initPartOpacities && typeof core.getPartCount === 'function') {
      const exemptParts = this.drivenPartIdxOf(clip)
      const partCount = core.getPartCount()
      for (let i = 0; i < partCount; i++) {
        if (exemptParts?.has(i)) continue
        const from = core.getPartOpacityByIndex(i)
        const target = this._initPartOpacities[i]
        if (from !== target) partEntries.push({ idx: i, from, target })
      }
    }
    if (durationSec <= 0) {
      // 0 秒转场（login/home/change_* 硬切）：同帧瞬跳落定，等价旧版硬写
      for (const e of entries) core.setParameterValueByIndex(e.idx, e.target)
      for (const e of partEntries) core.setPartOpacityByIndex(e.idx, e.target)
      this._resetTween = null
      return
    }
    this._resetTween = { start: this.resetTime(), duration: durationSec, entries, partEntries }
  }

  // Use the animation clock: wallpaper ticker pauses must also pause resets.
  resetTime() {
    return (this.model.elapsedTime ?? performance.now()) / 1000
  }

  /** 平滑复位缓动是否仍在窗口内：挂载揭幕（mount.js）据此等初始 idle 的复位缓动走完才示人 */
  get resetPending() {
    return !!this._resetTween
  }

  /** 平滑复位每帧落笔（挂 beforeMotionUpdate：写在动作求值前——新动作曲线同帧按渐变权重混合本帧写入值，权重升满后全权接管；物理/氛围/机器层在动作求值后各自写入，不受影响）。缓动曲线与内核渐变同款 sine */
  applySmoothReset() {
    const tween = this._resetTween
    if (!tween) return
    const t = (this.resetTime() - tween.start) / tween.duration
    const core = this.model.internalModel.coreModel
    if (t >= 1) {
      // 末帧补齐目标值再收窗：t 一旦越窗（帧尖峰）最后一笔 k 可能未到 1
      for (const e of tween.entries) core.setParameterValueByIndex(e.idx, e.target)
      for (const e of tween.partEntries ?? []) core.setPartOpacityByIndex(e.idx, e.target)
      this._resetTween = null
      return
    }
    const k = 0.5 - 0.5 * Math.cos(Math.PI * t)
    for (const e of tween.entries) {
      core.setParameterValueByIndex(e.idx, e.from + (e.target - e.from) * k)
    }
    for (const e of tween.partEntries ?? []) {
      core.setPartOpacityByIndex(e.idx, e.from + (e.target - e.from) * k)
    }
  }

  /** 按节点硬复位参数（挂载入口专用，模型未揭幕，瞬跳不示人）：非状态机参数回到 moc3 默认值，状态机参数对齐到跟踪节点的值；动作起播与重置交互的可见路径走 beginSmoothReset（见其注释） */
  resetParameters() {
    const core = this.model.internalModel.coreModel
    const count = core.getParameterCount()
    for (let i = 0; i < count; i++) {
      if (this.preserveIdx.has(i)) continue
      core.setParameterValueByIndex(i, core.getParameterDefaultValue(i))
    }
    for (const [pid, value] of this.node) core.setParameterValueById(pid, value)
    if (this._initPartOpacities && typeof core.getPartCount === 'function') {
      const partCount = core.getPartCount()
      for (let i = 0; i < partCount; i++) {
        core.setPartOpacityByIndex(i, this._initPartOpacities[i])
      }
    }
  }

  /**
   * 命中区名 -> 动作播放（MotionPriority.FORCE）。分区名即动作文件名（见 extract.py 的 HitAreas 生成）：touch_idle3/touch_drag5 等分区各对应组里的具体一支，点哪个部位播哪支；摸头/普通触摸等则恰好有同名组。
   * 提示层与点击路径共用此查询；指定动作被拦截或缺失时返回 null，不跳到同组的其他分支。
   *
   * @returns {null | {group: string}} 实际播放的动作组名；无动作/全部被拦下返回 null
   */
  resolveHitMotion(name) {
    const motions = this.model.internalModel.settings?.motions ?? {}
    const base = motions[name] ? name : name.replace(/\d+$/, '')
    const defs = motions[base]
    if (!defs?.length) return null
    const entries = defs.map((d, index) => ({
      index,
      clip: (d.File ?? '').split('/').pop()?.replace(/\.motion3\.json$/, '') ?? '',
    }))
    const exact = entries.find((e) => e.clip === name)
    if (!exact && !motions[name]) return null
    // 指定分区只播放对应动作，禁止被门控挡下后随机跳到同组的另一条剧情。
    const pick = exact ? (this.canPlay(exact.clip) ? exact : null) : entries.find((e) => this.canPlay(e.clip))
    if (!pick) return null
    return { group: base, index: pick.index }
  }

  playHitMotion(name) {
    const pick = this.resolveHitMotion(name)
    if (!pick) return null
    this.model.motion(pick.group, pick.index, MotionPriority.FORCE)
    return pick
  }
}
