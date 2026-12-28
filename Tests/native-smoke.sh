#!/bin/bash
# Build a separate local launch probe with the same WebKit host and a temporary run store.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /private/tmp/BuddyBenchNative.XXXXXXXX)
app="$tmp/Probe.app"
mkdir -p "$app/Contents/Resources" "$app/Contents/MacOS"
cp Resources/{index.html,app.js,insights.js,report.js,export.js,style.css} "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string local.buddybench.launchprobe "$app/Contents/Info.plist"
sed -e 's@let base = try fm.url(.*@let base = URL(fileURLWithPath:CommandLine.arguments[1])@' -e '/^application.run()/d' \
    -e 's/window.makeKeyAndOrderFront(nil)/window.orderBack(nil)/' \
    -e 's/NSApp.activate(ignoringOtherApps:true)//' Sources/main.swift > "$tmp/main.swift"
grep -qF 'let base = URL(fileURLWithPath:CommandLine.arguments[1])' "$tmp/main.swift"
driver=Sources/Driver.swift
flag=LAUNCH_PROBE
extra=()
if [[ "${1:-}" == "--queue100" ]]; then extra=(-D QUEUE_100);fi
if [[ "${1:-}" == "--queue" || "${1:-}" == "--queue100" ]]; then
  driver=Tests/SessionFixture.swift
  flag=QUEUE_PROBE
  sed 's@Trace.scan(question:text,since:since,session:id,excluding:@Trace.scan(question:text,since:since,session:id,root:Driver.root,excluding:@' "$tmp/main.swift" > "$tmp/isolated.swift"
  grep -qF 'session:id,root:Driver.root,excluding:' "$tmp/isolated.swift"
  if [[ "${1:-}" == "--queue100" ]]; then
    sed 's/case "env":/case "delayedTestReceipt": driver.releaseLateReceipt();reply(true,nil);case "env":/' "$tmp/isolated.swift" > "$tmp/main.swift"
  else
    cp "$tmp/isolated.swift" "$tmp/main.swift"
  fi
