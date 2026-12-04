function makeLive2DInteraction(modelJSON, controller, interaction, fades) {
  const settings = JSON.parse(modelJSON)
  const motions = settings.FileReferences.Motions ?? {}
  const idle = Object.keys(motions).find(group => group.toLowerCase() === 'idle')
  const listeners = {}
  const manager = {
    groups: { idle },
    get playing() { return !nativeMotionFinished() },
    on(event, fn) { (listeners[event] ??= []).push(fn) },
  }
  const emit = (event, ...args) => (listeners[event] ?? []).forEach(fn => fn(...args))
  const core = {
    getParameterIndex: nativeParameterIndex,
    getParameterCount: nativeParameterCount,
    getParameterDefaultValue: nativeParameterDefault,
    getParameterValueByIndex: nativeParameterValue,
    setParameterValueByIndex: nativeSetParameter,
    getParameterValueById: name => nativeParameterValue(nativeParameterIndex(name)),
    setParameterValueById: (name, value) => nativeSetParameter(nativeParameterIndex(name), value),
    getPartIndex: nativePartIndex,
    getPartCount: nativePartCount,
    getPartOpacityByIndex: nativePartOpacity,
    setPartOpacityByIndex: nativeSetPartOpacity,
  }
  let current = null
  let orchestrator = null
  const clipName = file => file.split('/').pop().replace(/\.motion3\.json$/, '')
  const config = controller ? JSON.parse(controller) : null
  const transitions = fades ? JSON.parse(fades) : null
  const model = {
    elapsedTime: 0,
    internalModel: {
      coreModel: core, settings: { motions }, motionManager: manager,
      hitAreas: Object.fromEntries((settings.HitAreas ?? []).map((area, index) => [area.Name, { index }])),
    },
    motion: (group, index = 0) => play(group, index),
  }
  const runtime = new InteractionRuntime(model, interaction ? JSON.parse(interaction) : null)
  runtime.attachMotions('model3.json')

  function play(group, index = 0, first = false) {
    const definition = motions[group]?.[index]
    if (!definition) return false
    const looping = group === idle
    if (looping && current?.group === group && current?.index === index && manager.playing) return false
    const clip = clipName(definition.File)
    const fade = first ? 0 : transitions?.transitions?.[clip] ?? transitions?.default ?? definition.FadeInTime ?? 0.3
    if (!nativePlay(definition.File, looping, fade, definition.FadeOutTime ?? -1)) return false
    current = { group, index }
    emit('motionStart', group, index)
    runtime.beginSmoothReset(fade, clip)
    return true
  }

  function idleMotion(first = false) {
    if (!idle) return false
    const wanted = orchestrator?.idleClipFor(orchestrator.idleIndex) ?? 'idle'
    const index = motions[idle].findIndex(def => clipName(def.File) === wanted)
    return play(idle, Math.max(0, index), first)
  }

  function controllerAction(name) {
    if (!orchestrator.checkEnablePlay(name)) return false
    if (name === 'idle' || name === idle) return idleMotion()
    if (motions[name]) {
      const index = motions[name].findIndex(def => clipName(def.File) === name)
      return play(name, Math.max(0, index))
    }
    for (const [group, definitions] of Object.entries(motions)) {
      const index = definitions.findIndex(def => clipName(def.File) === name)
      if (index >= 0) return play(group, index)
    }
    return false
  }

  if (config?.entries?.length) {
    orchestrator = new DragOrchestrator(model, config, controllerAction)
    orchestrator.clipDurationOf = clip => runtime.interaction?.clips?.[clip]?.duration
    runtime.checkEnable = name => orchestrator.checkEnablePlay(name)
    manager.on('motionStart', (group, index) => orchestrator.noteMotionStart(runtime.clipOf(group, index), group === idle))
    manager.on('motionFinish', () => orchestrator.noteMotionFinish())
    orchestrator.resetAll()
  }
  runtime.resetParameters()

  function zone(hits) {
    let winner = '', best = -1
    for (const hit of hits) {
      const order = orchestrator?.zoneOrder(hit) ?? -1
      if (order > best) { best = order; winner = hit }
    }
    return winner
  }

  let consumedPress = false
  return {
    start() { idleMotion(true) },
    down(hits, x, y) {
      const hit = zone(hits)
      consumedPress = !!(hit && orchestrator?.onDown(hit, { x, y }))
    },
    move(x, y) {
      orchestrator?.onMove({ x, y })
      return !!orchestrator?.shouldIgnoreGaze()
    },
    up(hits, x, y, dragged) {
      if (consumedPress) {
        consumedPress = false
        orchestrator?.onUp('', { x, y })
        return
      }
      const hit = zone(hits)
      if (hit && orchestrator?.onUp(hit, { x, y })) return
      const names = hits.filter(name => (orchestrator?.zoneOrder(name) ?? -1) < 0)
      const name = runtime.firstVisibleHit(names, dragged ? 'drag' : 'tap')
      if (name) runtime.playHitMotion(name)
    },
    cancel() {
      consumedPress = false
      orchestrator?.onCancel()
    },
    tick(delta) {
      model.elapsedTime += delta * 1000
      if (current && nativeMotionFinished()) {
        current = null
        emit('motionFinish')
        if (!current) idleMotion()
      }
      orchestrator?.step(delta)
    },
    beforeMotion() { runtime.applySmoothReset() },
    afterMotion() { orchestrator?.applyLayer(core) },
  }
}
