import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "ReorderModel.js" as Reorder

Panel {
  id: root
  moduleName: "omarchy.agents"
  ipcTarget: "omarchy.agents"
  manageIpc: false

  // Items inside the panel's lazily built content, null until it first
  // opens. Code inside the content reaches its own ids directly.
  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null
  readonly property Item hero: panel.loadedContent ? panel.loadedContent.hero : null
  readonly property Item column: panel.loadedContent ? panel.loadedContent.column : null
  readonly property Item providerSections: panel.loadedContent ? panel.loadedContent.providerSections : null

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color surface: Commons.Color.popups.background
  readonly property color track: Style.selectedFillFor(foreground, Commons.Color.accent)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Every subscription on one page, limits first: the question this panel
  // answers is how much room is left, and where.
  readonly property var providers: dragProviders !== null ? dragProviders : usage.panelProviders

  function localActions(model) {
    var actions = []
    if (model.unit === "removing") return actions
    if (model.unit !== "deactivating") actions.push("toggle")
    if (model.unit === "active") actions.push("launch")
    return actions
  }

  function runLocalAction(model, action) {
    if (action === "launch") {
      if (model.script) Util.execArgv(["bash", "-c", 'exec "$0" start', model.script])
      Util.execArgv(["omarchy-agent", "--local-model", model.recipe])
      root.close()
    } else if (action === "toggle") {
      var running = model.unit === "active" || model.unit === "activating"
      // Greyed out means not startable by any route: click, Return or Enter.
      if (!running && localStartBlocked(model)) return
      // The panel has no terminal: a start that fails records its reason,
      // which the model's line shows.
      if (model.script) {
        Util.execArgv(["bash", "-c", 'exec "$0" "$1"', model.script, running ? "stop" : "start"])
      } else {
        Util.execArgv(["omarchy-models", running ? "stop" : "start", model.recipe])
      }
    }
  }

  function localStartBlocked(model) {
    return !!model && model.unit !== "active" && model.unit !== "activating" && model.fits === false
  }

  // A start or stop runs steadily to 90% at the time the last one took, then
  // keeps creeping toward 98%, so one that runs long reads as slow, not stuck.
  function phaseProgress(elapsed, expected) {
    if (!(expected > 0)) return 0
    if (elapsed <= expected) return 0.9 * elapsed / expected
    return 0.9 + 0.08 * (1 - Math.exp(-(elapsed - expected) / expected))
  }

  property double loadNowMs: Date.now()
  readonly property bool localLoading: providers.some(function(p) { return p.localModel && ["activating", "deactivating", "removing"].indexOf(p.localModel.unit) >= 0 })
  Timer {
    interval: 250
    running: root.opened && root.localLoading
    repeat: true
    triggeredOnStart: true
    onTriggered: root.loadNowMs = Date.now()
  }

  property var deleteTarget: null
  function deleteSelected() {
    var target = keyTarget
    if (!target || ["provider", "providerLaunch", "modelToggle", "modelLaunch", "modelHeader"].indexOf(target.kind) < 0) return
    deleteTarget = providers[target.index]
  }

  function confirmDelete() {
    var target = deleteTarget
    deleteTarget = null
    if (!target) return
    if (target.localModel) {
      Util.execArgv(["omarchy-models", "remove", target.localModel.recipe])
    } else if (bar && bar.shell) {
      var next = JSON.parse(JSON.stringify(settings || {}))
      if (!next.providers) next.providers = {}
      next.providers[target.providerId] = Object.assign({}, next.providers[target.providerId] || {}, { enabled: false })
      bar.shell.updateEntryInline(moduleName, next)
    }
  }

  property bool cursorActive: false

  // Countdowns and "last updated" ages read this instead of Date.now() so the
  // panel keeps telling the truth while it sits open.
  property double nowMs: Date.now()

  // Every account of every provider that has more than one, in page order.
  // The keyboard picks one by its position; picking only looks, and Enter on
  // a picked account is what moves new sessions to it.
  readonly property var accountEntries: {
    var out = []
    for (var i = 0; i < providers.length; i++) {
      var list = providerAccounts(providers[i])
      if (list.length < 2) continue
      for (var j = 0; j < list.length; j++) out.push({ provider: providers[i], account: list[j] })
    }
    return out
  }
  readonly property var pickedEntry: keyTarget && ["account", "autoswitch", "signin"].indexOf(keyTarget.kind) >= 0
    ? accountEntries[keyTarget.index] || null
    : null

  // The keyboard walks everything on the page that does something, in
  // reading order, one row at a time: the hero's buttons, then each agent's
  // header, its Sign-in required link or switchable accounts, and the starter
  // tiles, or the agents to add while picking one. Up and down change rows, left and right move along one.
  // Hovering moves the same cursor, so only one thing is lit.
  readonly property var keyRows: {
    var rows = []
    var hero = []
    if (addButtonShown) hero.push({ kind: "add", index: 0 })
    if (hero.length > 0) rows.push(hero)
    if (picking) {
      var choices = []
      for (var k = 0; k < addProviders.length; k++) choices.push({ kind: "choice", index: k })
      rows.push(choices)
    } else if (addStage === "local") {
      for (var r = 0; r < localAddRecipes.length; r++) rows.push([{ kind: "localAdd", index: r }])
    } else if (addStage === "") {
      // Accounts count in the same order as accountEntries. Only what can be
      // done is a stop: one that isn't active offers Autoswitch beside Use, a
      // lapsed sign-in comes first, and the active account with nothing to
      // fix is skipped.
      var entry = 0
      for (var p = 0; p < providers.length; p++) {
        if (providers[p].localModel) {
          var actions = localActions(providers[p].localModel)
          rows.push(actions.length > 0 ? actions.map(function(action) { return { kind: action === "toggle" ? "modelToggle" : "modelLaunch", index: p } }) : [{ kind: "modelHeader", index: p }])
          continue
        }
        // Every agent's line is a stop, so Ctrl+Up/Down can move it: its
        // terminal button when it has a harness of its own, else its mark.
        rows.push([{ kind: lineStop(p), index: p }])
        var accounts = providerAccounts(providers[p])
        if (accounts.length < 2) {
          if (needsSignIn(providers[p])) rows.push([{ kind: "providerSignin", index: p }])
          continue
        }
        for (var a = 0; a < accounts.length; a++, entry++) {
          var row = []
          if (needsSignIn(accounts[a])) row.push({ kind: "signin", index: entry })
          if (!accounts[a].active) {
            row.push({ kind: "autoswitch", index: entry })
            row.push({ kind: "account", index: entry })
          }
          if (row.length > 0) rows.push(row)
        }
      }
      if (!blankSlate) {
        var tiles = []
        for (var j = 0; j < starterPrompts.length; j++) tiles.push({ kind: "starter", index: j })
        rows.push(tiles)
      }
    }
    return rows
  }
  property int keyRow: 0
  property int keyColumn: 0
  readonly property var keyTarget: {
    if (!cursorActive || keyRow < 0 || keyRow >= keyRows.length) return null
    var row = keyRows[keyRow]
    return row[Math.min(keyColumn, row.length - 1)]
  }

  function hasKey(kind, index) {
    return !!keyTarget && keyTarget.kind === kind && keyTarget.index === (index || 0)
  }

  function pointAt(kind, index) {
    for (var r = 0; r < keyRows.length; r++) {
      for (var c = 0; c < keyRows[r].length; c++) {
        if (keyRows[r][c].kind === kind && keyRows[r][c].index === (index || 0)) {
          keyRow = r
          keyColumn = c
          cursorActive = true
          return
        }
      }
    }
  }

  // The first arrow only shows where the cursor is, as in the other panels.
  // A line's rightmost button, where the cursor lands on it: a local model's
  // terminal while it runs, else its play; a subscription's terminal; the mark
  // only for a line with no button.
  function lineStop(p) {
    var provider = providers[p]
    if (!provider) return "provider"
    if (provider.localModel) {
      var actions = localActions(provider.localModel)
      if (actions.indexOf("launch") >= 0) return "modelLaunch"
      return actions.indexOf("toggle") >= 0 ? "modelToggle" : "modelHeader"
    }
    return harnessFor(provider) !== "" ? "providerLaunch" : "provider"
  }

  function moveKey(dx, dy) {
    if (keyRows.length === 0) return
    if (!cursorActive) {
      keyRow = clamp(keyRow, 0, keyRows.length - 1)
      keyColumn = 0
      cursorActive = true
      return
    }
    if (dy !== 0) {
      keyRow = clamp(keyRow + dy, 0, keyRows.length - 1)
      // Arriving on an account lands on Use; left reaches Autoswitch. Arriving
      // on an agent's line lands on its rightmost button: terminal, or play.
      var row = keyRows[keyRow]
      var use = -1
      for (var c = 0; c < row.length; c++) if (row[c].kind === "account") use = c
      var line = ["provider", "providerLaunch", "modelToggle", "modelLaunch", "modelHeader"].indexOf(row[0].kind) >= 0
      keyColumn = use >= 0 ? use : line ? row.length - 1 : Math.min(keyColumn, row.length - 1)
    } else if (dx !== 0) {
      keyColumn = clamp(Math.min(keyColumn, keyRows[keyRow].length - 1) + dx, 0, keyRows[keyRow].length - 1)
    }
  }

  // The agent the cursor is in, by its position on the page.
  function providerIndexOfKey() {
    var target = keyTarget
    if (!target) return -1
    if (["provider", "providerSignin", "providerLaunch", "modelToggle", "modelLaunch", "modelHeader"].indexOf(target.kind) >= 0) return target.index
    if (["account", "autoswitch", "signin"].indexOf(target.kind) < 0) return -1
    var entry = accountEntries[target.index]
    return entry ? providers.indexOf(entry.provider) : -1
  }

  // Ctrl+Up/Down carries the agent the cursor is in up or down the page, and
  // the cursor along with it.
  function reorderProvider(dy) {
    if (dragIndex >= 0) return
    var from = providerIndexOfKey()
    if (from < 0) return
    var to = clamp(from + dy, 0, providers.length - 1)
    if (to === from) return
    usage.moveProvider(providers[from].providerId, to)
    Qt.callLater(function() { pointAt(lineStop(to), to) })
  }

  // As in Elsewhen, keep the layout fixed until the lifted section settles.
  property var dragProviders: null
  property string dragProviderId: ""
  property int dragIndex: -1
  property int dragTarget: -1
  property real dragOffset: 0
  property real dragPressY: 0
  property var rowPitches: []
  property bool settling: false
  property bool renaming: false

  function beginProviderDrag(index, y) {
    if (dragIndex >= 0 || !providerSections) return
    var pitches = []
    for (var i = 0; i < providerSections.count; i++)
      pitches.push(providerSections.itemAt(i).height + column.spacing)
    rowPitches = pitches
    // Keep the same model object so grabbing does not rebuild the delegates.
    dragProviders = providers
    dragProviderId = providers[index].providerId
    dragPressY = y
    dragOffset = 0
    dragTarget = index
    dragIndex = index
  }

  function dragProviderOver(y) {
    if (dragIndex < 0 || settling) return
    dragOffset = y - dragPressY
    dragTarget = Reorder.dragTargetFor(dragIndex, dragOffset, rowPitches[dragIndex],
                                      dragTarget, providers.length, rowPitches)
  }

  function resetProviderDrag() {
    dropAnimation.stop()
    dragIndex = -1
    dragTarget = -1
    dragProviderId = ""
    dragOffset = 0
    settling = false
    dragProviders = null
  }

  function finishProviderDrag() {
    var id = dragProviderId
    var to = dragTarget
    var moved = dragIndex >= 0 && to !== dragIndex
    // Disable slot motion before replacing the model: it already matches the preview.
    dragIndex = -1
    if (moved) usage.moveProvider(id, to)
    resetProviderDrag()
    if (moved) Qt.callLater(function() { pointAt(lineStop(to), to) })
  }

  function settleProviderDrag(cancel) {
    if (dragIndex < 0) return
    dropAnimation.stop()
    settling = true
    if (cancel) dragTarget = dragIndex
    var offset = Reorder.dropOffset(dragIndex, dragTarget, rowPitches[dragIndex], rowPitches)
    if (Style.duration(150) === 0) {
      dragOffset = offset
      finishProviderDrag()
    } else {
      dropAnimation.to = offset
      dropAnimation.restart()
    }
  }

  function dropProvider() {
    if (!settling) settleProviderDrag(false)
  }

  NumberAnimation {
    id: dropAnimation
    target: root
    property: "dragOffset"
    duration: Style.duration(150)
    easing.type: Easing.Bezier
    easing.bezierCurve: Style.easeOut
    onFinished: root.finishProviderDrag()
  }

  // Keeps whatever the cursor lands on inside the scrolled view.
  function revealItem(item) {
    if (!item || !column || !panelFlick || !panelFlick.interactive) return
    var top = item.mapToItem(column, 0, 0).y
    var margin = Style.space(12)
    if (top - margin < panelFlick.contentY)
      panelFlick.contentY = Math.max(0, top - margin)
    else if (top + item.height + margin > panelFlick.contentY + panelFlick.height)
      panelFlick.contentY = Math.min(panelFlick.contentHeight - panelFlick.height, top + item.height + margin - panelFlick.height)
  }

  // The bar icon lights up when any account new sessions use is nearly out,
  // or a prepaid balance is down to its last 10%.
  readonly property bool alarming: {
    for (var i = 0; i < providers.length; i++) {
      var window = bindingWindow(providers[i])
      if (window && window.percent >= 0.9) return true
      if (balanceAlarming(providers[i].balance)) return true
    }
    return false
  }

  function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)) }
  function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

  // A provider's accounts, when it has any. The list arrives as a sequence
  // rather than a JS array once it has passed through a model, so it's
  // judged by its length.
  function providerAccounts(p) {
    return p && p.accounts && p.accounts.length > 0 ? p.accounts : []
  }

  readonly property bool localBlocked: providers.some(function(p) { return p.localModel && p.localModel.fits === false })

  function refreshNow() {
    usage.refreshAll(true)
  }

  // ------------------------------------------------------------ adding
  //
  // Adding a subscription happens right here: pick a provider, name it if
  // it's a second account, then sign in through the browser while the panel
  // follows omarchy-agent-account-add --events. The browser taking focus may
  // close the panel; the login carries on, and its result arrives as a
  // notification too.

  // Local AI is offered only on a machine some recipe fits.
  readonly property var addProviders: [
    { providerId: "claude", providerName: "Claude Code" },
    { providerId: "codex", providerName: "Codex" },
    { providerId: "grok", providerName: "Grok" }
  ].concat(localFits ? [{ providerId: "local", providerName: "Local AI" }] : [])

  // Local AI offers the catalog's recipes that fit this machine and aren't
  // set up yet, recommended first. Each downloads tens of GB, so setting one
  // up runs in a terminal that shows its progress.
  readonly property bool localFits: (usage.localRecipes || []).some(function(recipe) { return recipe && recipe.available })
  readonly property var localAddRecipes: {
    var models = usage.localModel && usage.localModel.models ? usage.localModel.models : {}
    var recipes = (usage.localRecipes || []).filter(function(recipe) {
      return recipe && recipe.available && !models[recipe.id]
    })
    recipes.sort(function(a, b) { return (b.best ? 1 : 0) - (a.best ? 1 : 0) })
    return recipes
  }

  function recipeFacts(recipe) {
    var facts = []
    if (recipe.architecture === "moe") facts.push("MoE")
    else if (recipe.architecture === "dense") facts.push("Dense")
    if (recipe.memory_gib != null) facts.push(Commons.I18n.t("localModels.memoryFact").arg(Commons.I18n.formatNumber(recipe.memory_gib, 0)))
    if (recipe.context != null) facts.push(Commons.I18n.t("localModels.contextFact").arg(Commons.I18n.formatNumber(Math.round(recipe.context / 1024), 0)))
    if (recipe.decode_tok_s != null) facts.push(Commons.I18n.t("localModels.speedFact").arg(Commons.I18n.formatNumber(Math.round(recipe.decode_tok_s), 0)))
    return facts.join(" · ")
  }

  function setUpLocal(recipe) {
    if (!recipe) return
    Util.execArgv(["omarchy-launch-floating-terminal-with-presentation", "omarchy-models use " + Util.shellQuote(String(recipe.id))])
    cancelAdd()
    root.close()
  }
  property string addStage: ""
  property string addProvider: ""
  property var addChecks: ({})
  property string addStatus: ""
  property string addCode: ""
  property string addUrl: ""
  property bool addNeedsPaste: false
  property string addResult: ""
  // Whether the sign-in in progress opened a private window, so reopening its
  // page does too.
  property bool addPrivate: false

  function addProviderName(id) {
    for (var i = 0; i < addProviders.length; i++)
      if (addProviders[i].providerId === id) return addProviders[i].providerName
    return id
  }

  function addAccount() {
    if (addStage === "running") return
    addStage = "pick"
    addChecks = ({})
    if (!checkProcess.running) checkProcess.running = true
  }

  function chooseAddProvider(id) {
    if (id === "local") {
      if (localAddRecipes.length > 0) addStage = "local"
      return
    }
    var state = addChecks[id] || ""
    if (state === "") return
    addProvider = id
    if (state === "additional") addStage = "name"
    else startAdd("")
  }

  function startAdd(label) {
    addPrivate = (addChecks[addProvider] || "") === "additional"
    addStatus = Commons.I18n.t("agents.starting")
    addCode = ""
    addUrl = ""
    // Claude's login offers pasting a code back whenever its page shows one,
    // and its prompt for it has no newline to read it by, so the field is
    // there from the start.
    addNeedsPaste = addProvider === "claude"
    addResult = ""
    addStage = "running"
    addProcess.command = ["omarchy-agent-account-add", "--events", addProvider].concat(label !== "" ? [label] : [])
    addProcess.running = true
  }

  function cancelAdd() {
    if (addProcess.running) addProcess.signal(15)
    addStage = ""
    root.focusKeys()
  }

  // A first sign-in keeps saying so until its limits arrive, rather than
  // flashing the choices again while the record is written.
  onBlankSlateChanged: if (!blankSlate && addStage === "done") addStage = ""

  function submitPaste(code) {
    if (!addProcess.running || code.trim() === "") return
    addProcess.write(code.trim() + "\n")
    addStatus = Commons.I18n.t("agents.checkingCode")
  }

  // The add command's own lines are tagged; everything else is the CLI
  // talking, and only two things in it matter here: a code to confirm in the
  // browser (Grok), and an invitation to paste one back (Claude).
  function handleAddLine(line) {
    var text = String(line).replace(/\u001b\[[0-9;]*m/g, "")
    var tagged = text.match(/^@@omarchy (status|done|error) (.*)$/)
    if (tagged) {
      if (tagged[1] === "status") {
        addStatus = tagged[2]
      } else {
        addResult = tagged[2]
        addStage = tagged[1]
        if (tagged[1] === "done") {
          usage.refreshLimits()
    root.refreshLocalModels()
          addDoneTimer.restart()
          // Nothing to show yet means the sign-in is what counts as set up.
          if (usage.enabledProviders.length === 0 && !checkProcess.running) {
            addChecks = ({})
            checkProcess.running = true
          }
        }
      }
      return
    }
    var code = text.match(/^\s*([A-Z0-9]{4}-[A-Z0-9]{4})\s*$/)
    if (code) addCode = code[1]
    if (/paste code/i.test(text)) addNeedsPaste = true
    var url = text.match(/(https:\/\/\S+)/)
    if (url && addUrl === "") addUrl = url[1]
  }

  function reopenSignIn() {
    if (addUrl === "") return
    Util.execArgv(addPrivate ? ["omarchy-launch-browser", "--private", addUrl] : ["omarchy-launch-browser", addUrl])
  }

  // A few ways into making Omarchy your own, handed to the default agent.
  readonly property var starterPrompts: [
    { glyph: "󰏘", label: Commons.I18n.t("agents.theme"), prompt: "Make me a new Omarchy theme. Ask me what look or inspiration I have in mind, then build it following the Omarchy skill's theming guide and switch to it." },
    { glyph: "󰐱", label: Commons.I18n.t("agents.plugin"), prompt: "Make me a new Omarchy shell plugin. Ask me what I'd like it to do, then build it following the Omarchy skill's plugin guide and enable it." },
    { glyph: "󰣆", label: Commons.I18n.t("agents.app"), prompt: "Make me a new app for my Omarchy desktop. Ask me what it should do, then build it following the omarchy-app skill and install it so it shows up in the app launcher." }
  ]

  function startPrompt(prompt) {
    root.close()
    Util.execArgv(["omarchy-agent-prompt", prompt])
  }

  function renameAccount(p, account, label) {
    if (!p || !account) return
    Util.execArgv(["omarchy-agent-account-rename", p.providerId, String(account.id), label])
  }

  function useAccount(p, account) {
    if (!p || !account || account.active) return
    Util.execArgv(["omarchy-agent-account-use", p.providerId, String(account.id)])
  }

  function autoSwitchFor(p) {
    return !!p && !!p.accountSwitch && p.accountSwitch.mode === "auto"
  }

  function switchThreshold(p) {
    return p && p.accountSwitch ? Number(p.accountSwitch.threshold || 95) : 95
  }

  function setSwitchMode(p, mode) {
    if (!p || providerAccounts(p).length < 2 || mode === (autoSwitchFor(p) ? "auto" : "manual")) return
    Util.execArgv(["bash", "-c", 'omarchy-agent-account-mode "$1" "$2" >/dev/null && omarchy-agent-usage-update --limits-only "$1"',
                   "omarchy-agent-account-mode", p.providerId, mode])
  }

  // `m` flips autoswitch for the picked account's provider, or the first
  // provider with several accounts when nothing is picked.
  function toggleSwitchMode() {
    var p = pickedEntry ? pickedEntry.provider : (accountEntries.length > 0 ? accountEntries[0].provider : null)
    if (p) setSwitchMode(p, autoSwitchFor(p) ? "manual" : "auto")
  }

  function activateSelection() {
    var target = keyTarget
    if (!target) refreshNow()
    else if (target.kind === "add") addStage !== "" ? cancelAdd() : addAccount()
    else if (target.kind === "choice") chooseAddProvider(addProviders[target.index].providerId)
    else if (target.kind === "localAdd") setUpLocal(localAddRecipes[target.index])
    else if (target.kind === "modelToggle" || target.kind === "modelLaunch") runLocalAction(providers[target.index].localModel, target.kind === "modelToggle" ? "toggle" : "launch")
    else if (target.kind === "providerLaunch") launchHarness(providers[target.index])
    else if (target.kind === "starter") startPrompt(starterPrompts[target.index].prompt)
    else if (target.kind === "providerSignin") signInAgain(providers[target.index], null)
    else if (target.kind === "signin") signInAgain(pickedEntry.provider, pickedEntry.account)
    else if (target.kind === "autoswitch") setSwitchMode(pickedEntry.provider, autoSwitchFor(pickedEntry.provider) ? "manual" : "auto")
    else if (pickedEntry && !pickedEntry.account.active) useAccount(pickedEntry.provider, pickedEntry.account)
  }

  function isPicked(p, account) {
    return !!pickedEntry && !!p && !!account
      && pickedEntry.provider.providerId === p.providerId && pickedEntry.account.id === account.id
  }

  // Hands the keyboard back to the panel after an inline edit.
  function focusKeys() {
    if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
  }

  function accountDetail(account) {
    var parts = []
    if (String(account.plan || "") !== "") parts.push(account.plan)
    if (account.resetCredits && Number(account.resetCredits.available) > 0)
      parts.push(freeResetsText(Number(account.resetCredits.available)))
    return parts.join(" · ")
  }

  // Only the agents `omarchy-agent-account-add` signs in get the link; any
  // other agent's sign-in trouble stays text, with its own help to follow.
  function supportsSignIn(p) {
    for (var i = 0; i < addProviders.length; i++)
      if (p && addProviders[i].providerId === p.providerId) return true
    return false
  }

  // A lapsed or missing sign-in is something you can fix from here; any other
  // trouble is only reported.
  function needsSignIn(item) {
    if (item && item.providerId && !supportsSignIn(item)) return false
    var status = String(item && item.usageStatusText || "")
    return status === "Sign-in expired" || status === "Waiting for auth"
  }

  // Whatever keeps the numbers from being current, said beside the last ones
  // known: they stay on show until a check succeeds again. A failed refresh
  // with numbers kept may leave the status empty and say why only in its help.
  function usageNote(item) {
    if (!item || needsSignIn(item)) return ""
    var status = String(item.usageStatusText || "")
    var stale = item.limitsStale === true || item.stale === true
    if (status === "" && !(stale && String(item.authHelpText || "") !== "")) return ""
    return helpDisplayText(item.authHelpText) || statusDisplayText(status)
  }

  // Sign an account that's already here in again, following along in the
  // add view just like adding one.
  function signInAgain(p, account) {
    if (!supportsSignIn(p) || addStage === "running") return
    addProvider = p.providerId
    addPrivate = !!account && account.primary !== true
    addStatus = Commons.I18n.t("agents.starting")
    addCode = ""
    addUrl = ""
    // Claude's login offers pasting a code back whenever its page shows one,
    // and its prompt for it has no newline to read it by, so the field is
    // there from the start.
    addNeedsPaste = addProvider === "claude"
    addResult = ""
    addStage = "running"
    addProcess.command = ["omarchy-agent-account-add", "--events", "--reauth",
      account && account.primary !== true ? String(account.id) : ":primary", p.providerId]
    addProcess.running = true
  }

  function resetCreditsText(credits) {
    if (!credits || !(Number(credits.available) > 0)) return ""
    var count = Number(credits.available)
    var expires = new Date(String(credits.nextExpiresAt || "")).getTime()
    if (isFinite(expires) && expires > nowMs) {
      return Commons.I18n.tn("agents.freeResetsExpires", count)
        .arg(Commons.I18n.formatNumber(count)).arg(formatDuration(expires - nowMs))
    }
    return freeResetsText(count)
  }

  function freeResetsText(count) {
    return Commons.I18n.tn("agents.freeResets", count).arg(Commons.I18n.formatNumber(count))
  }

  function planLabel(p) {
    var tier = String(p && p.tierLabel || "")
    if (tier === "Prepaid") return Commons.I18n.t("agents.tierPrepaid")
    return tier === "" ? "" : tier.charAt(0).toUpperCase() + tier.slice(1)
  }

  function launchAgent() {
    if (root.bar) root.bar.run("omarchy-agent --pick")
    root.close()
  }

  // The coding agent made for each subscription, by usage provider id. A
  // provider with none of its own (OpenRouter, Fireworks, Z.ai…) gets no
  // terminal button: which harness to point at it is the user's choice.
  readonly property var harnesses: ({
    agy: "agy",
    claude: "claude",
    codex: "codex",
    copilot: "copilot",
    cursor: "cursor-agent",
    deepseek: "dsh",
    devin: "devin",
    grok: "grok",
    hermes: "hermes",
    kimi: "kimi",
    muse: "muse",
    opencode: "opencode",
    qwen: "qwen"
  })

  function harnessFor(provider) {
    return provider && harnesses[provider.providerId] ? harnesses[provider.providerId] : ""
  }

  function launchHarness(provider) {
    var harness = harnessFor(provider)
    if (harness === "") return
    Util.execArgv(["omarchy-agent", "--agent", harness])
    root.close()
  }

  // ---------------------------------------------------------------- limits
  //
  // Both providers report the same two shapes: a short rolling session window
  // and a long weekly one. Everything below normalizes them into one record so
  // the meters speak a single language.

  // Claude spells its windows out ("Session (5-hour)"), Codex abbreviates
  // them ("5h window", "30m window"). Both have to land on the same record.
  function windowIsLong(text) {
    return text.indexOf("week") >= 0 || text.indexOf("7-day") >= 0 || text.indexOf("seven") >= 0
      || text.indexOf("month") >= 0 || text.indexOf("30-day") >= 0
  }

  function windowSpanMs(label) {
    var text = String(label || "").toLowerCase()
    if (text.indexOf("month") >= 0 || text.indexOf("30-day") >= 0) return 30 * 24 * 3600 * 1000
    if (windowIsLong(text)) return 7 * 24 * 3600 * 1000
    var hours = text.match(/(\d+)\s*-?\s*h(?:our)?\b/)
    if (hours) return Number(hours[1]) * 3600 * 1000
    var minutes = text.match(/(\d+)\s*-?\s*m(?:in(?:ute)?s?)?\b/)
    if (minutes) return Number(minutes[1]) * 60 * 1000
    return 0
  }

  function windowTitle(label) {
    var text = String(label || "").toLowerCase()
    if (text.indexOf("month") >= 0) return "Monthly"
    if (windowIsLong(text)) return "Weekly"
    if (text.indexOf("session") >= 0 || windowSpanMs(label) > 0) return "Session"
    var plain = String(label || "").replace(/\s*\(.*\)\s*/, "").trim()
    return plain === "" ? "Limit" : plain
  }

  // A collector that already knows which window a limit belongs to says so,
  // and that beats reading it back out of the label: a model-scoped limit is
  // titled after its model, and a name like "Opus 5 (1M context)" would parse
  // as a one-minute window.
  function limitWindow(label, percent, resetAt, title) {
    var reset = new Date(String(resetAt || "")).getTime()
    var expired = isFinite(reset) && reset <= root.nowMs
    return {
      title: String(title || "") !== "" ? String(title) : windowTitle(label),
      percent: expired ? 0 : Number(percent),
      resetAt: expired ? "" : String(resetAt || "")
    }
  }

  function limitWindows(p) {
    if (!p) return []
    var out = []
    var list = p.limits || []
    for (var i = 0; i < list.length; i++) {
      var entry = list[i] || {}
      var percent = Number(entry.percent)
      if (percent >= 0) out.push(limitWindow(entry.label, percent, entry.resetsAt, entry.title))
    }
    return out
  }

  // A model-scoped window ("Fable Weekly") is its own allowance, but it runs
  // on the same clock as the window it's named for, so it's shown attached to
  // that row rather than as a row of its own. One with nothing to attach to
  // still gets its own row.
  function scopedPart(title) {
    var match = String(title || "").match(/^(.+) (Session|Weekly|Monthly)$/)
    return match ? { model: match[1], window: match[2] } : null
  }

  function displayWindows(p) {
    var windows = limitWindows(p)
    var out = []
    var byTitle = {}
    for (var i = 0; i < windows.length; i++) {
      if (scopedPart(windows[i].title)) continue
      windows[i].scoped = []
      out.push(windows[i])
      byTitle[windows[i].title] = windows[i]
    }
    for (var j = 0; j < windows.length; j++) {
      var part = scopedPart(windows[j].title)
      if (!part) continue
      var base = byTitle[part.window]
      if (base) {
        base.scoped.push({ title: part.model, percent: windows[j].percent, resetAt: windows[j].resetAt })
      } else {
        windows[j].scoped = []
        out.push(windows[j])
      }
    }
    return out
  }

  // The window that decides how much room is left — the fullest one, since
  // that is what stops the next prompt.
  function bindingWindow(p) {
    var windows = limitWindows(p)
    var best = null
    for (var i = 0; i < windows.length; i++) {
      if (!best || windows[i].percent > best.percent) best = windows[i]
    }
    return best
  }

  function resetMsFor(w) {
    if (!w || w.resetAt === "") return -1
    var ms = new Date(w.resetAt).getTime()
    return isFinite(ms) ? ms - root.nowMs : -1
  }

  function formatDuration(ms) {
    if (!(ms > 0)) return Commons.I18n.t("agents.durationNow")
    var minutes = Math.floor(ms / 60000)
    var hours = Math.floor(minutes / 60)
    var days = Math.floor(hours / 24)
    if (days > 0) return Commons.I18n.t("agents.durationDaysHours").arg(Commons.I18n.formatNumber(days)).arg(Commons.I18n.formatNumber(hours % 24))
    if (hours > 0) return Commons.I18n.t("agents.durationHoursMinutes").arg(Commons.I18n.formatNumber(hours)).arg(Commons.I18n.formatNumber(minutes % 60))
    return Commons.I18n.t("agents.durationMinutes").arg(Commons.I18n.formatNumber(Math.max(1, minutes)))
  }

  // Window titles stay English in the records, where scopedPart() and the
  // collectors match on them; only what reaches the screen is translated.
  function windowDisplayTitle(title) {
    var value = String(title || "")
    if (value === "Session") return Commons.I18n.t("agents.windowSession")
    if (value === "Weekly") return Commons.I18n.t("agents.windowWeekly")
    if (value === "Monthly") return Commons.I18n.t("agents.windowMonthly")
    if (value === "Spend limit") return Commons.I18n.t("agents.windowSpendLimit")
    if (value === "Limit") return Commons.I18n.t("agents.windowLimit")
    var part = scopedPart(value)
    if (part && part.window === "Session") return Commons.I18n.t("agents.modelSession").arg(part.model)
    if (part && part.window === "Weekly") return Commons.I18n.t("agents.modelWeekly").arg(part.model)
    if (part && part.window === "Monthly") return Commons.I18n.t("agents.modelMonthly").arg(part.model)
    return value
  }

  function scopedAllowanceText(scoped, windowTitle) {
    var percent = Commons.I18n.formatNumber(Math.round(scoped.percent * 100))
    var value = String(windowTitle || "")
    if (value === "Session") return Commons.I18n.t("agents.scopedSession").arg(scoped.title).arg(percent)
    if (value === "Weekly") return Commons.I18n.t("agents.scopedWeekly").arg(scoped.title).arg(percent)
    if (value === "Monthly") return Commons.I18n.t("agents.scopedMonthly").arg(scoped.title).arg(percent)
    return Commons.I18n.t("agents.scopedOther").arg(scoped.title).arg(percent).arg(windowDisplayTitle(value))
  }

  // The collectors write a fixed English status; the ones that reach the
  // screen are shown in the current language.
  function statusDisplayText(status) {
    var value = String(status || "")
    if (value === "Balance unavailable") return Commons.I18n.t("agents.balanceUnavailable")
    if (value === "Out of credits") return Commons.I18n.t("agents.outOfCredits")
    var limits = value.match(/^(.+) limits unavailable$/)
    if (limits) return Commons.I18n.t("agents.providerLimitsUnavailable").arg(limits[1])
    var provider = value.match(/^(.+) unavailable$/)
    if (provider) return Commons.I18n.t("agents.providerUnavailable").arg(provider[1])
    if (value === "Sign-in expired") return Commons.I18n.t("agents.signInExpired")
    if (value === "Waiting for auth") return Commons.I18n.t("agents.waitingForAuth")
    if (value === "Limits paused") return Commons.I18n.t("agents.limitsPaused")
    return value
  }

  // The usage collectors cache their help lines in English, so the fixed
  // ones are translated here; commands stay verbatim as arguments, and raw
  // error text from a provider passes through as it came.
  function helpDisplayText(text) {
    var value = String(text || "")
    switch (value) {
    case "Run `claude auth login` to restore authoritative usage.":
      return Commons.I18n.t("agents.helpRunToRestoreUsage").arg("`claude auth login`")
    case "Run `codex login` to authenticate.":
      return Commons.I18n.t("agents.helpRunToAuthenticate").arg("`codex login`")
    case "Start Grok, or run `grok login`, to sign in.":
      return Commons.I18n.t("agents.helpStartOrRunToSignIn").arg("Grok").arg("`grok login`")
    case "Start Grok to see its limits; signing in again is not needed.":
      return Commons.I18n.t("agents.helpStartToSeeLimits").arg("Grok")
    case "Grok's saved sign-in expired. Start Grok to refresh it.":
      return Commons.I18n.t("agents.helpSignInExpired").arg("Grok")
    case "Set FIREWORKS_API_KEY, run `firectl set-api-key`, or sign in to Fireworks in pi or opencode.":
      return Commons.I18n.t("agents.helpFireworksSignIn").arg("FIREWORKS_API_KEY").arg("`firectl set-api-key`")
    case "codex not found in PATH":
      return Commons.I18n.t("agents.helpNotInPath").arg("codex")
    case "Fireworks usage scan failed":
      return Commons.I18n.t("agents.helpScanFailed").arg("Fireworks")
    }
    return value
  }

  // ---------------------------------------------------------------- balance
  //
  // Prepaid agents report a credit ledger instead of rate-limit windows: the
  // record's balance object carries remaining, funded, and spent amounts.

  // A prepaid account runs low the way a subscription window fills up: the
  // last 10% of the funded credits lights the same alarm.
  function balanceAlarming(b) {
    return !!b && b.funded > 0 && b.remaining / b.funded <= 0.1
  }

  function currencyPrefix(currency) {
    var code = String(currency || "USD").toUpperCase()
    if (code === "USD") return "$"
    if (code === "EUR") return "€"
    if (code === "GBP") return "£"
    return code + " "
  }

  function formatMoney(value, currency) {
    var amount = Number(value)
    if (!isFinite(amount)) amount = 0
    return currencyPrefix(currency) + Commons.I18n.formatNumber(amount, 2)
  }

  function balanceDetailText(b) {
    if (!b || !(b.funded > 0)) return ""
    var spent = formatMoney(b.spent, b.currency)
    var funded = formatMoney(b.funded, b.currency)
    return b.estimated
      ? Commons.I18n.t("agents.spendEstimated").arg(Commons.I18n.t("agents.spendOfCap").arg(spent).arg(funded))
      : Commons.I18n.t("agents.spendOfCap").arg(spent).arg(funded)
  }

  // ---------------------------------------------------------------- summary
  //
  // The hero's line rotates through what the token counts add up to across
  // every agent, now that they no longer get charts of their own.

  readonly property var summaryPhrases: {
    var rev = usage.dataRevision
    var week = 0
    var today = 0
    var prompts = 0
    var sessions = 0
    var byDay = {}
    var byModel = {}
    var providers = usage.enabledProviders
    for (var i = 0; i < providers.length; i++) {
      var p = providers[i]
      var days = p.recentDays || []
      for (var d = 0; d < days.length; d++) {
        var tokens = Number(days[d].messageCount || 0)
        week += tokens
        byDay[days[d].date] = (byDay[days[d].date] || 0) + tokens
      }
      today += Number(p.todayTotalTokens || 0)
      if (p.hasPromptStats !== false) {
        prompts += Number(p.todayPrompts || 0)
        sessions += Number(p.todaySessions || 0)
      }
      var models = p.modelUsage || {}
      for (var id in models) {
        var bucket = models[id] || {}
        var total = Number(bucket.inputTokens || 0) + Number(bucket.outputTokens || 0)
          + Number(bucket.cacheReadInputTokens || 0) + Number(bucket.cacheCreationInputTokens || 0)
        var name = usage.friendlyModelName(id)
        byModel[name] = (byModel[name] || 0) + total
      }
    }

    var phrases = []
    if (week > 0) phrases.push(Commons.I18n.tn("agents.tokensThisWeek", week).arg(usage.formatTokenCount(week)))
    if (today > 0) phrases.push(Commons.I18n.tn("agents.tokensToday", today).arg(usage.formatTokenCount(today)))
    var topModel = ""
    for (var model in byModel) if (topModel === "" || byModel[model] > byModel[topModel]) topModel = model
    if (topModel !== "" && byModel[topModel] > 0) phrases.push(Commons.I18n.t("agents.mostlyModel").arg(topModel))
    var busiest = ""
    for (var date in byDay) if (busiest === "" || byDay[date] > byDay[busiest]) busiest = date
    if (busiest !== "" && byDay[busiest] > 0) phrases.push(Commons.I18n.t("agents.busiestDay").arg(dayName(busiest)))
    if (prompts > 0) phrases.push(Commons.I18n.tn("agents.promptsToday", prompts).arg(Commons.I18n.formatNumber(prompts)))
    if (sessions > 0) phrases.push(Commons.I18n.tn("agents.sessionsToday", sessions).arg(Commons.I18n.formatNumber(sessions)))
    return phrases
  }
  property int phraseIndex: 0
  // Every record that lands rebuilds the phrases, and opening the panel
  // refreshes each agent in turn. Indexing the live list would swap the line
  // on each of those, so the hero holds what it shows until the next fade.
  property string shownPhrase: ""
  readonly property string heroPhrase: addStage !== "" || blankSlate
    ? addHeading
    : (shownPhrase !== "" ? shownPhrase : "Agents")

  function showPhrase() {
    var n = summaryPhrases.length
    shownPhrase = n > 0 ? summaryPhrases[phraseIndex % n] : ""
  }

  onSummaryPhrasesChanged: if (shownPhrase === "" || summaryPhrases.length <= 1) showPhrase()

  // The held line was written in the language it was shown in; once a new
  // language's strings arrive and the phrases rebuild, show it again.
  Connections {
    target: Commons.I18n
    function onStringsChanged() { Qt.callLater(root.showPhrase) }
  }

  function dayName(date) {
    var parsed = new Date(String(date || "") + "T00:00:00")
    if (isNaN(parsed.getTime())) return String(date || "")
    return Qt.locale(Commons.I18n.formatLocale).dayName([7, 1, 2, 3, 4, 5, 6][parsed.getDay()])
  }

  // Only speaks up when the numbers cover more than this machine.
  function footerText() {
    if (usage.syncStatusText !== "") return usage.syncStatusText
    var providers = usage.enabledProviders
    for (var i = 0; i < providers.length; i++) {
      var count = Number(providers[i].syncDeviceCount || 0)
      if (providers[i].syncEnabled && count > 0)
        return Commons.I18n.tn("agents.merged", count).arg(Commons.I18n.formatNumber(count))
    }
    return ""
  }

  // Agents that ship a white mark carry an `assets/<id>-light.svg` twin for
  // light surfaces; marks that work on both (Claude's brand-orange) ship one
  // file. The luminance check decides which candidate to try first.
  function colorChannelLuminance(value) {
    var channel = Number(value)
    if (!isFinite(channel)) return 0
    return channel <= 0.03928 ? channel / 12.92 : Math.pow((channel + 0.055) / 1.055, 2.4)
  }

  function colorLuminance(color) {
    return 0.2126 * colorChannelLuminance(color.r)
      + 0.7152 * colorChannelLuminance(color.g)
      + 0.0722 * colorChannelLuminance(color.b)
  }

  // Marks resolve by convention, so a new agent's data file needs nothing
  // from this panel: assets/<id>.svg if it ships one, the module's bar glyph
  // if it doesn't.
  function iconCandidatesForProvider(p, surfaceColor) {
    if (!p) return []
    var candidates = []
    if (colorLuminance(surfaceColor || Commons.Color.background) >= 0.5)
      candidates.push(Qt.resolvedUrl("assets/" + p.providerId + "-light.svg"))
    candidates.push(Qt.resolvedUrl("assets/" + p.providerId + ".svg"))
    return candidates
  }

  // Always in the bar: on a machine with no agent yet, the panel is where you
  // set one up.
  readonly property bool anySignedIn: {
    for (var id in addChecks)
      if (addChecks[id] !== "first") return true
    return false
  }
  // Local history counts as set up, so a machine with no subscription still
  // gets its summary rather than the picker.
  readonly property bool blankSlate: usage.enabledProviders.length === 0 && !anySignedIn && !providers.some(function(p) { return !!p.localModel })
  // Choosing a provider: asked for with the +, or simply what the panel is
  // while nothing is set up. It's derived rather than switched into, so
  // records that load a moment after the panel opens take its place.
  readonly property bool picking: addStage === "pick" || (blankSlate && addStage === "")
  // The + in the hero turns into the X that leaves adding. A first setup has
  // nothing to go back to until an agent is chosen.
  readonly property bool addButtonShown: !blankSlate || !picking

  // Adding takes over the hero's line, and the cursor starts over.
  readonly property string addHeading: picking || addProvider === ""
    ? (blankSlate ? Commons.I18n.t("agents.addTitle") : "Add another")
    : ("Add " + addProviderName(addProvider) + " account")
  onAddStageChanged: {
    phraseSwap.stop()
    if (hero) hero.metaOpacity = 1.0
    resetKeys()
  }

  // A first setup ends when the records land, which swaps the rows under the
  // cursor without any stage change.
  onPickingChanged: {
    resetKeys()
    if (picking) refreshLocalListing()
  }

  // A package upgrade may have brought new recipes; the listing Local AI
  // offers from is rewritten whenever the picker shows, from + or as a blank
  // slate, including one the panel opens on.
  function refreshLocalListing() {
    usage.refreshLocal()
  }

  // Picking an agent to add starts on the first one, ready for Enter. The
  // rows follow the same stage change, so the cursor waits a tick for them.
  function resetKeys() {
    cursorActive = false
    keyRow = 0
    keyColumn = 0
    Qt.callLater(function() {
      if (picking) pointAt("choice", 0)
      else if (addStage === "local") pointAt("localAdd", 0)
    })
  }
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (!opened) {
    resetProviderDrag()
  } else {
    deleteTarget = null
    if (addStage !== "running") addStage = ""
    resetKeys()
    if (usage.enabledProviders.length === 0 && !checkProcess.running) checkProcess.running = true
    nowMs = Date.now()
    if (panelFlick) panelFlick.contentY = 0
    usage.refreshLimits()
    // "Doesn't fit" was true when a model last started or stopped; memory an
    // app has since let go of only shows after a fresh look, once per open.
    if (localBlocked) Util.execArgv(["omarchy-models", "status", "--write"])
    if (picking) refreshLocalListing()
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  Main {
    id: usage
    settings: root.settings
  }

  Process {
    id: checkProcess
    running: false
    command: ["omarchy-agent-account-add", "--check"]
    stdout: SplitParser {
      onRead: function(line) {
        var parts = String(line).trim().split(" ")
        if (parts.length !== 2) return
        var checks = Object.assign({}, root.addChecks)
        checks[parts[0]] = parts[1]
        root.addChecks = checks
      }
    }
  }

  Process {
    id: addProcess
    running: false
    stdinEnabled: true
    stdout: SplitParser { onRead: function(line) { root.handleAddLine(line) } }
    onExited: {
      if (root.addStage === "running") {
        root.addResult = Commons.I18n.t("agents.signInUnfinished")
        root.addStage = "error"
      }
    }
  }

  Timer {
    id: addDoneTimer
    interval: 2500
    onTriggered: if (root.addStage === "done" && !root.blankSlate) root.addStage = ""
  }

  // Cheap enough to keep running: it only re-evaluates text bindings, and a
  // stale "resets in 2h" on a panel that is open is worse than a timer.
  Timer {
    interval: 30000
    running: root.opened
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  Timer {
    interval: 2800
    running: root.opened && root.summaryPhrases.length > 1 && root.addStage === "" && !root.blankSlate
    repeat: true
    onTriggered: phraseSwap.restart()
  }

  SequentialAnimation {
    id: phraseSwap
    PropertyAnimation {
      target: hero; property: "metaOpacity"
      to: 0.0; duration: Style.duration(150); easing.type: Easing.OutCubic
    }
    ScriptAction {
      script: {
        root.phraseIndex = (root.phraseIndex + 1) % Math.max(1, root.summaryPhrases.length)
        root.showPhrase()
      }
    }
    PropertyAnimation {
      target: hero; property: "metaOpacity"
      to: 1.0; duration: Style.duration(200); easing.type: Easing.OutCubic
    }
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refreshNow(); return "ok" }
  }

  property var localModelsState: ({
    models: [],
    active_count: 0,
    busy: false,
    bar_text: "",
    vram_used_gib: null,
    vram_total_gib: null,
    gpu_util: null
  })
  property var togglingLocalIds: ({})
  readonly property var localModelsList: Array.isArray(localModelsState && localModelsState.models) ? localModelsState.models : []
  readonly property bool anyLocalTransition: localModelsList.some(function(m) {
    return m.status === "loading" || m.status === "stopping" || m.busy
  }) || Object.keys(togglingLocalIds).length > 0
  readonly property string barSpeedLabel: {
    var txt = String((localModelsState && localModelsState.bar_text) || "")
    return txt
  }
  readonly property string barSpeedTooltip: {
    var list = localModelsList
    if (!list || list.length === 0) return "Agents & Local Models"
    var lines = []
    if (localModelsState.vram_used_gib !== null && localModelsState.vram_total_gib !== null) {
      lines.push("VRAM: " + localModelsState.vram_used_gib + " / " + localModelsState.vram_total_gib + " GiB")
    }
    for (var i = 0; i < list.length; i++) {
      var m = list[i]
      if (m.status === "stopped") continue
      var spd = ""
      if (m.prefill_tps || m.decode_tps) {
        spd = " · " + root.fmtTps(m.prefill_tps) + "↑ " + root.fmtTps(m.decode_tps) + "↓ tok/s"
      }
      var tag = m.busy ? (m.phase || "busy") : m.status
      lines.push(m.name + " (" + tag + ")" + spd)
    }
    if (lines.length <= 1) lines.push("All local engines stopped")
    return lines.join("\n")
  }

  function fmtTps(val) {
    var n = Number(val || 0)
    if (!(n > 0)) return "0"
    if (n >= 10000) return (n / 1000).toFixed(0) + "k"
    if (n >= 1000) return (n / 1000).toFixed(1) + "k"
    return Math.round(n).toString()
  }

  function fmtTokens(val) {
    var n = Number(val || 0)
    if (!(n > 0)) return ""
    if (n >= 1e9) return (n / 1e9).toFixed(1) + "B tok"
    if (n >= 1e6) return (n / 1e6).toFixed(1) + "M tok"
    if (n >= 1e3) return (n / 1e3).toFixed(1) + "k tok"
    return Math.round(n) + " tok"
  }

  property var expandedConfigIds: ({})
  property var draftConfigs: ({})
  readonly property bool anyConfigOpen: {
    for (var k in expandedConfigIds) {
      if (expandedConfigIds[k]) return true
    }
    return false
  }

  function toggleConfigDrawer(id) {
    if (!id) return
    var next = Object.assign({}, expandedConfigIds)
    next[id] = !next[id]
    expandedConfigIds = next
  }

  function setDraftConfig(id, parallel, context, vram) {
    if (!id) return
    var next = Object.assign({}, draftConfigs)
    next[id] = { parallel: parallel, context: context, vram: (vram === undefined ? -1 : vram) }
    draftConfigs = next
  }

  property var vramNotes: ({})

  function setVramNote(id, text) {
    var next = Object.assign({}, root.vramNotes)
    next[id] = text
    root.vramNotes = next
    var t = vramNoteTimerComponent.createObject(root, { noteId: id })
    t.start()
  }

  function postVramLive(port, reserveMib, cb) {
    var xhr = new XMLHttpRequest()
    xhr.open("POST", "http://127.0.0.1:" + port + "/v1/vram")
    xhr.timeout = 3000
    xhr.onreadystatechange = function() {
      if (xhr.readyState === XMLHttpRequest.DONE)
        cb(xhr.status)
    }
    xhr.onerror = function() { cb(0) }
    xhr.ontimeout = function() { cb(0) }
    xhr.send(JSON.stringify({ reserve_mib: reserveMib }))
  }

  function refreshLocalModels() {
    if (!localModelsProc.running) localModelsProc.running = true
  }

  function toggleLocalModel(id) {
    if (!id || togglingLocalIds[id]) return
    var next = Object.assign({}, togglingLocalIds)
    next[id] = true
    togglingLocalIds = next
    var proc = toggleProcComponent.createObject(root, { modelId: id })
    proc.running = true
  }

  function configureLocalModel(id, parallel, context, vram, restart) {
    if (!id || togglingLocalIds[id]) return
    var next = Object.assign({}, togglingLocalIds)
    next[id] = true
    togglingLocalIds = next
    var vramTok = Number(vram) > 0 ? String(Math.round(Number(vram))) : "auto"
    var args = ["/home/ttarif/bin/local-models", "configure", id, String(parallel), String(context), vramTok]
    if (restart) args.push("--restart")
    var proc = configureProcComponent.createObject(root, { modelId: id, cmdArgs: args })
    proc.running = true
  }

  Component {
    id: vramNoteTimerComponent
    Timer {
      property string noteId: ""
      interval: 9000
      onTriggered: {
        var next = Object.assign({}, root.vramNotes)
        delete next[noteId]
        root.vramNotes = next
        destroy()
      }
    }
  }

  Component {
    id: configureProcComponent
    Process {
      id: cproc
      property string modelId: ""
      property var cmdArgs: []
      command: cmdArgs
      onExited: {
        var next = Object.assign({}, root.togglingLocalIds)
        delete next[modelId]
        root.togglingLocalIds = next
        root.refreshLocalModels()
        cproc.destroy()
      }
    }
  }

  Component {
    id: toggleProcComponent
    Process {
      id: tproc
      property string modelId: ""
      command: ["/home/ttarif/bin/local-models", "toggle", modelId]
      onExited: {
        var next = Object.assign({}, root.togglingLocalIds)
        delete next[modelId]
        root.togglingLocalIds = next
        root.refreshLocalModels()
        tproc.destroy()
      }
    }
  }

  Process {
    id: localModelsProc
    running: false
    command: ["/home/ttarif/bin/local-models", "json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var parsed = JSON.parse(text)
          if (parsed && Array.isArray(parsed.models)) {
            root.localModelsState = parsed
          }
        } catch (e) {}
      }
    }
  }

  Timer {
    interval: root.anyConfigOpen ? 5000 : (((root.localModelsState && root.localModelsState.busy) || root.anyLocalTransition) ? 500 : (root.opened ? 1000 : ((root.localModelsState && root.localModelsState.active_count > 0) ? 1500 : 5000)))
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshLocalModels()
  }

  function stopAllLocalModels() {
    if (togglingLocalIds["__all__"]) return
    var next = Object.assign({}, togglingLocalIds)
    next["__all__"] = true
    togglingLocalIds = next
    stopAllProc.running = true
  }

  Process {
    id: stopAllProc
    running: false
    command: ["/home/ttarif/bin/local-models", "stop-all"]
    onExited: {
      var next = Object.assign({}, root.togglingLocalIds)
      delete next["__all__"]
      root.togglingLocalIds = next
      root.refreshLocalModels()
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󱚣"
    labelVisible: false
    hasVisualContent: true
    horizontalMargin: 8
    fixedWidth: (!root.bar || !root.bar.vertical)
      ? Math.max(Style.bar.iconSlot, Math.ceil(barRow.implicitWidth + scaledHorizontalMargin * 2))
      : Style.bar.iconSlot
    active: false
    useActiveColor: false
    tooltipText: root.barSpeedTooltip
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.launchAgent()
      else if (buttonCode === Qt.MiddleButton) {
        root.refreshNow()
        root.refreshLocalModels()
      } else root.toggle()
    }

    Row {
      id: barRow
      anchors.centerIn: parent
      spacing: Style.space(6)
      scale: button.pressScale

      Item {
        width: Style.bar.iconCanvas
        height: Style.bar.iconCanvas
        anchors.verticalCenter: parent.verticalCenter

        OpticalGlyph {
          anchors.fill: parent
          text: "󱚣"
          fontFamily: root.fontFamily
          fontSize: Style.bar.iconFont
          paintedSize: Style.bar.iconSize
          color: root.alarming ? root.urgent : button.foreground
        }
      }

      Row {
        visible: !button.vertical
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(5)
        readonly property var pri: root.localModelsState ? root.localModelsState.primary : null
        readonly property int upCount: Number((root.localModelsState && root.localModelsState.active_count) || 0)
        readonly property bool isBusy: !!(root.localModelsState && root.localModelsState.busy)

        Rectangle {
          visible: parent.upCount > 0
          width: Style.space(5)
          height: width
          radius: width / 2
          anchors.verticalCenter: parent.verticalCenter
          color: parent.isBusy ? Commons.Color.accent
            : (parent.pri && parent.pri.status === "loading" ? "#f9e2af" : "#74c7ec")
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: parent.isBusy
          color: parent.upCount > 0 ? button.foreground : root.alpha(button.foreground, 0.55)
          text: {
            var p = parent.pri
            if (!p || parent.upCount === 0) return "off"
            if (p.status === "loading") return p.short + "…"
            return p.short
          }
        }

        Text {
          visible: !!(parent.upCount > 0 && parent.pri && parent.pri.status !== "loading"
            && ((parent.pri.prefill_tps && parent.pri.prefill_tps > 0) || (parent.pri.decode_tps && parent.pri.decode_tps > 0)))
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          color: parent.isBusy ? Commons.Color.accent : root.alpha(button.foreground, 0.85)
          text: {
            var p = parent.pri
            if (!p) return ""
            return root.fmtTps(p.prefill_tps) + "↑ " + root.fmtTps(p.decode_tps) + "↓"
          }
        }

        Text {
          visible: parent.upCount > 1
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          color: root.alpha(button.foreground, 0.55)
          text: "·" + parent.upCount
        }

        Text {
          visible: !!root.localModelsState
            && root.localModelsState.vram_used_gib !== null
            && root.localModelsState.vram_used_gib !== undefined
            && root.localModelsState.vram_total_gib !== null
            && root.localModelsState.vram_total_gib !== undefined
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          color: root.alpha(button.foreground, 0.72)
          text: {
            var s = root.localModelsState
            if (!s || s.vram_used_gib === null || s.vram_used_gib === undefined
                || s.vram_total_gib === null || s.vram_total_gib === undefined) return ""
            return Math.round(Number(s.vram_used_gib)) + "/" + Math.round(Number(s.vram_total_gib)) + "G"
          }
        }
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(620))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(860))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      property alias hero: hero
      property alias column: column
      property alias providerSections: providerSections
      ConfirmDialog {
        id: deleteConfirm
        anchors.fill: parent
        z: 20
        opened: root.deleteTarget !== null
        onOpenedChanged: {
          // Delete then Return removes, as in every other confirmation;
          // starting on Cancel made that Return quietly do nothing.
          selectedIndex = 1
          if (opened) forceActiveFocus()
          else root.focusKeys()
        }
        Keys.onPressed: function(event) {
          handleKey(event)
          event.accepted = true
        }
        message: !root.deleteTarget ? "" : root.deleteTarget.localModel
          ? Commons.I18n.t("agents.removeLocalModelConfirm").arg(root.deleteTarget.localModel.name || root.deleteTarget.localModel.recipe)
          : Commons.I18n.t("agents.hideProviderConfirm").arg(root.deleteTarget.providerName)
        foreground: root.foreground
        background: root.surface
        fontFamily: root.fontFamily
        onCanceled: root.deleteTarget = null
        onConfirmed: root.confirmDelete()
      }
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      reorderable: root.addStage === "" && !root.renaming
      onReorderRequested: function(dy) { root.reorderProvider(dy) }

      onMoveRequested: function(dx, dy) {
        // Naming and signing in have their own fields; there the arrows scroll.
        if (root.addStage === "" || root.addStage === "local" || root.picking) root.moveKey(dx, dy)
        else if (dy !== 0)
          panelFlick.contentY = root.clamp(panelFlick.contentY + dy * Style.space(56), 0,
                                           Math.max(0, panelFlick.contentHeight - panelFlick.height))
      }
      onDeleteRequested: root.deleteSelected()
      blocked: root.renaming || root.deleteTarget !== null
      onActivateRequested: root.activateSelection()
      onCloseRequested: {
        if (root.dragIndex >= 0) root.settleProviderDrag(true)
        else if (root.addStage !== "") root.cancelAdd()
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.refreshNow()
        else if (t === "m" || t === "M") root.toggleSwitchMode()
        else if (root.addStage === "" && t >= "1" && t <= "9" && Number(t) <= root.accountEntries.length) root.pointAt("account", Number(t) - 1)
      }

      Flickable {
        id: panelFlick
        // Reaches a little into the panel's padding on the left, with the
        // content shifted back, so the box around a lit agent mark isn't
        // clipped where it overhangs the content's edge.
        readonly property real overhang: Style.space(8)
        anchors.fill: parent
        anchors.leftMargin: -overhang
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar {
          id: panelScroll
          policy: ScrollBar.AsNeeded
        }

        Column {
          id: column
          // The overhang sits on the start side, which is the right when
          // mirrored; there the scroll bar takes the left instead.
          x: LayoutMirroring.enabled ? (panelFlick.interactive ? panelScroll.width + Style.space(6) : 0) : panelFlick.overhang
          // When the panel scrolls, the bar gets its own strip rather than
          // sitting on top of the right-aligned numbers.
          width: panelFlick.width - panelFlick.overhang - (panelFlick.interactive ? panelScroll.width + Style.space(6) : 0)
          spacing: Style.space(16)

          // ---------- Hero: agents · rotating summary · add ----------
          PanelHero {
            id: hero
            width: parent.width
            title: Commons.I18n.t("agents.title")
            meta: root.heroPhrase
            foreground: root.foreground
            fontFamily: root.fontFamily

            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: button.text
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }

            trailingControl: Component {
              Row {
                spacing: Style.space(6)
                visible: root.addButtonShown

                HeroButton {
                  visible: root.addButtonShown
                  hasCursor: root.hasKey("add")
                  onHovered: root.pointAt("add")
                  readonly property bool adding: root.addStage !== ""
                  glyph: adding ? "󰅖" : "󰐕"
                  tooltip: adding ? Commons.I18n.t("agents.backToLimits") : "Add another"
                  onClicked: adding ? root.cancelAdd() : root.addAccount()
                }
              }
            }
          }

          AddView {
            visible: root.addStage !== "" || root.blankSlate
            width: column.width
          }

          // ---------- Local Engines (toggles + actual speeds) ----------
          Column {
            visible: root.addStage === "" && root.localModelsList.length > 0
            width: column.width
            spacing: Style.space(8)

            PanelSeparator { foreground: root.foreground }

            Item {
              width: parent.width
              implicitHeight: Math.max(localHdr.implicitHeight, localHdrRight.implicitHeight)

              PanelSectionHeader {
                id: localHdr
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "Local Models"
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              Row {
                id: localHdrRight
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(10)

                TextLink {
                  visible: Number((root.localModelsState && root.localModelsState.active_count) || 0) > 0
                  anchors.verticalCenter: parent.verticalCenter
                  text: root.togglingLocalIds["__all__"] ? "Stopping…" : "Stop all"
                  tooltip: "Stop all running local models"
                  onClicked: root.stopAllLocalModels()
                }

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  visible: root.localModelsState && root.localModelsState.vram_used_gib !== null && root.localModelsState.vram_total_gib !== null
                  text: {
                    var s = root.localModelsState
                    if (!s || s.vram_used_gib === null || s.vram_used_gib === undefined) return ""
                    var out = "VRAM " + s.vram_used_gib + "/" + s.vram_total_gib + "G"
                    if (s.ram_used_gib !== null && s.ram_used_gib !== undefined) {
                      out += " · RAM " + s.ram_used_gib + "/" + s.ram_total_gib + "G"
                    }
                    return out
                  }
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }
            }

            Repeater {
              model: root.localModelsList

              Rectangle {
                id: lmCard
                required property var modelData
                readonly property bool isUp: modelData.status === "running" || modelData.status === "asleep" || modelData.status === "loading"
                readonly property bool isBusyAction: !!root.togglingLocalIds[modelData.id] || !!root.togglingLocalIds["__all__"] || modelData.status === "loading" || modelData.status === "stopping"
                readonly property bool cfgOpen: !!root.expandedConfigIds[modelData.id]
                readonly property int draftParallel: (root.draftConfigs[modelData.id] && root.draftConfigs[modelData.id].parallel) || Number(modelData.cfg_parallel || 4)
                readonly property int draftContext: (root.draftConfigs[modelData.id] && root.draftConfigs[modelData.id].context) || Number(modelData.cfg_context || 262144)
                readonly property real savedVramGib: Number(modelData.cfg_vram_gib !== null && modelData.cfg_vram_gib !== undefined ? modelData.cfg_vram_gib : -1)
                readonly property real draftVramGib: (root.draftConfigs[modelData.id] && root.draftConfigs[modelData.id].vram !== undefined)
                  ? Number(root.draftConfigs[modelData.id].vram)
                  : lmCard.savedVramGib
                readonly property real estVramGib: {
                  var cbase = Number(modelData.calib_base_gib || 0)
                  var cppt = Number(modelData.calib_pool_per_128k_gib || 0)
                  var base = (cbase > 0 && cppt > 0) ? cbase : Number(modelData.weights_gib || 18)
                  var kv128 = (cbase > 0 && cppt > 0) ? cppt : Number(modelData.kv_gib_128k || 2.0)
                  var scale = Math.max(0.0625, draftContext / 131072.0)
                  var extraSlots = Math.max(0, draftParallel - 1)
                  var kv = modelData.kv_shared
                    ? (kv128 * scale + (String(modelData.engine || "") === "maya"
                        ? kv128 * scale * Number(modelData.kv_extra_factor || 0.25) * extraSlots
                        : 0.2 * extraSlots))
                    : kv128 * scale * Math.max(1, draftParallel)
                  return Math.round((base + kv) * 10) / 10
                }
                readonly property real totalVramGib: Number((root.localModelsState && root.localModelsState.vram_total_gib) || 95.6)
                readonly property bool cfgDirty: draftParallel !== Number(modelData.cfg_parallel || 4) || draftContext !== Number(modelData.cfg_context || 262144) || draftVramGib !== savedVramGib
                readonly property bool vramOnlyDirty: draftVramGib !== savedVramGib
                  && draftParallel === Number(modelData.cfg_parallel || 4)
                  && draftContext === Number(modelData.cfg_context || 262144)
                readonly property bool isBasalt: String(modelData.engine || "") === "basalt"
                readonly property bool showActualVram: isUp && modelData.actual_vram_gib !== null && modelData.actual_vram_gib !== undefined
                readonly property real displayVramGib: showActualVram && !cfgDirty
                  ? Number(modelData.actual_vram_gib)
                  : (draftVramGib > 0 ? Math.min(estVramGib, draftVramGib) : estVramGib)
                readonly property string vramLabel: showActualVram
                  ? ("Actual VRAM: " + Number(modelData.actual_vram_gib).toFixed(1)
                     + (cfgDirty ? "  ·  draft " + draftParallel + "×" + (draftContext >= 1048576 ? "1M" : Math.round(draftContext / 1024) + "k") + ": " + displayVramGib.toFixed(1) : "")
                     + " / " + totalVramGib.toFixed(1) + " GiB")
                  : ("Est. VRAM: " + displayVramGib.toFixed(1) + " / " + totalVramGib.toFixed(1) + " GiB")

                width: column.width
                implicitHeight: lmCardCol.implicitHeight + Style.space(14)
                radius: Style.cornerRadius
                color: isUp ? root.alpha(Commons.Color.accent, 0.08) : root.alpha(root.foreground, 0.03)
                border.width: 1
                border.color: modelData.busy
                  ? root.alpha(Commons.Color.accent, 0.45)
                  : (isUp ? root.alpha(Commons.Color.accent, 0.22) : root.alpha(root.foreground, 0.08))

                Column {
                  id: lmCardCol
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(10)
                  spacing: Style.space(4)

                  Item {
                    width: parent.width
                    implicitHeight: Math.max(lmToggleBtn.implicitHeight, lmTitleRow.implicitHeight)

                    Item {
                      id: lmTitleRow
                      anchors.left: parent.left
                      anchors.right: lmCfgBtn.visible ? lmCfgBtn.left : lmToggleBtn.left
                      anchors.rightMargin: Style.space(8)
                      anchors.verticalCenter: parent.verticalCenter
                      implicitHeight: Math.max(lmDot.height, lmNameText.implicitHeight, lmMetaText.implicitHeight)
                      clip: true

                      Rectangle {
                        id: lmDot
                        width: Style.space(6)
                        height: width
                        radius: width / 2
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        color: modelData.status === "running"
                          ? (modelData.busy ? Commons.Color.accent : "#74c7ec")
                          : (lmCard.isBusyAction || modelData.status === "asleep"
                             ? "#f9e2af"
                             : root.alpha(root.foreground, 0.28))
                      }

                      Text {
                        id: lmNameText
                        textFormat: Text.PlainText
                        anchors.left: lmDot.right
                        anchors.leftMargin: Style.space(7)
                        anchors.verticalCenter: parent.verticalCenter
                        text: String(modelData.name || modelData.id)
                        width: Math.min(implicitWidth, Math.max(0, lmTitleRow.width - lmDot.width - lmMetaText.implicitWidth - Style.space(14)))
                        elide: Text.ElideRight
                        color: lmCard.isUp ? root.foreground : root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        font.bold: lmCard.isUp
                      }

                      Text {
                        id: lmMetaText
                        textFormat: Text.PlainText
                        anchors.left: lmNameText.right
                        anchors.leftMargin: Style.space(7)
                        anchors.verticalCenter: parent.verticalCenter
                        text: {
                          var parts = [":" + modelData.port]
                          if (lmCard.isUp && modelData.context > 0) parts.push(Math.round(modelData.context / 1024) + "k")
                          if (lmCard.isUp && modelData.kv) parts.push(modelData.kv)
                          return parts.join(" · ")
                        }
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }

                    Rectangle {
                      id: lmCfgBtn
                      visible: !!modelData.configurable
                      anchors.right: lmToggleBtn.left
                      anchors.rightMargin: Style.space(6)
                      anchors.verticalCenter: parent.verticalCenter
                      implicitWidth: Style.space(22)
                      implicitHeight: Style.space(22)
                      radius: height / 2
                      color: lmCard.cfgOpen
                        ? root.alpha(Commons.Color.accent, 0.22)
                        : root.alpha(root.foreground, lmCfgMouse.containsMouse ? 0.14 : 0.06)
                      border.width: 1
                      border.color: lmCard.cfgOpen
                        ? root.alpha(Commons.Color.accent, 0.45)
                        : root.alpha(root.foreground, 0.12)

                      Text {
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: "󰒓"
                        color: lmCard.cfgOpen ? Commons.Color.accent : root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }

                      MouseArea {
                        id: lmCfgMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                          if (!lmCard.cfgOpen) {
                            root.setDraftConfig(modelData.id, Number(modelData.cfg_parallel || 4), Number(modelData.cfg_context || 262144), Number(modelData.cfg_vram_gib || -1))
                          }
                          root.toggleConfigDrawer(modelData.id)
                        }
                      }
                    }

                    Rectangle {
                      id: lmToggleBtn
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      implicitWidth: lmToggleRow.implicitWidth + Style.space(14)
                      implicitHeight: Style.space(22)
                      radius: height / 2
                      color: lmCard.isBusyAction
                        ? root.alpha(root.foreground, 0.08)
                        : (lmCard.isUp
                           ? root.alpha(root.foreground, lmToggleMouse.containsMouse ? 0.16 : 0.09)
                           : root.alpha(Commons.Color.accent, lmToggleMouse.containsMouse ? 0.28 : 0.16))
                      border.width: 1
                      border.color: lmCard.isUp
                        ? root.alpha(root.foreground, 0.14)
                        : root.alpha(Commons.Color.accent, 0.35)

                      Row {
                        id: lmToggleRow
                        anchors.centerIn: parent
                        spacing: Style.space(4)

                        Text {
                          textFormat: Text.PlainText
                          anchors.verticalCenter: parent.verticalCenter
                          text: lmCard.isBusyAction ? "󰔟" : (lmCard.isUp ? "󰏤" : "󰐊")
                          color: lmCard.isUp ? root.foreground : Commons.Color.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }

                        Text {
                          textFormat: Text.PlainText
                          anchors.verticalCenter: parent.verticalCenter
                          text: lmCard.isBusyAction ? "…" : (lmCard.isUp ? "Stop" : "Start")
                          color: lmCard.isUp ? root.foreground : Commons.Color.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          font.bold: true
                        }
                      }

                      MouseArea {
                        id: lmToggleMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: !lmCard.isBusyAction
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                        onClicked: root.toggleLocalModel(modelData.id)
                      }
                    }
                  }

                  Item {
                    width: parent.width
                    implicitHeight: lmSubLeft.implicitHeight

                    Text {
                      id: lmSubLeft
                      anchors.left: parent.left
                      anchors.right: lmSubRight.visible ? lmSubRight.left : parent.right
                      anchors.rightMargin: lmSubRight.visible ? Style.space(8) : 0
                      leftPadding: Style.space(13)
                      textFormat: Text.PlainText
                      color: modelData.error ? root.urgent : (lmCard.isUp ? root.foreground : root.dim)
                      opacity: modelData.error ? 1.0 : (lmCard.isUp ? 0.85 : 0.8)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                      text: {
                        if (modelData.error) return String(modelData.error)
                        if (modelData.status === "loading" || root.togglingLocalIds[modelData.id]) {
                          return lmCard.isUp ? "stopping…" : "starting & loading weights…"
                        }
                        if (modelData.status === "stopping") return "stopping…"
                        var hasSpd = (modelData.prefill_tps && modelData.prefill_tps > 0) || (modelData.decode_tps && modelData.decode_tps > 0)
                        var spd = hasSpd ? (root.fmtTps(modelData.prefill_tps) + "↑ " + root.fmtTps(modelData.decode_tps) + "↓ tok/s") : ""
                        if (modelData.status === "running" || modelData.status === "asleep") {
                          var stateTxt = modelData.busy ? (modelData.phase || "active") : modelData.status
                          return spd ? (stateTxt + " · " + spd) : stateTxt
                        }
                        return spd ? ("stopped · last " + spd) : "stopped"
                      }
                    }

                    Text {
                      id: lmSubRight
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      textFormat: Text.PlainText
                      visible: lmCard.isUp && Number(modelData.total_tokens || 0) > 0
                      text: root.fmtTokens(modelData.total_tokens)
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }

                  // ---------- Per-model Configurator Drawer ----------
                  Column {
                    id: lmCfgDrawer
                    visible: lmCard.cfgOpen
                    width: parent.width
                    topPadding: Style.space(6)
                    spacing: Style.space(7)

                    Rectangle {
                      width: parent.width
                      height: 1
                      color: root.alpha(root.foreground, 0.08)
                    }

                    // Parallel sessions selector
                    Row {
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        topPadding: Style.space(3)
                        width: Style.space(64)
                        textFormat: Text.PlainText
                        text: "Parallel"
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }

                      Flow {
                        width: parent.width - Style.space(70)
                        spacing: Style.space(5)

                        Repeater {
                          model: [1, 2, 4, 6, 8, 12, 16, 24, 32, 48, 64].filter(function(n) { return n <= Number(lmCard.modelData.max_parallel || 8) })

                          Rectangle {
                            required property int modelData
                            readonly property bool selected: lmCard.draftParallel === modelData
                            implicitWidth: pLbl.implicitWidth + Style.space(12)
                            implicitHeight: Style.space(20)
                            radius: height / 2
                            color: selected ? root.alpha(Commons.Color.accent, 0.24) : root.alpha(root.foreground, pMouse.containsMouse ? 0.12 : 0.05)
                            border.width: 1
                            border.color: selected ? root.alpha(Commons.Color.accent, 0.55) : root.alpha(root.foreground, 0.10)

                            Text {
                              id: pLbl
                              anchors.centerIn: parent
                              textFormat: Text.PlainText
                              text: String(parent.modelData)
                              color: parent.selected ? Commons.Color.accent : root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: parent.selected
                            }

                            MouseArea {
                              id: pMouse
                              anchors.fill: parent
                              hoverEnabled: true
                              cursorShape: Qt.PointingHandCursor
                              onClicked: root.setDraftConfig(lmCard.modelData.id, parent.modelData, lmCard.draftContext, lmCard.draftVramGib)
                            }
                          }
                        }
                      }
                    }

                    // Context size selector
                    Row {
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        topPadding: Style.space(3)
                        width: Style.space(64)
                        textFormat: Text.PlainText
                        text: "Context"
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }

                      Flow {
                        width: parent.width - Style.space(70)
                        spacing: Style.space(5)

                        Repeater {
                          model: [16384, 32768, 65536, 131072, 262144, 524288, 1048576].filter(function(c) { return c <= Number(lmCard.modelData.max_context || 262144) })

                          Rectangle {
                            required property int modelData
                            readonly property bool selected: lmCard.draftContext === modelData
                            implicitWidth: cLbl.implicitWidth + Style.space(10)
                            implicitHeight: Style.space(20)
                            radius: height / 2
                            color: selected ? root.alpha(Commons.Color.accent, 0.24) : root.alpha(root.foreground, cMouse.containsMouse ? 0.12 : 0.05)
                            border.width: 1
                            border.color: selected ? root.alpha(Commons.Color.accent, 0.55) : root.alpha(root.foreground, 0.10)

                            Text {
                              id: cLbl
                              anchors.centerIn: parent
                              textFormat: Text.PlainText
                              text: parent.modelData >= 1048576 ? "1M" : Math.round(parent.modelData / 1024) + "k"
                              color: parent.selected ? Commons.Color.accent : root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: parent.selected
                            }

                            MouseArea {
                              id: cMouse
                              anchors.fill: parent
                              hoverEnabled: true
                              cursorShape: Qt.PointingHandCursor
                              onClicked: root.setDraftConfig(lmCard.modelData.id, lmCard.draftParallel, parent.modelData, lmCard.draftVramGib)
                            }
                          }
                        }
                      }
                    }

                    // VRAM cap slider (basalt: --vram-reserve-mib + live POST /v1/vram)
                    Row {
                      visible: lmCard.isBasalt
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Style.space(64)
                        textFormat: Text.PlainText
                        text: "VRAM cap"
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }

                      Rectangle {
                        id: vramAutoChip
                        anchors.verticalCenter: parent.verticalCenter
                        readonly property bool selected: lmCard.draftVramGib <= 0
                        implicitWidth: vramAutoLbl.implicitWidth + Style.space(12)
                        implicitHeight: Style.space(20)
                        radius: height / 2
                        color: selected ? root.alpha(Commons.Color.accent, 0.24) : root.alpha(root.foreground, vramAutoMouse.containsMouse ? 0.12 : 0.05)
                        border.width: 1
                        border.color: selected ? root.alpha(Commons.Color.accent, 0.55) : root.alpha(root.foreground, 0.10)

                        Text {
                          id: vramAutoLbl
                          anchors.centerIn: parent
                          textFormat: Text.PlainText
                          text: "Auto"
                          color: parent.selected ? Commons.Color.accent : root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          font.bold: parent.selected
                        }

                        MouseArea {
                          id: vramAutoMouse
                          anchors.fill: parent
                          hoverEnabled: true
                          cursorShape: Qt.PointingHandCursor
                          onClicked: root.setDraftConfig(lmCard.modelData.id, lmCard.draftParallel, lmCard.draftContext, -1)
                        }
                      }

                      Rectangle {
                        id: vramManualChip
                        anchors.verticalCenter: parent.verticalCenter
                        readonly property bool selected: lmCard.draftVramGib > 0
                        implicitWidth: vramManualLbl.implicitWidth + Style.space(12)
                        implicitHeight: Style.space(20)
                        radius: height / 2
                        color: selected ? root.alpha(Commons.Color.accent, 0.24) : root.alpha(root.foreground, vramManualMouse.containsMouse ? 0.12 : 0.05)
                        border.width: 1
                        border.color: selected ? root.alpha(Commons.Color.accent, 0.55) : root.alpha(root.foreground, 0.10)

                        Text {
                          id: vramManualLbl
                          anchors.centerIn: parent
                          textFormat: Text.PlainText
                          text: "Manual"
                          color: parent.selected ? Commons.Color.accent : root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          font.bold: parent.selected
                        }

                        MouseArea {
                          id: vramManualMouse
                          anchors.fill: parent
                          hoverEnabled: true
                          cursorShape: Qt.PointingHandCursor
                          onClicked: {
                            if (!parent.selected) {
                              var def = lmCard.savedVramGib > 0 ? lmCard.savedVramGib : Math.round(lmCard.totalVramGib / 2)
                              root.setDraftConfig(lmCard.modelData.id, lmCard.draftParallel, lmCard.draftContext, def)
                            }
                          }
                        }
                      }

                      Rectangle {
                        id: vramTrack
                        visible: lmCard.draftVramGib > 0
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(Style.space(120), parent.width - Style.space(64) - vramAutoChip.implicitWidth - vramManualChip.implicitWidth - vramCapLbl.implicitWidth - Style.space(36))
                        height: Style.space(20)
                        radius: height / 2
                        color: root.alpha(root.foreground, 0.10)
                        readonly property real minGib: 16
                        readonly property real maxGib: Math.max(17, Math.floor(lmCard.totalVramGib))
                        readonly property real curGib: Math.min(Math.max(minGib, lmCard.draftVramGib), maxGib)
                        readonly property real frac: (curGib - minGib) / (maxGib - minGib)
                        function setFromX(px) {
                          var f = Math.min(1, Math.max(0, px / Math.max(1, width)))
                          var gib = Math.round(minGib + f * (maxGib - minGib))
                          root.setDraftConfig(lmCard.modelData.id, lmCard.draftParallel, lmCard.draftContext, gib)
                        }

                        Rectangle {
                          width: Math.max(Style.space(6), parent.width * parent.frac)
                          height: parent.height
                          radius: parent.radius
                          color: Commons.Color.accent
                          Behavior on width { NumberAnimation { duration: 90 } }
                        }

                        Rectangle {
                          x: Math.min(vramTrack.width - width, Math.max(0, vramTrack.width * vramTrack.frac - width / 2))
                          anchors.verticalCenter: parent.verticalCenter
                          width: Style.space(12)
                          height: Style.space(12)
                          radius: width / 2
                          color: Commons.Color.accent
                          border.width: 1
                          border.color: root.alpha(root.foreground, 0.35)
                          Behavior on x {
                            enabled: !vramDragMouse.drag.active
                            NumberAnimation { duration: 90 }
                          }
                        }

                        MouseArea {
                          id: vramDragMouse
                          anchors.fill: parent
                          hoverEnabled: true
                          cursorShape: Qt.PointingHandCursor
                          onPressed: vramTrack.setFromX(mouse.x)
                          onPositionChanged: if (pressed) vramTrack.setFromX(mouse.x)
                        }
                      }

                      Text {
                        id: vramCapLbl
                        anchors.verticalCenter: parent.verticalCenter
                        textFormat: Text.PlainText
                        text: lmCard.draftVramGib > 0 ? lmCard.draftVramGib + " GiB · rest offloads" : "uses what it needs"
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }

                    // Sliding VRAM estimate bar
                    Column {
                      width: parent.width
                      spacing: Style.space(3)

                      Item {
                        width: parent.width
                        implicitHeight: vramEstLbl.implicitHeight

                        Text {
                          id: vramEstLbl
                          anchors.left: parent.left
                          textFormat: Text.PlainText
                          text: lmCard.vramLabel
                          color: lmCard.displayVramGib > lmCard.totalVramGib * 0.90 ? root.urgent : (lmCard.displayVramGib > lmCard.totalVramGib * 0.70 ? "#f9e2af" : root.foreground)
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }

                        Text {
                          anchors.right: parent.right
                          textFormat: Text.PlainText
                          text: modelData.kv_shared ? "shared KV pool" : "per-slot KV"
                          color: root.dim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }
                      }

                      Rectangle {
                        width: parent.width
                        height: Style.space(6)
                        radius: height / 2
                        color: root.alpha(root.foreground, 0.10)
                        clip: true

                        Rectangle {
                          height: parent.height
                          radius: height / 2
                          width: Math.max(Style.space(4), parent.width * Math.min(1.0, lmCard.displayVramGib / Math.max(1.0, lmCard.totalVramGib)))
                          color: lmCard.displayVramGib > lmCard.totalVramGib * 0.90
                            ? root.urgent
                            : (lmCard.displayVramGib > lmCard.totalVramGib * 0.70 ? "#f9e2af" : Commons.Color.accent)
                          Behavior on width { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                          Behavior on color { ColorAnimation { duration: 140 } }
                        }

                        Rectangle {
                          visible: lmCard.savedVramGib > 0 && lmCard.savedVramGib < lmCard.totalVramGib
                          x: Math.min(parent.width - 2, parent.width * Math.min(1.0, lmCard.savedVramGib / Math.max(1.0, lmCard.totalVramGib)))
                          width: 2
                          height: parent.height
                          radius: 1
                          color: root.foreground
                          opacity: 0.8
                        }
                      }
                    }

                    // Per-session speed breakdown
                    Column {
                      visible: Array.isArray(modelData.session_speeds) && modelData.session_speeds.length > 0
                      width: parent.width
                      spacing: Style.space(4)

                      Text {
                        textFormat: Text.PlainText
                        text: "Session speeds"
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }

                      Flow {
                        width: parent.width
                        spacing: Style.space(5)

                        Repeater {
                          model: Array.isArray(modelData.session_speeds) ? modelData.session_speeds : []

                          Rectangle {
                            required property var modelData
                            readonly property bool isActiveSlot: !!modelData.active
                            implicitWidth: sessLbl.implicitWidth + Style.space(10)
                            implicitHeight: Style.space(18)
                            radius: Style.space(4)
                            color: isActiveSlot ? root.alpha(Commons.Color.accent, 0.16) : root.alpha(root.foreground, 0.05)
                            border.width: 1
                            border.color: isActiveSlot ? root.alpha(Commons.Color.accent, 0.40) : root.alpha(root.foreground, 0.10)

                            Text {
                              id: sessLbl
                              anchors.centerIn: parent
                              textFormat: Text.PlainText
                              text: {
                                var parts = ["s" + parent.modelData.slot]
                                if (parent.modelData.decode_tps !== null && parent.modelData.decode_tps !== undefined) {
                                  parts.push(root.fmtTps(parent.modelData.decode_tps) + "↓")
                                }
                                if (parent.modelData.prefill_tps !== null && parent.modelData.prefill_tps !== undefined) {
                                  parts.push(root.fmtTps(parent.modelData.prefill_tps) + "↑")
                                }
                                if (parts.length === 1) parts.push(parent.isActiveSlot ? "active" : "idle")
                                return parts.join(" ")
                              }
                              color: parent.isActiveSlot ? Commons.Color.accent : root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }
                        }
                      }
                    }

                    // Apply / Save & Restart row
                    Item {
                      width: parent.width
                      implicitHeight: applyBtn.implicitHeight

                      Text {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        textFormat: Text.PlainText
                        text: "Saved: " + Number(modelData.cfg_parallel || 4) + "× " + (Number(modelData.cfg_context || 262144) >= 1048576 ? "1M" : Math.round(Number(modelData.cfg_context || 262144) / 1024) + "k")
                          + (Number(modelData.cfg_vram_gib || 0) > 0 ? " · cap " + Number(modelData.cfg_vram_gib) + "G" : "")
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }

                      Text {
                        anchors.right: applyBtn.left
                        anchors.rightMargin: Style.space(8)
                        anchors.verticalCenter: parent.verticalCenter
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        width: Math.max(0, parent.width - Style.space(170))
                        text: root.vramNotes[modelData.id] || ""
                        visible: (root.vramNotes[modelData.id] || "") !== ""
                        color: String(root.vramNotes[modelData.id] || "").indexOf("saved") === 0 ? "#f9e2af" : "#74c7ec"
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }

                      Rectangle {
                        id: applyBtn
                        anchors.right: parent.right
                        implicitWidth: applyLbl.implicitWidth + Style.space(16)
                        implicitHeight: Style.space(22)
                        radius: height / 2
                        opacity: lmCard.cfgDirty && !lmCard.isBusyAction ? 1.0 : 0.45
                        color: root.alpha(Commons.Color.accent, applyMouse.containsMouse && lmCard.cfgDirty ? 0.30 : 0.18)
                        border.width: 1
                        border.color: root.alpha(Commons.Color.accent, 0.45)

                        Text {
                          id: applyLbl
                          anchors.centerIn: parent
                          textFormat: Text.PlainText
                          text: lmCard.isBusyAction ? "Applying…" : (lmCard.isUp ? (lmCard.vramOnlyDirty ? "Apply (live)" : "Apply & Restart") : "Save")
                          color: Commons.Color.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          font.bold: true
                        }

                        MouseArea {
                          id: applyMouse
                          anchors.fill: parent
                          hoverEnabled: true
                          enabled: lmCard.cfgDirty && !lmCard.isBusyAction
                          cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                          onClicked: {
                            var vramOnly = lmCard.vramOnlyDirty
                            root.configureLocalModel(modelData.id, lmCard.draftParallel, lmCard.draftContext, lmCard.draftVramGib, lmCard.isUp && !vramOnly)
                            if (vramOnly && lmCard.isUp && lmCard.isBasalt) {
                              var reserve = lmCard.draftVramGib > 0
                                ? Math.max(320, Math.round(lmCard.totalVramGib * 1024) - Math.round(lmCard.draftVramGib) * 1024)
                                : null
                              root.postVramLive(Number(modelData.port), reserve, function(code) {
                                root.setVramNote(modelData.id,
                                  code === 200 ? "live: new cap in effect"
                                  : (code === 202 ? "live: queued after current request"
                                  : (code === 400 || code === 0 ? "saved · takes effect on next start" : "saved · live resize refused (" + code + ")")))
                              })
                            } else if (vramOnly && lmCard.isUp) {
                              root.setVramNote(modelData.id, "saved · takes effect on next start")
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }

          Repeater {
            id: providerSections
            model: root.addStage === "" ? root.providers.filter(function(p) { return !p.localModel }) : []

            ProviderSection {
              required property var modelData
              required property int index
              width: column.width
              provider: modelData
              providerIndex: index
            }
          }

          // ---------- Make something ----------
          PanelSeparator {
            visible: root.addStage === "" && !root.blankSlate
            foreground: root.foreground
          }

          Column {
            visible: root.addStage === "" && !root.blankSlate
            width: parent.width
            spacing: Style.space(12)

            PanelSectionHeader {
              text: Commons.I18n.t("agents.makeSomethingCool")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Row {
              id: tileRow
              width: parent.width
              spacing: Style.space(10)

              Repeater {
                model: root.starterPrompts

                StarterTile {
                  required property var modelData
                  required property int index
                  hasCursor: root.hasKey("starter", index)
                  onHovered: root.pointAt("starter", index)
                  width: (tileRow.width - tileRow.spacing * 2) / 3
                  glyph: modelData.glyph
                  title: modelData.label
                  onClicked: root.startPrompt(modelData.prompt)
                }
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: text !== ""
            width: parent.width
            topPadding: Style.space(2)
            text: root.footerText()
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
          }
        }
      }
    }
  }

  // Adding a subscription, in place of the list: pick, name, sign in.
  component AddView: Column {
    id: add
    spacing: Style.space(14)

    PanelSeparator { foreground: root.foreground }

    Text {
      visible: root.blankSlate && root.picking
      width: parent.width
      text: "Sign in to track usage and limits."
      textFormat: Text.PlainText
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }

    // Pick: each agent by a large mark over its name, three across.
    Row {
      id: choiceRow
      visible: root.picking
      width: parent.width
      spacing: Style.space(10)

      Repeater {
        model: root.picking ? root.addProviders : []

        Item {
          id: choice
          required property var modelData
          required property int index
          readonly property string state: root.addChecks[modelData.providerId] || ""
          readonly property bool local: modelData.providerId === "local"
          readonly property bool available: local ? root.localAddRecipes.length > 0 : state === "first" || state === "additional"
          // Local AI stays offered once everything that fits is installed,
          // greyed out and saying so.
          opacity: local && !available ? 0.4 : 1
          readonly property bool hasCursor: root.hasKey("choice", index)
          width: (choiceRow.width - choiceRow.spacing * (root.addProviders.length - 1)) / root.addProviders.length
          implicitHeight: choiceBody.implicitHeight + Style.space(16)
          onHasCursorChanged: if (hasCursor) root.revealItem(choice)

          Column {
            id: choiceBody
            anchors.centerIn: parent
            spacing: Style.space(10)

            ProviderIcon {
              anchors.horizontalCenter: parent.horizontalCenter
              provider: choice.modelData
              size: Style.font.display * 1.6
              scale: choice.hasCursor ? 1.08 : 1.0
              Behavior on scale { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutQuad } }
            }

            Text {
              anchors.horizontalCenter: parent.horizontalCenter
              textFormat: Text.PlainText
              text: choice.modelData.providerName
              color: choice.hasCursor ? Commons.Color.accent : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
            }
          }

          MouseArea {
            id: choiceMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: choice.available ? Qt.PointingHandCursor : Qt.ArrowCursor
            onEntered: root.pointAt("choice", choice.index)
            onClicked: root.chooseAddProvider(choice.modelData.providerId)
          }

          PanelToolTip {
            visible: choice.local && !choice.available && choiceMouse.containsMouse
            text: "All local models installed"
          }
        }
      }
    }

    // Local AI: the curated recipes that fit this machine, one per row.
    Column {
      visible: root.addStage === "local"
      width: parent.width
      spacing: Style.space(14)

      Repeater {
        model: root.addStage === "local" ? root.localAddRecipes : []

        Item {
          id: recipeRow
          required property var modelData
          required property int index
          readonly property bool hasCursor: root.hasKey("localAdd", index)
          width: parent.width
          implicitHeight: Math.max(recipeMark.height, recipeBody.implicitHeight)
          onHasCursorChanged: if (hasCursor) root.revealItem(recipeRow)

          // The mark sits beside the name and details together, centred on
          // both, and only it is lit, as on an agent's line.
          CursorSurface {
            anchors.fill: recipeMark
            anchors.margins: -Style.space(5)
            z: -1
            hasCursor: recipeRow.hasCursor
            foreground: root.foreground
          }

          ProviderIcon {
            id: recipeMark
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            // As tall as the name and details, so the lit box frames both.
            size: Math.max(Style.font.heading, recipeBody.implicitHeight - Style.space(10))
            provider: ({ providerId: String(recipeRow.modelData.vendor || "local") })
          }

          Column {
            id: recipeBody
            anchors.left: recipeMark.right
            anchors.leftMargin: Style.space(10)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            Item {
              width: parent.width
              implicitHeight: recipeName.implicitHeight

              Text {
                id: recipeName
                anchors.left: parent.left
                textFormat: Text.PlainText
                text: String(recipeRow.modelData.name || recipeRow.modelData.id)
                color: recipeRow.hasCursor ? Commons.Color.accent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }

              Text {
                anchors.left: recipeName.right
                anchors.leftMargin: Style.space(8)
                anchors.baseline: recipeName.baseline
                visible: recipeRow.modelData.best === true
                textFormat: Text.PlainText
                text: Commons.I18n.t("localModels.recommended")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            // Measured on this machine class, so the speed holds here; a
            // fact the catalog doesn't have is left out.
            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.recipeFacts(recipeRow.modelData)
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onEntered: root.pointAt("localAdd", recipeRow.index)
            onClicked: root.setUpLocal(recipeRow.modelData)
          }
        }
      }
    }

    // Name: a second account needs telling apart from the first.
    Column {
      visible: root.addStage === "name"
      width: parent.width
      spacing: Style.space(10)

      Text {
        width: parent.width
        text: Commons.I18n.t("agents.nameAccount")
        textFormat: Text.PlainText
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      TextField {
        id: addNameField
        width: parent.width
        placeholderText: Commons.I18n.t("agents.placeholderWork")
        foreground: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        onVisibleChanged: if (visible) { text = ""; forceActiveFocus() }
        onAccepted: root.startAdd(text.trim())
        Keys.onEscapePressed: function(event) { root.cancelAdd(); event.accepted = true }
      }
    }

    // Running: what's happening, and whatever the sign-in needs from you.
    Column {
      visible: root.addStage === "running"
      width: parent.width
      spacing: Style.space(12)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.addStatus
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.WordWrap
      }

      Column {
        visible: root.addCode !== ""
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: Commons.I18n.t("agents.confirmCode")
          textFormat: Text.PlainText
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          textFormat: Text.PlainText
          text: root.addCode
          color: Commons.Color.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.display
          font.bold: true
          font.letterSpacing: 2
        }
      }

      Column {
        visible: root.addNeedsPaste
        width: parent.width
        spacing: Style.space(6)

        Text {
          width: parent.width
          text: Commons.I18n.t("agents.pasteCode")
          textFormat: Text.PlainText
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        TextField {
          id: pasteField
          width: parent.width
          placeholderText: Commons.I18n.t("agents.placeholderCode")
          foreground: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          onAccepted: { root.submitPaste(text); text = "" }
          Keys.onEscapePressed: function(event) { root.cancelAdd(); event.accepted = true }
        }
      }

      TextLink {
        visible: root.addUrl !== ""
        text: Commons.I18n.t("agents.reopenSignIn")
        onClicked: root.reopenSignIn()
      }
    }

    // Done or failed.
    Text {
      visible: root.addStage === "done" || root.addStage === "error"
      width: parent.width
      textFormat: Text.PlainText
      text: root.addResult
      color: root.addStage === "error" ? root.urgent : root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.WordWrap
    }
  }

  // One provider: its mark, name, and plan, then its limits — or, with
  // several accounts, each account's name, state, and limits in turn. A
  // prepaid provider shows its balance instead.
  component ProviderSection: Column {
    id: section
    property var provider: null
    property int providerIndex: -1
    readonly property var model: provider ? (provider.localModel || null) : null
    readonly property bool loading: !!model && model.unit === "activating"
    readonly property bool running: !!model && model.unit === "active"
    readonly property bool stopping: !!model && model.unit === "deactivating"
    // Removing stops it first, then deletes its weights; one bar covers both.
    readonly property bool removing: !!model && model.unit === "removing"
    // When a start or stop ends, its bar fills to the end before the row
    // changes over to memory (or goes), rather than vanishing near 90%.
    property string finishing: ""
    readonly property bool loadingShown: loading || finishing === "loading"
    readonly property bool stoppingShown: stopping || finishing === "stopping"
    onLoadingChanged: if (!loading && running) { finishing = "loading"; finishTimer.restart() }
    onStoppingChanged: if (!stopping && !loading) { finishing = "stopping"; finishTimer.restart() }
    Timer {
      id: finishTimer
      interval: Style.duration(450)
      onTriggered: section.finishing = ""
    }
    readonly property real loadSeconds: model && Number(model.expected_load_seconds) > 0 ? Number(model.expected_load_seconds) : 60
    readonly property real stopSeconds: model && Number(model.expected_stop_seconds) > 0 ? Number(model.expected_stop_seconds) : 10
    readonly property real removeSeconds: model && Number(model.expected_remove_seconds) > 0 ? Number(model.expected_remove_seconds) : 10
    readonly property real phaseSeconds: removing ? removeSeconds : stopping ? stopSeconds : loadSeconds
    readonly property real elapsed: model ? Math.max(0, (root.loadNowMs - Number(model.since_ms || root.loadNowMs)) / 1000) : 0
    readonly property real memory: model && model.observed ? Number(model.observed.ram_used_gib || 0) : 0
    readonly property var accounts: root.providerAccounts(provider)
    readonly property bool multi: accounts.length > 1
    readonly property var windows: root.displayWindows(provider)
    readonly property var balance: provider ? (provider.balance || null) : null
    spacing: Style.space(16)
    readonly property bool dragged: root.dragIndex === providerIndex
    z: dragged ? 2 : 0
    opacity: dragged ? 0.9 : 1
    transform: Translate {
      y: Reorder.rowShift(section.providerIndex, root.dragIndex, root.dragTarget,
                          root.dragOffset, root.rowPitches[root.dragIndex] || 0)
      Behavior on y {
        enabled: root.dragIndex >= 0 && !section.dragged
        NumberAnimation {
          duration: Style.duration(150)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }
    }

    PanelSeparator { foreground: root.foreground }

    Item {
      id: sectionHead
      width: parent.width
      implicitHeight: Math.max(sectionMark.height, sectionName.implicitHeight)
      // Lit for the keyboard, and as the drop spot while an agent is dragged.
      readonly property bool lit: root.dragProviderId !== "" ? root.dragTarget === section.providerIndex : (root.hasKey("provider", section.providerIndex) || root.hasKey("modelHeader", section.providerIndex))
      onLitChanged: if (lit && root.dragProviderId === "") root.revealItem(sectionHead)

      // Only the mark is lit: it's the handle the agent moves by.
      CursorSurface {
        anchors.fill: sectionMark
        anchors.margins: -Style.space(5)
        z: -1
        hasCursor: sectionHead.lit
        foreground: root.foreground
      }

      ProviderIcon {
        id: sectionMark
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        provider: section.model ? ({ providerId: section.model.vendor || "ollama" }) : section.provider

        // The mark is the handle for dragging the agent up or down the page.
        MouseArea {
          anchors.fill: parent
          anchors.margins: -Style.space(4)
          hoverEnabled: true
          preventStealing: true
          cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
          onPressed: function(mouse) {
            root.beginProviderDrag(section.providerIndex, mapToItem(root.column, mouse.x, mouse.y).y)
          }
          onPositionChanged: function(mouse) {
            if (pressed) root.dragProviderOver(mapToItem(root.column, mouse.x, mouse.y).y)
          }
          onReleased: root.dropProvider()
          onCanceled: root.settleProviderDrag(true)
        }
      }

      Text {
        id: sectionName
        anchors.left: sectionMark.right
        anchors.leftMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        width: section.model ? Math.max(0, Math.min(implicitWidth, sectionHead.width - sectionMark.width - sectionPlan.implicitWidth - (localToggle.visible ? localToggle.width : 0) - (sectionLaunch.visible ? sectionLaunch.width : 0) - Style.space(40))) : implicitWidth
        elide: Text.ElideRight
        text: section.model ? (section.model.name || section.model.recipe) : section.provider ? section.provider.providerName : ""
        HoverHandler { id: localNameHover }
        PanelToolTip {
          visible: !!section.model && localNameHover.hovered
          text: section.model ? ((section.model.endpoint || "") + " · " + section.model.recipe) : ""
        }
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
      }

      // The plan reads as part of the name: Claude Code Max 20x.
      Text {
        id: sectionPlan
        anchors.left: sectionName.right
        anchors.leftMargin: Style.space(8)
        anchors.baseline: sectionName.baseline
        visible: !section.multi && text !== ""
        textFormat: Text.PlainText
        text: section.model ? "" : root.planLabel(section.provider)
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }

      UsageNote {
        anchors.left: sectionPlan.visible ? sectionPlan.right : sectionName.right
        anchors.leftMargin: Style.space(8)
        anchors.verticalCenter: sectionName.verticalCenter
        visible: !section.multi && message !== ""
        record: section.provider
      }

      PanelActionButton {
        id: localToggle
        anchors.right: sectionLaunch.visible ? sectionLaunch.left : parent.right
        anchors.rightMargin: sectionLaunch.visible ? Style.space(4) : 0
        anchors.verticalCenter: parent.verticalCenter
        visible: !!section.model && !section.stopping && !section.removing
        // Greyed out, not disabled, so the reason still shows on hover.
        readonly property bool blocked: root.localStartBlocked(section.model)
        iconText: section.running || section.loading ? "󰏤" : "󰐊"
        tooltipText: blocked ? Commons.I18n.t("localModels.notEnoughMemory")
          : section.running || section.loading ? Commons.I18n.t("localModels.stop") : Commons.I18n.t("localModels.start")
        foreground: blocked ? root.dim : root.foreground
        opacity: blocked ? 0.5 : 1
        fontFamily: root.fontFamily
        hasCursor: root.hasKey("modelToggle", section.providerIndex)
        onClicked: root.runLocalAction(section.model, "toggle")

        // The button's own tooltip follows the pointer; the keyboard cursor
        // landing on a greyed-out play says why too.
        PanelToolTip {
          visible: localToggle.blocked && localToggle.hasCursor
          text: Commons.I18n.t("localModels.notEnoughMemory")
          fontFamily: root.fontFamily
        }
      }

      // Opens the coding agent made for this subscription: Codex for OpenAI,
      // Claude Code for Anthropic.
      PanelActionButton {
        id: sectionLaunch
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        visible: section.model ? section.running : root.harnessFor(section.provider) !== ""
        iconText: "󰞷"
        tooltipText: section.model ? "Start local model" : Commons.I18n.t("agents.launchHarness").arg(section.provider ? section.provider.providerName : "")
        foreground: root.foreground
        fontFamily: root.fontFamily
        hasCursor: root.hasKey(section.model ? "modelLaunch" : "providerLaunch", section.providerIndex)
        onClicked: section.model ? root.runLocalAction(section.model, "launch") : root.launchHarness(section.provider)
      }
    }

    // Under a local model: memory while it runs, progress while it loads or
    // stops (against how long that took last time), or why it couldn't start.
    Item {
      visible: section.running || section.loadingShown || section.stoppingShown || section.removing
      width: parent.width
      implicitHeight: Math.max(localMeterTitle.implicitHeight, localMeterValue.implicitHeight)

      Text {
        id: localMeterTitle
        width: parent.width * 0.3
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: section.removing ? Commons.I18n.t("localModels.removingMeter")
          : section.loadingShown ? Commons.I18n.t("localModels.loadingMeter")
          : section.stoppingShown ? Commons.I18n.t("localModels.stoppingMeter")
          : "Memory"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Meter {
        anchors.left: localMeterTitle.right
        anchors.right: localMeterValue.left
        anchors.rightMargin: Style.space(20)
        anchors.verticalCenter: parent.verticalCenter
        value: section.finishing !== "" ? 1 : section.loading || section.stopping || section.removing ? root.phaseProgress(section.elapsed, section.phaseSeconds)
          : Number(usage.localModel.ram_total_gib) > 0 ? section.memory / Number(usage.localModel.ram_total_gib) : 0
      }
      Text {
        id: localMeterValue
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        horizontalAlignment: Text.AlignRight
        text: section.loadingShown || section.stoppingShown || section.removing ? ""
          : (Commons.I18n.formatNumber(Math.round(section.memory)) + " GiB")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }

    Text {
      visible: !!section.model && !section.running && !section.loadingShown && !section.stoppingShown && !section.removing && String(section.model.error || "") !== ""
      width: parent.width
      textFormat: Text.PlainText
      text: section.model ? String(section.model.error || "") : ""
      color: root.urgent
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.Wrap
    }

    // A sign-in to redo for a single-account provider; with several, each
    // account says so on its own line.
    TextLink {
      visible: !section.multi && root.needsSignIn(section.provider)
      picked: root.hasKey("providerSignin", section.providerIndex)
      text: Commons.I18n.t("agents.signInRequired")
      idleColor: root.urgent
      tooltip: Commons.I18n.t("agents.signInAgainProvider").arg(section.provider ? section.provider.providerName : "")
      onClicked: root.signInAgain(section.provider, null)
    }


    Column {
      visible: !section.multi && section.windows.length > 0
      width: parent.width
      spacing: Style.space(12)

      Repeater {
        model: section.multi ? [] : section.windows

        CompactLimit {
          required property var modelData
          width: section.width
          window: modelData
          stale: !!section.provider && section.provider.limitsStale === true
          fetchedAt: section.provider ? Number(section.provider.limitsFetchedAt || 0) : 0
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: text !== ""
        width: parent.width
        text: root.resetCreditsText(section.provider ? section.provider.resetCredits : null)
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    // The meter shows what is left, not what is used: a prepaid account
    // drains toward empty rather than filling toward a cap.
    Column {
      visible: !!section.balance
      width: parent.width
      spacing: Style.space(6)

      Item {
        width: parent.width
        implicitHeight: balanceTitle.implicitHeight

        Text {
          id: balanceTitle
          textFormat: Text.PlainText
          width: parent.width * 0.3
          anchors.verticalCenter: parent.verticalCenter
          text: Commons.I18n.t("agents.balance")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Meter {
          anchors.left: balanceTitle.right
          anchors.right: balanceValue.left
          anchors.rightMargin: Style.spacing.md
          anchors.verticalCenter: parent.verticalCenter
          value: section.balance && section.balance.funded > 0 ? section.balance.remaining / section.balance.funded : -1
          alarming: root.balanceAlarming(section.balance)
        }

        Text {
          id: balanceValue
          textFormat: Text.PlainText
          width: Style.space(96)
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          horizontalAlignment: Text.AlignRight
          text: section.balance ? root.formatMoney(section.balance.remaining, section.balance.currency) : ""
          color: root.balanceAlarming(section.balance) ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: text !== ""
        width: parent.width
        text: root.balanceDetailText(section.balance)
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Repeater {
      model: section.multi ? section.accounts : []

      Column {
        id: accountBlock
        required property var modelData
        required property int index
        width: section.width
        topPadding: index > 0 ? Style.space(6) : 0
        spacing: Style.space(14)

        AccountHeader {
          width: parent.width
          account: accountBlock.modelData
          owner: section.provider
          picked: root.isPicked(section.provider, accountBlock.modelData)
        }

        Column {
          width: parent.width
          spacing: Style.space(12)

          Repeater {
            model: root.displayWindows({ limits: accountBlock.modelData.limits || [] })

            CompactLimit {
              required property var modelData
              width: accountBlock.width
              window: modelData
              stale: accountBlock.modelData.stale === true
              fetchedAt: Number(accountBlock.modelData.fetchedAt || 0)
            }
          }
        }
      }
    }
  }

  // A provider's mark, falling back to the bar glyph when it ships none.
  component ProviderIcon: Item {
    id: mark
    property var provider: null
    property var candidates: root.iconCandidatesForProvider(provider, root.surface)
    property string candidatesKey: candidates.join("\n")
    property int candidateIndex: 0
    onCandidatesKeyChanged: candidateIndex = 0
    property real size: Style.font.heading

    width: size
    height: size

    Image {
      id: markImage
      anchors.fill: parent
      source: mark.candidateIndex < mark.candidates.length ? mark.candidates[mark.candidateIndex] : ""
      sourceSize.width: mark.size * 2
      sourceSize.height: mark.size * 2
      fillMode: Image.PreserveAspectFit
      // Advancing source from inside its own status change trips the
      // binding-loop detector; defer the step one tick.
      onStatusChanged: if (status === Image.Error && mark.candidateIndex < mark.candidates.length)
        Qt.callLater(function() { mark.candidateIndex++ })
    }

    Text {
      anchors.centerIn: parent
      visible: markImage.status !== Image.Ready
      textFormat: Text.PlainText
      text: button.text
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: mark.size
    }
  }

  // A starter: its glyph and what it makes, on a soft tile that warms to the
  // accent on hover.
  component StarterTile: Rectangle {
    id: tile
    signal clicked()
    signal hovered()
    property string glyph: ""
    property string title: ""
    property bool hasCursor: false
    implicitHeight: tileBody.implicitHeight + Style.space(20)
    radius: Style.cornerRadius
    color: hasCursor ? root.alpha(Commons.Color.accent, 0.14) : root.alpha(root.foreground, 0.05)
    onHasCursorChanged: if (hasCursor) root.revealItem(tile)

    Row {
      id: tileBody
      anchors.centerIn: parent
      spacing: Style.space(8)

      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: tile.glyph
        color: Commons.Color.accent
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
      }

      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: tile.title
        color: tile.hasCursor ? Commons.Color.accent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
      }
    }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: tile.hovered()
      onClicked: tile.clicked()
    }

    PanelToolTip {
      visible: tileMouse.containsMouse
      text: Commons.I18n.t("agents.startOnNew").arg(tile.title.toLowerCase())
    }
  }

  // The tinted square in the hero's corner: start an agent, add a subscription.
  component HeroButton: Rectangle {
    id: heroButton
    signal clicked()
    signal hovered()
    property string glyph: ""
    property string tooltip: ""
    property bool hasCursor: false
    implicitWidth: Style.space(34)
    implicitHeight: implicitWidth
    radius: Style.cornerRadius
    // The cursor needs more than a shade deeper to read on a tinted square.
    color: root.alpha(Commons.Color.accent, hasCursor ? 0.3 : 0.12)
    border.width: hasCursor ? Math.max(1, Style.hoverBorderWidth) : 0
    border.color: Commons.Color.accent
    onHasCursorChanged: if (hasCursor) root.revealItem(heroButton)

    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: heroButton.glyph
      color: Commons.Color.accent
      font.family: root.fontFamily
      font.pixelSize: Style.font.heading
    }

    MouseArea {
      id: heroMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: heroButton.hovered()
      onClicked: heroButton.clicked()
    }

    PanelToolTip {
      visible: heroMouse.containsMouse
      text: heroButton.tooltip
    }
  }

  // A plain-text control: dim until hovered or picked, accent when it's the
  // current choice. Stands in for bordered buttons, which pile up here.
  component TextLink: Text {
    id: link
    signal clicked()
    property bool current: false
    property bool picked: false
    property string tooltip: ""
    property color idleColor: root.dim
    readonly property bool hot: linkMouse.containsMouse || picked
    onPickedChanged: if (picked) root.revealItem(link)
    textFormat: Text.PlainText
    color: current ? Commons.Color.accent : (hot ? root.foreground : idleColor)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: current
    font.underline: hot && !current

    MouseArea {
      id: linkMouse
      anchors.fill: parent
      anchors.margins: -Style.space(4)
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: link.clicked()
    }

    PanelToolTip {
      visible: link.tooltip !== "" && linkMouse.containsMouse
      text: link.tooltip
    }
  }

  // An account's name, email and plan, with ACTIVE or a Use link on the
  // right. Clicking the name edits it in place: Enter renames, Esc or
  // clicking away leaves it as it was.
  component AccountHeader: Item {
    id: head
    property var account: ({})
    property var owner: null
    property bool picked: false
    property bool editing: false
    // The new name shows at once; the record catches up a moment later.
    property string renamedTo: ""
    readonly property bool isActive: account.active === true
    readonly property bool autoOn: root.autoSwitchFor(owner)
    // Which of the row's links the keyboard is on, when it's on this row.
    readonly property string pickedKind: picked && root.keyTarget ? root.keyTarget.kind : ""
    readonly property string label: renamedTo !== "" ? renamedTo : String(account.label || account.id || "")

    onAccountChanged: renamedTo = ""
    onEditingChanged: root.renaming = editing
    onPickedChanged: if (picked) root.revealItem(head)

    // Anywhere on the line counts, so Use can show up when it's hidden.
    HoverHandler { id: useHover }
    implicitHeight: Math.max(headText.implicitHeight, headAction.implicitHeight)

    function startRename() {
      editing = true
      nameField.text = label
      nameField.forceActiveFocus()
      nameField.selectAll()
    }

    function finishRename(save) {
      if (!editing) return
      var value = nameField.text.trim()
      editing = false
      root.focusKeys()
      if (save && value !== "" && value !== label) {
        renamedTo = value
        root.renameAccount(owner, account, value)
      }
    }

    // One line: the name, then its plan and any caveats, quieter. The
    // email is the name's tooltip.
    Item {
      id: headText
      anchors.left: parent.left
      anchors.right: headAction.left
      anchors.rightMargin: Style.spacing.sm
      implicitHeight: head.editing ? nameField.implicitHeight : nameText.implicitHeight

      Text {
        id: nameText
        textFormat: Text.PlainText
        visible: !head.editing
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, parent.width * 0.6)
        text: head.label
        color: head.picked ? Commons.Color.accent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: head.isActive
        font.underline: nameMouse.containsMouse
        elide: Text.ElideRight

        MouseArea {
          id: nameMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.IBeamCursor
          onClicked: head.startRename()
        }

        PanelToolTip {
          visible: nameMouse.containsMouse && String(head.account.email || "") !== ""
          text: String(head.account.email || "")
        }
      }

      // Bounded by the actions on the right: the plan shortens first, and the
      // Sign-in required link keeps its whole width.
      Row {
        id: detailRow
        visible: !head.editing
        anchors.left: nameText.right
        anchors.leftMargin: Style.space(8)
        anchors.verticalCenter: nameText.verticalCenter
        width: Math.max(0, parent.width - nameText.width - Style.space(8))
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          visible: text !== ""
          width: Math.max(0, Math.min(implicitWidth, detailRow.width
            - (accountNote.visible ? accountNote.implicitWidth + detailRow.spacing : 0)
            - (signInDot.visible ? signInDot.implicitWidth + detailRow.spacing : 0)
            - (signInLink.visible ? signInLink.implicitWidth + detailRow.spacing : 0)))
          elide: Text.ElideRight
          text: {
            var detail = root.accountDetail(head.account)
            return detail !== "" ? "· " + detail : ""
          }
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        UsageNote {
          id: accountNote
          record: head.account
        }

        // The dot is punctuation, not part of the link.
        Text {
          id: signInDot
          visible: root.needsSignIn(head.account)
          text: "·"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        TextLink {
          id: signInLink
          visible: root.needsSignIn(head.account)
          picked: head.pickedKind === "signin"
          text: Commons.I18n.t("agents.signInRequired")
          idleColor: root.urgent
          tooltip: Commons.I18n.t("agents.signInAgainAccount")
          onClicked: root.signInAgain(head.owner, head.account)
        }
      }

      TextField {
        id: nameField
        visible: head.editing
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        foreground: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        horizontalPadding: Style.space(4)
        verticalPadding: Style.space(1)
        onAccepted: head.finishRename(true)
        onActiveFocusChanged: if (!activeFocus) head.finishRename(false)
        Keys.onEscapePressed: function(event) {
          head.finishRename(false)
          event.accepted = true
        }
      }
    }

    Item {
      id: headAction
      anchors.right: parent.right
      anchors.top: parent.top
      implicitWidth: head.isActive ? headActive.implicitWidth : useRow.implicitWidth
      implicitHeight: head.isActive ? headActive.implicitHeight : useRow.implicitHeight

      Text {
        id: headActive
        visible: head.isActive
        anchors.right: parent.right
        text: "Active"
        textFormat: Text.PlainText
        color: Commons.Color.accent
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
      }

      // Switching now is Use. Hovering it also offers Autoswitch: move new
      // sessions over by themselves once the active account reaches the
      // threshold. While that's on it stays in view in place of Use, and
      // clicking it again goes back to only being notified.
      Row {
        id: useRow
        visible: !head.isActive
        anchors.right: parent.right
        spacing: Style.space(12)

        TextLink {
          visible: head.autoOn || useHover.hovered || head.picked
          text: "Auto-switch" + (head.pickedKind === "autoswitch" ? " ⏎" : "")
          picked: head.pickedKind === "autoswitch"
          current: head.autoOn
          tooltip: head.autoOn
            ? "Stop auto-switching"
            : ("Auto-switch at " + Commons.I18n.formatNumber(root.switchThreshold(head.owner)) + "%")
          onClicked: root.setSwitchMode(head.owner, head.autoOn ? "manual" : "auto")
        }

        // With Autoswitch on, Use waits until the line is hovered or picked.
        TextLink {
          visible: !head.autoOn || useHover.hovered || head.picked
          text: "Use" + (head.pickedKind === "account" ? " ⏎" : "")
          picked: head.pickedKind === "account"
          onClicked: root.useAccount(head.owner, head.account)
        }
      }
    }
  }

  // A mark beside the name when the numbers aren't current, with why and
  // what to do on hover.
  component UsageNote: Text {
    id: noteMark
    property var record: null
    readonly property string message: root.usageNote(record)
    visible: message !== ""
    text: "󰋽"
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption

    HoverHandler { id: noteHover }

    PanelToolTip {
      visible: noteHover.hovered && noteMark.visible
      // Capped through implicitWidth, which the tooltip centers itself by.
      implicitWidth: Math.min(implicitContentWidth + leftPadding + rightPadding, Style.space(320))
      text: noteMark.message
    }
  }

  // One line per limit window: title, meter, percentage, and reset. A
  // model-scoped allowance on the same clock ("Fable" on Weekly) is a marker
  // on this row's meter, named in the row's tooltip.
  component CompactLimit: Item {
    id: compact
    property var window: null
    // The age of numbers kept past a failed check is shown only on hover.
    property bool stale: false
    property real fetchedAt: 0
    readonly property var scoped: window && window.scoped ? window.scoped : []
    readonly property bool alarming: window && window.percent >= 0.9
    readonly property real resetMs: root.resetMsFor(window)
    implicitHeight: Math.max(compactTitle.implicitHeight, compactValue.implicitHeight)

    HoverHandler { id: compactHover }

    PanelToolTip {
      visible: compactHover.hovered && !!compact.window
      text: {
        var lines = []
        if (compact.window) {
          var windowName = root.windowDisplayTitle(compact.window.title)
          var used = Commons.I18n.formatNumber(Math.round(compact.window.percent * 100))
          lines.push(compact.resetMs > 0
            ? Commons.I18n.t("agents.windowUsedResets").arg(windowName).arg(used).arg(root.formatDuration(compact.resetMs))
            : Commons.I18n.t("agents.windowUsed").arg(windowName).arg(used))
        }
        if (compact.stale)
          lines.push(compact.fetchedAt > 0 && root.nowMs - compact.fetchedAt > 60000
            ? Commons.I18n.t("agents.lastUpdatedAgo").arg(root.formatDuration(root.nowMs - compact.fetchedAt))
            : compact.fetchedAt > 0 ? Commons.I18n.t("agents.lastUpdatedJustNow") : Commons.I18n.t("agents.lastUpdatedUnknown"))
        for (var i = 0; i < compact.scoped.length; i++)
          lines.push(root.scopedAllowanceText(compact.scoped[i], compact.window ? compact.window.title : ""))
        return lines.join("\n")
      }
    }

    Text {
      id: compactTitle
      textFormat: Text.PlainText
      width: parent.width * 0.3
      anchors.verticalCenter: parent.verticalCenter
      text: compact.window ? root.windowDisplayTitle(compact.window.title) : ""
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    Meter {
      anchors.left: compactTitle.right
      anchors.right: compactValue.left
      anchors.rightMargin: Style.space(20)
      anchors.verticalCenter: parent.verticalCenter
      value: compact.window ? compact.window.percent : -1
      alarming: compact.alarming
      markers: compact.scoped
    }

    // Sized to the widest time left ("19h 40m"), so every meter ends in the
    // same place.
    TextMetrics {
      id: compactValueMetrics
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      text: "00h 00m"
    }

    // How long until the window resets. The meter says how full it is; the
    // exact percentage is in the row's tooltip.
    Text {
      id: compactValue
      width: Math.ceil(compactValueMetrics.advanceWidth)
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      horizontalAlignment: Text.AlignRight
      text: compact.resetMs > 0 ? root.formatDuration(compact.resetMs) : ""
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // Rounded track showing the percentage of the allowance used.
  component Meter: Item {
    id: meter
    property real value: -1
    property bool alarming: false
    property real thickness: Math.max(Style.space(4), Math.round(Style.spacing.controlHeight * 0.14))

    // Other allowances on the same clock, drawn as ticks across the track.
    property var markers: []

    implicitHeight: thickness

    Rectangle {
      id: meterTrack
      anchors.fill: parent
      radius: height / 2
      color: root.track
    }

    Rectangle {
      anchors.left: meterTrack.left
      anchors.verticalCenter: meterTrack.verticalCenter
      height: meterTrack.height
      radius: meterTrack.radius
      width: meterTrack.width * root.clamp(meter.value, 0, 1)
      color: meter.alarming ? root.urgent : root.foreground

      Behavior on width {
        NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
      }
    }

    Repeater {
      model: meter.markers

      Rectangle {
        required property var modelData
        width: Math.max(2, Math.round(meter.thickness * 0.5))
        height: meter.thickness * 2.5
        radius: width / 2
        anchors.verticalCenter: meterTrack.verticalCenter
        // Explicit x doesn't mirror, so the tick measures from the end the
        // fill grows from.
        readonly property real along: root.clamp(meterTrack.width * root.clamp(Number(modelData.percent), 0, 1) - width / 2, 0, meterTrack.width - width)
        x: LayoutMirroring.enabled ? meterTrack.width - width - along : along
        color: meter.alarming ? root.urgent : root.foreground
      }
    }
  }
}