fi
cat >> "$tmp/main.swift" <<'SWIFT'
private var timeout = 35
private func checkWindow() {
    DispatchQueue.main.asyncAfter(deadline:.now()+0.4) {
        timeout -= 1
        if timeout <= 0 { print("FAIL: local app could not show initial screen"); exit(2) }
        guard let browser = controller.view else { checkWindow(); return }
        browser.evaluateJavaScript("Boolean(document.querySelector('.setup') && document.querySelector('[data-do=sample]'))") { ok,err in
            guard (ok as? Bool) == true else { checkWindow(); return }
            var args: [String:Any] = [:]
            #if QUEUE_PROBE
            #if QUEUE_100
            args["selectedCap"]=100
            #else
            args["selectedCap"]=8
            #endif
            let csv = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("百题只读示例.csv")
            args["inputRows"] = try! Importer.read(csv)
            let js = """
            const reject = async (op,fields)=>{
              try { await rpc(op,fields); return false } catch { return true }
            };
            if(env.benchVersion!=='0.5.23'||env.benchBuild!=='29'||!document.querySelector('header .name').textContent.includes(env.benchVersion))
              throw Error('missing app version');
            preview={name:'模式预检',rows:[{row:'第 2 行',question:'查看销量',mode:'经营分析'},
              {row:'第 3 行',question:'查看库存',mode:'未启用'}]};
            await accept();
            if(!$('#needAccess').textContent.includes('第 3 行')||!$('#needAccess').textContent.includes('未启用'))
              throw Error('missing mode preflight');
            $('#agree').checked=true;await launch();
            if(run.startedAt||!$('[data-do=launch]').disabled) throw Error('invalid mode passed');
            closeModal();
            const item={id:uuid(),mode:'经营分析',q:'查询销量'};
            await rpc('save',{run:{id:uuid(),name:'授权检查',tasks:[{...item,question:item.q,state:'pending'}]}});
            if(!await reject('authorizeBatch',{items:[{...item,q:'库存 +1'}],selection:'probe'}))throw Error('unsafe grant');
            if(!await reject('authorizeBatch',{items:[item]}))throw Error('missing preview allowed');
            await rpc('authorizeBatch',{items:[item],selection:'probe'});
            if(!await reject('send',{id:item.id,mode:'素材',text:item.q}))throw Error('wrong mode');
            await rpc('release');
            if(!await reject('send',{id:item.id,mode:item.mode,text:item.q}))throw Error('expired grant');
            preview={name:'离线队列',rows:inputRows};
            await accept();if(!$('#agree') || $('[name=cap]:checked').value!=='8')throw Error('missing review');
            document.querySelector('[name=cap][value="'+selectedCap+'"]').checked=true;
            $('#agree').checked=true;await launch();
            for(let i=0;i<1500&&busy();i++)await new Promise(ok=>setTimeout(ok,100));
            await saving;
            const stored=await rpc('load',{id:run.id});
            if(busy()||stored.limit!==selectedCap||stored.tasks.length!==100||new Set(stored.tasks.map(t=>t.session)).size!==100)
              throw Error('unexpected queue or session count');
            if(selectedCap===100){
              if(stored.effectiveLimit!==100||stored.tasks[8].parallelLimit!==16||stored.tasks[16].parallelLimit!==32||
                 stored.tasks[32].parallelLimit!==64||stored.tasks[64].parallelLimit!==100)throw Error('bad ramp');
              const early=stored.tasks.filter(t=>t.allocatedSession);
              if(early.length!==15||early.some((t,i)=>t!==stored.tasks[i+70]||t.allocatedSession!==t.session||
                  !t.allocatedAt||t.confirmedAt<stored.tasks[85].sentAt))throw Error('missing provisional evidence');
              const wrong={...stored.tasks[0],number:2};
              if(!await reject('saveRows',{run:{id:stored.id,limit:100},count:100,edits:[wrong]}))throw Error('accepted wrong row');
            }
            for(const [i,t] of stored.tasks.entries()){
              if(t.result?.groupID!==stored.verifiedGroupID || !t.result?.groupVerified || t.environment.groupID!==stored.tasks[0].result.groupID ||
                 t.result.groupName!==t.environment.group)throw Error('group mismatch '+JSON.stringify(t));
              const failed=[37,63,81,97].includes(i+1);
              if(!t.queuedAt||!t.sentAt||!t.confirmedAt||t.state!==(failed?'failed':'done')||
                 (!failed&&t.result?.answer!=='结果 '+(i+1))||t.result?.totalMs!==30||t.result?.toolMs!==18||
                 t.result?.mode!=='示例小店 · 经营分析'||t.result?.model!=='hy4.1-flash')
                throw Error('wrong result for '+i+' '+t.state);
            }
            const prev=analyzeRun(stored),a=prev.summary(prev.questions);
            if(a.api.count!==200||a.api.success!==169||a.api.failed!==25||a.api.unknown!==6||a.coverage.api!==100||
               a.merchants!==8||a.withMerchant!==80||a.incident!==12||a.done!==96||a.failed!==4)
              throw Error('native counts mismatch '+[a.api.count,a.api.success,a.api.failed,a.api.unknown,a.coverage.api,a.merchants,a.incident,a.done,a.failed]);
            if(selectedCap===100)await rpc('delayedTestReceipt');
            await supplement([run.tasks[17]]);
            const after=analyzeRun(run),b=after.summary(after.questions).api;
            if(b.count!==200||b.success!==170||b.failed!==25||b.unknown!==5||!run.tasks[17].checks?.length)
              throw Error('late receipt changed denominator');
            if(JSON.stringify(run).includes('PRIVATE_APP_ID')||JSON.stringify(run).includes('虚构商家'))
              throw Error('raw identifiers in saved data');
            if(!await reject('authorizeBatch',{items:[{...item,id:stored.tasks[0].id}],selection:'probe'}))throw Error('replay');
            const first=stored.tasks[0];
            const tampered=JSON.parse(JSON.stringify(stored));
            tampered.tasks[0].environment.groupID=uuid();
            await rpc('save',{run:tampered});
            if(!await reject('scan',{taskID:first.id,text:first.question,since:first.since,id:first.session}))throw Error('cross-group result');
            await rpc('save',{run:stored});
            return true;
            """
            #else
            let js = """
            await window.refreshEnv();
            const run={id:crypto.randomUUID(),name:'本地测试',tasks:[]};
            await rpc('save',{run});
            const all=await rpc('list'), restored=await rpc('load',{id:run.id});
            return all.length===1 && restored.name === run.name && Boolean(env.sample) && !document.querySelector('.panel');
            """
            #endif
            browser.callAsyncJavaScript(js,arguments:args,in:nil,in:.page) { result in
                switch result {
                case .success(let value):
                    guard value as? Bool == true else { print("FAIL: store"); exit(3) }
                    #if QUEUE_PROBE
                    #if QUEUE_100
                    print("Isolated native WebKit queue verified 100 bound fixture sessions, ramp and incremental saves, 200 calls, no replay.")
                    #else
                    print("Native WebKit + bundled 100-row CSV + simulated client: peak 8, fifth unlocks ninth, 100 bound SQLite sessions, 96 done/4 failed/12 incidents, 200 calls 169/25/6 to 170/25/5 after late receipt, authorization and no replay OK")
                    #endif
                    #else
                    print("Native WebKit launch, connection page, real bridge, isolated save/list/load OK")
                    #endif
                    exit(0)
                case .failure(let e):
                    print("FAIL: \(e)");exit(4)
                }
            }
        }
    }
}
checkWindow()
application.run()
SWIFT
xcrun swiftc -swift-version 5 -module-cache-path "$tmp/cache" -D "$flag" ${extra[@]+"${extra[@]}"} "$driver" Sources/{Evidence,Trace,Importer}.swift "$tmp/main.swift" -o "$app/Contents/MacOS/BuddyBench"
codesign -s - "$app"
"$app/Contents/MacOS/BuddyBench" "$tmp"
