"""Prevent global input from reappearing in automated sends."""
import re
from pathlib import Path
s=Path('Sources/Driver.swift').read_text()
# Only explicit 'Open WorkBuddy' may activate the client.
launch=s[s.index('    private func bringForward('):s.index('    func settings()')]
auto=s.replace(launch,'')
assert 'bringForward(app)' in launch
for forbidden in ('bringForward(','.activate(','.yieldActivation(','.openApplication(','.unhide(',
                  '.post(tap:', 'CGEventPost(', 'CGWarpMouseCursorPosition','NSPasteboard',
                  'kAXRaiseAction','AXUIElementCreateSystemWide','AXUIElementSetSystemWideTimeout'):
    assert forbidden not in auto,forbidden
assert 'mouseEvent(' not in auto and 'mouseEventSource:' not in auto
assert not re.search(r'\.post\s*\(',auto)
directed=re.findall(r'\.postToPid\s*\((.*?)\)',auto)
assert directed and set(directed)=={'pid'}
assert 'AXManualAccessibility' not in auto
assert auto.count('try submission.once {')==1
assert auto.count('try scopedKeys(submit,')==1 and auto.count('submit.press()')==1
assert 'if let keys {tapLocal(keys)}'in auto and 'else if submit.press()'in auto
assert 'let path=prompt==nil ? PromptPath.outside' in auto
assert '["新建任务","展开分组","原分组"].contains(action)' in auto
assert 'guard consecutive==2' in auto and 'node.bool("AXFocused")==true' in auto
assert auto.count('try withdrawOwnInput(')==1
assert auto.count('virtualKey:51,')==2
move=auto.split('private func withdrawOwnInput(',1)[1].split('private func settleHome(',1)[0]
assert move.count('try checkDraft(true)')==2 and 'try verifyGroup()'in move
submit=auto.split('func submit(pid:',1)[1]
assert 'let previousSeen = openedNew && !onOtherSpace && existing && before.userMessages==1 && before.matchedPrompt' in submit
assert 'previous:previousSeen ? previous:nil' in submit and 'try self.verifyPrevious(' in submit
assert 'if let available=try recorded()' in move and 'guard input.string("AXValue")?.utf16.elementsEqual(old.utf16)==true' in move and 'guard proof else' in move and 'try samePage(inspect())' in move
assert 'Composer.returnedText(' in move and move.count('try deleteFullSelection(')==2
assert 'priorRows.count==1' in Path('Sources/main.swift').read_text() and 'let proof=try Trace.scan(question:old' in Path('Sources/main.swift').read_text()
assert 'input.string("AXSelectedText")'in move and 'CFEqual(editor,input)'in move and 'CFEqual(submit,button)'in move
assert '.press()' not in move and 'submit.press()'not in move
assert auto.index('var ready=try fillBlank()')<auto.index('try withdrawOwnInput(')<auto.index('try submission.once {')
assert 'try verifyInput(input)' in auto
space=auto.split('private func awaitOriginalSpace(',1)[1].split('private func beginWindow()',1)[0]
for token in ('.press()', '.postToPid(', 'focusLocally()', '.set(', 'tapLocal(', 'beginWindow()', 'type('):
    assert token not in space,token
assert 'try verifyWindow()' in space and 'Background.presence(' in space
assert submit.index('try awaitOriginalSpace(') < submit.index('try beginWindow()') < submit.index('var ready=try fillBlank()')
assert 'let loadedAt=ProcessInfo.processInfo.systemUptime' in submit
fresh=submit.split('Scene.needsFreshSelection(',1)[1].split('let context = try confirmedComposer(',1)[0]
assert fresh.index('selectScene(baselineMode,on:loaded') < fresh.index('try base.selectedScene()==baselineMode') < fresh.index('selectScene(wanted,on:base')
assert 'base.idle' in fresh and 'base.hasGroup(group)' in fresh and 'try verifyGroup()' in fresh and 'type(' not in fresh
local_wait=auto.split('private func awaitSendButton(',1)[1].split('private func bindControl(',1)[0]
for token in ('.press()', '.postToPid(', 'focusLocally()', '.set(', 'tapLocal(', 'beginWindow()', 'type('):
    assert token not in local_wait,token
for token in ('try validate()', 'try verify(button)', 'try verify(editor)', 'state.hasGroup(group)',
              'CFEqual(state.send[0],button)', 'CFEqual(state.editors[0],editor)', 'state.selectedScene()',
              'utf16.elementsEqual(text.utf16)', 'sceneHit(button,at:point)', 'front != pid', 'try wait('):
    assert token in local_wait,token
assert auto.count('try awaitSendButton(')==1
focus_wait=auto.split('private func waitForLocalFocus(',1)[1].split('private func confirmedComposer(',1)[0]
for forbidden in ('.press()', '.postToPid(', 'type(', '.set(', 'tapLocal(', 'focusLocally('):
    assert forbidden not in focus_wait,forbidden
assert 'try verify(node)' in focus_wait and 'CFEqual(fresh.editors[0],editor)' in focus_wait
assert auto.count('try waitForLocalFocus(')==3 and 'guard onOtherSpace,node.bool("AXFocused") != true' in focus_wait
nav=auto.split('private func navigate(',1)[1].split('private func prepareGroup(',1)[0]
assert nav.count('.press()')==1 and 'try verifyGroup()' in nav
assert 'second.userMessages==1 && second.matchedPrompt' in nav
assert 'Grouping.choice(group,existing:true' in nav and 'CFEqual(same,node)' in nav
assert 'sceneHit(node,at:point) == .target' in nav and 'delivery == .blocked,sentAt==nil' in nav
assert 'group:group,previous:previous,original:before' in submit
stale=submit.split('if let off=otherSpace',1)[1].split('if let previous, !group.isEmpty',1)[0]
assert 'before.userMessages==1,before.matchedPrompt' in stale and 'previous.submittedText' in stale
direct=submit.split('let keys:(CGEvent,CGEvent)?',1)[1].split('} else if localControls(finalPage)',1)[0]
assert 'let directLocal = !onOtherSpace && existing && !group.isEmpty && localControls(finalPage)' in direct
assert 'if onOtherSpace || directLocal {' in direct and 'keys=nil' in direct and direct.count('try exactSend(')==2
assert 'AXUIElementCopyActionNames(submit' in direct and '.contains("AXPress")==true' in direct
assert 'Background.ownsFocus(clientFront:clientFront,local:localFocus,foreground:actual==pid)' in auto
window_read=auto.split('private func readWindowField(',1)[1].split('private func verifyWindow()',1)[0]
assert 'try Background.window(window,pid:pid)==pin' in window_read and 'try Background.requireDesktop()' in window_read
assert 'pin.onScreen,!onOtherSpace' in window_read
for forbidden in ('.postToPid(','.press()','.set(', 'focusEvent(', 'scopedKeys('):
    assert forbidden not in window_read,forbidden
for required in ('delivery == .drafted,sentAt==nil','sceneHit(submit,at:point) == .target','input.matches(question)',
                 'state.hasGroup(group)','state.styled==[wanted]','try state.identity(mode)==identity','submit.sceneFrame==rect',
                 'CFEqual(state.editors[0],input)','CFEqual(state.send[0],submit)','try verifyGroup()', 'try verifyWindow()'):
    assert required in direct,required
for action in ('tapLocal(', '.postToPid(', '.press()', 'try type(', 'scopedKeys(', '.set(', 'focusLocally('):
    assert action not in direct and action not in stale,action
assert 'try type(question, into: input)\n                if onOtherSpace {endWindow()}' in submit
assert 'if !onOtherSpace,openedNew' in submit and 'guard onOtherSpace,status == .success' in auto
assert 'AXUIElementCopyElementAtPosition(window' in auto and 'base.string("AXRole")=="AXMenuBar"' in auto
assert 'Background.sameWindow(pin' in auto and 'front != pid && !host.isActive' in auto
for forbidden in ('submit.press(', '.postToPid(', 'type(', '.set(', 'tapLocal('):
    assert forbidden not in nav,forbidden
assert 'try gate.ready(mode,elapsed:elapsed+max(0,mark-loadedAt),safe:safe)' in submit
for section in ('func readPreview(pid:', 'func submit(pid:', 'private func verifyWindow()', 'private func inspect(allowing'):
    snippet=auto.split(section,1)[1].split('\n        }',1)[0]
    assert 'try Background.requireDesktop()' in snippet

assert auto.count('try Background.requireDesktop()\n                try submission.once {')==1
for before in auto.split('down.postToPid(pid)')[:-1]:
    assert 'try Background.requireDesktop()' in before[-120:]
assert 'try verifyGroup()' in auto
control=Path('Sources/main.swift').read_text().split('case "authorizeBatch":',1)[1]
assert 'makeKeyAndOrderFront' not in control and '.activate(' not in control
assert 'requestUserAttention' in control
print('Dispatch uses process-targeted events only. No global input, pointer, clipboard, foreground restore or activation in batch paths.')
